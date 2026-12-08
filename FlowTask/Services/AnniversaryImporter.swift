import Foundation
import EventKit
import CoreGraphics
import CommonCrypto

// MARK: - 导入模型

/// 一条「待导入的日子」。
///
/// 中间层，不直接落库：先给用户看一眼、能勾掉不要的，再一次性写进 SwiftData。
/// `sourceKey` 是去重的主键 —— 同一个来源同一天只留一条，重复导入只更新不叠。
struct AnniversaryImportItem: Identifiable, Hashable {
    var id: String { sourceKey }

    var title: String
    var date: Date
    var repeatsYearly: Bool
    var isLunar: Bool
    var isCountdown: Bool
    var note: String
    var colorHex: String
    var sourceKey: String

    /// 合并了多少条原始记录（Days Matter 导出会按年预展开）。
    var mergedCount: Int = 1
    /// 库里已经有同一个 `sourceKey` 时，这里存它的 uuid，导入时走「更新」而不是「新增」。
    var existingUUID: UUID?
    /// 系统日历里的重复事件拿不到原始起始年，日期被窗口截断时置 true。
    var yearMayBeClipped: Bool = false
    /// 备份文件里的「置顶」（`alwaysOnTop`）。.ics 和系统日历都拿不到这个。
    var isPinned: Bool = false

    var isExisting: Bool { existingUUID != nil }
}

// MARK: - 导入服务

/// 从 Days Matter（或任意日历）把「日子」搬进 FlowTask。
///
/// Days Matter 没有公开 API，能用的只有它自己的两个出口：
///
/// 1. **数据导出 → iCal(.ics)**：信息最全，`DTSTART` 带原始年份、`RRULE` 能看出「每年」，
///    农历条目则是按年预展开的一堆公历日期 —— 这里按「同名 + 农历月日一致」把它们并回一条。
/// 2. **同步到 iCal + 系统日历**：EventKit 直接读那本日历，不需要用户手动传文件。
///    代价是拿不到重复事件的原始起始年（EventKit 只给「这一次」的日期），只能按窗口内最早那次算。
///
/// 两条路共用同一套合并 / 去重逻辑，产出的都是 `AnniversaryImportItem`。
enum AnniversaryImporter {

    /// 新建的日子用这套颜色轮着上，和编辑器里的色板一致。
    static let palette = ["#FF9F0A", "#FF453A", "#30D158", "#4F8DF7", "#BF5AF2", "#64D2FF"]

    // MARK: 系统日历

    struct CalendarCandidate: Identifiable, Hashable {
        var id: String
        var title: String
        var account: String
        var isReadOnly: Bool
        var colorHex: String
    }

    private static let store = EKEventStore()
    private static let gregorian: Calendar = {
        var value = Calendar(identifier: .gregorian)
        value.timeZone = .current
        return value
    }()

    /// 没有完整访问权限时，向系统要一次。
    ///
    /// 只认 `.fullAccess`：`.writeOnly` 能写不能读，读出来是空的，会让人以为「这本日历没内容」。
    @MainActor
    static func ensureEventAccess() async -> Bool {
        let status = EKEventStore.authorizationStatus(for: .event)
        if status == .fullAccess { return true }
        guard status == .notDetermined else { return false }
        return (try? await store.requestFullAccessToEvents()) ?? false
    }

    @MainActor
    static func eventCalendars() -> [CalendarCandidate] {
        store.calendars(for: .event).map { calendar in
            CalendarCandidate(
                id: calendar.calendarIdentifier,
                title: calendar.title,
                account: calendar.source?.title ?? "",
                isReadOnly: calendar.isImmutable,
                colorHex: hex(from: calendar.cgColor)
            )
        }
        .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    /// 读一本日历里的「全天事件」，往回看 `yearsBack` 年。
    ///
    /// 只收全天事件：Days Matter 同步过来的一定是「某一天」，而一本书里的会议、提醒
    /// 全是带时间的 —— 一起收进来会把纪日列表灌成一锅粥。
    @MainActor
    static func items(fromCalendar identifier: String, yearsBack: Int = 40) async -> [AnniversaryImportItem] {
        guard let calendar = store.calendars(for: .event).first(where: { $0.calendarIdentifier == identifier })
        else { return [] }

        let now = Date()
        var cursor = gregorian.date(byAdding: .year, value: -yearsBack, to: now) ?? now
        let windowStart = cursor
        var raw: [RawDay] = []

        // 分段查：一次查 40 年的谓词会让 EventKit 卡住好几百毫秒，还会占掉大量内存。
        while cursor < now {
            let end = gregorian.date(byAdding: .year, value: 5, to: cursor) ?? now
            let predicate = store.predicateForEvents(withStart: cursor, end: end, calendars: [calendar])
            for event in store.events(matching: predicate) where event.isAllDay {
                guard let title = event.title, !title.trimmingCharacters(in: .whitespaces).isEmpty else { continue }
                raw.append(
                    RawDay(
                        title: title,
                        date: event.startDate,
                        yearly: event.recurrenceRules?.contains { $0.frequency == .yearly } ?? false,
                        note: event.notes ?? ""
                    )
                )
            }
            // 让出一次主线程：每段之间刷新一下 loading，不至于整页僵住。
            await Task.yield()
            cursor = end
        }

        var items = merged(raw, keyPrefix: "ek:\(identifier)|")
        // 窗口边界上取到的最早那次，很可能还有更早的（起始年拿不到）。
        let margin = gregorian.date(byAdding: .year, value: 1, to: windowStart) ?? windowStart
        for index in items.indices where items[index].date < margin && items[index].repeatsYearly {
            items[index].yearMayBeClipped = true
        }
        return items
    }

    // MARK: .ics 文件

    static func items(fromICS text: String) -> [AnniversaryImportItem] {
        merged(parseICS(text), keyPrefix: "dm:")
    }

    // MARK: Days Matter 备份文件（.idmbak / .idmbaks / .dmabak）

    /// 备份读不出来时给一句能照做的提示，而不是「解析失败」。
    enum BackupError: LocalizedError {
        case empty
        case unknownFormat(String)
        case noRecords
        /// 备份是加密 ZIP，但密码不对（或者没给）。
        case passwordRequired
        case wrongPassword

        var errorDescription: String? {
            switch self {
            case .empty:
                return "文件是空的，可能没拷完。重新从 Days Matter 导出一次再试。"
            case .unknownFormat(let hint):
                return "认不出这个备份的格式（\(hint)）。可能是 Days Matter 换了新的加密方式，把这个文件发给开发者，按真实格式适配一次就好。"
            case .noRecords:
                return "文件解开了，但里面没有日子（可能是只备份了设置）。"
            case .passwordRequired, .wrongPassword:
                return "这个备份是加密的（Windows 版那种加了密码的 ZIP），需要密码才能读。"
            }
        }
    }

    /// 备份文件本身的 AES 密钥：官方客户端加密 `dmabak / idmbak` 用的固定 16 字节。
    ///
    /// 这里只用来读**用户自己导出的那份备份**，不涉及联网、不碰别人的数据。
    private static let backupKey: [UInt8] = [
        0xA7, 0x44, 0xED, 0x0F, 0xEA, 0x8F, 0x59, 0x5A,
        0x51, 0xBD, 0x5A, 0xCB, 0xBC, 0xB1, 0x4F, 0x11
    ]

    /// 加密 ZIP 的候选密码。
    ///
    /// Days Matter 导出时不会问用户要密码 —— 也就是说它必然用了一个**内置的固定密码**，
    /// 只是不公开。这里按「最可能的几个」排一遍，命中就直接把数据读出来；
    /// 一个都不中再回头问用户（有些第三方导出工具确实让用户自己设密码）。
    static let candidatePasswords: [String] = {
        var list = [
            "", " ", "daysmatter", "DaysMatter", "Days Matter", "days matter",
            "DaysMatterBackup", "daysmatterbackup", "idmbak", "idmbaks",
            "dmbak", "dmbaks", "dmabak", "dmabaks", "clover", "iDaily",
            "idaily", "123456", "000000", "password"
        ]
        // 旧格式那把固定密钥，也试着当密码用一次（客户端有可能直接拿它做口令）。
        let hex = backupKey.map { String(format: "%02x", $0) }.joined()
        list.append(hex)
        list.append(hex.uppercased())
        if let latin = String(bytes: backupKey, encoding: .isoLatin1) { list.append(latin) }
        return list
    }()

    /// 解析 Days Matter 的备份文件。
    ///
    /// 实测有四种形态，按命中概率从高到低：
    /// 1. **ZIP 压缩包**（`.dmbaks`，文件头 `50 4B 03 04`）—— 里面装着下面的 2 / 3 / 4；
    ///    有些版本还在 ZIP 条目上加了 WinZip AES（method 99），这时要密码；
    /// 2. 一长串 hex 字符，hex 解出来是 AES-128-ECB（零填充）密文，解出来是 JSON；
    /// 3. 明文 JSON（`{ "dateContentList": [ ... ] }`）；
    /// 4. base64 包一层。
    ///
    /// 早前几版漏了第 1 种，所以用户每次都在「认不出格式（开头 50 4B 03 04…）」这里卡住；
    /// 上一版补了 ZIP 却没处理 method 99，报的还是一模一样的话。
    static func items(fromBackup data: Data, password: String? = nil) throws -> [AnniversaryImportItem] {
        try items(fromBackup: data, depth: 0, password: password)
    }

    /// `depth` 只用来防「包里套包」这种病态输入，正常备份一层就到底。
    private static func items(fromBackup data: Data, depth: Int, password: String? = nil) throws -> [AnniversaryImportItem] {
        guard !data.isEmpty else { throw BackupError.empty }

        // ① ZIP：先解出内层文件，再逐个按下面的规则解析。
        if ZipArchive.looksLikeZip(data) {
            guard depth < 3 else { throw BackupError.unknownFormat(preview(data)) }

            // 先按「没加密 / 用户给了密码」试一遍；条目是 WinZip AES 的再逐个候选密码试。
            var passwords: [String?] = [password]
            if ZipArchive.isEncrypted(data) {
                passwords += candidatePasswords.map { Optional($0) }
            }

            for candidate in passwords {
                let payloads = ZipArchive.payloads(in: data, password: candidate)
                guard !payloads.isEmpty else { continue }

                var firstFailure: Error?
                for payload in payloads {
                    do {
                        let items = try items(fromBackup: payload.data, depth: depth + 1, password: candidate)
                        if !items.isEmpty { return items }
                    } catch {
                        if firstFailure == nil { firstFailure = error }
                    }
                }
                if let firstFailure { throw firstFailure }
            }

            // 到这里说明包里每一条都要密码，而且试过的都不对。
            if ZipArchive.isEncrypted(data) { throw BackupError.passwordRequired }
            throw BackupError.unknownFormat(preview(data))
        }

        guard let root = decodeBackup(data) else {
            throw BackupError.unknownFormat(preview(data))
        }
        let records = flatten(root)
        let items = items(fromRecords: records)
        guard !items.isEmpty else { throw BackupError.noRecords }
        return items
    }

    /// 备份是个「包」时，把里面像备份的文件排个序交回去，由上层逐个试。
    ///
    /// Days Matter 有的版本直接备份成 `.idmbak`（单个文件），有的备份成 `.idmbaks`
    /// （里面装着一条 `.idmbak`，也可能带一个说明文件和几张缩略图）。用户从文件 App
    /// 选进来拿到的是目录，这里要做的是别把说明文件当数据读。
    static func backupCandidates(in directory: URL) -> [URL] {
        let manager = FileManager.default
        guard let enumerator = manager.enumerator(
            at: directory,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }

        var files: [URL] = []
        for case let url as URL in enumerator {
            if files.count >= 400 { break }
            let values = try? url.resourceValues(forKeys: [.isRegularFileKey])
            if values?.isRegularFile == true { files.append(url) }
        }

        let preferred = ["dmbak", "dmbaks", "dmabak", "dmabaks", "idmbak", "idmbaks", "json", "txt"]
        return files.sorted { lhs, rhs in
            let left = preferred.firstIndex(of: lhs.pathExtension.lowercased()) ?? preferred.count
            let right = preferred.firstIndex(of: rhs.pathExtension.lowercased()) ?? preferred.count
            if left != right { return left < right }
            // 同一档里大的更可能是数据，不是封面图。
            let leftSize = (try? lhs.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            let rightSize = (try? rhs.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            return leftSize > rightSize
        }
    }

    /// App 自己文件夹里的一件东西（文件或包）。
    struct LocalBackupFile: Identifiable {
        let id: String
        let url: URL
        let name: String
        let isDirectory: Bool
        let size: Int
        let modified: Date?

        var detailText: String {
            var parts: [String] = []
            if isDirectory {
                parts.append("包")
            } else if size > 0 {
                let formatter = ByteCountFormatter()
                formatter.countStyle = .file
                parts.append(formatter.string(fromByteCount: Int64(size)))
            }
            if let modified {
                parts.append(modified.chineseMonthDay + " " + modified.chineseTime)
            }
            return parts.joined(separator: " · ")
        }
    }

    /// 列出本 App Documents（「文件」里的「我的 iPhone → FlowTask」）以及 Inbox 里的候选项。
    ///
    /// 这条路绕开系统文件选择器：沙盒里的东西 App 自己就能遍历。
    /// 只取最外层，因为 `backupCandidates` 后面会自己往包里递归。
    static func localBackupFiles() -> [LocalBackupFile] {
        let manager = FileManager.default
        var roots: [URL] = []
        if let documents = manager.urls(for: .documentDirectory, in: .userDomainMask).first {
            roots.append(documents)
            let inbox = documents.appendingPathComponent("Inbox", isDirectory: true)
            if manager.fileExists(atPath: inbox.path) { roots.append(inbox) }
        }
        if let library = manager.urls(for: .libraryDirectory, in: .userDomainMask).first {
            let inbox = library.appendingPathComponent("Inbox", isDirectory: true)
            if manager.fileExists(atPath: inbox.path) { roots.append(inbox) }
        }

        // App 自己的数据库和设置不该出现在列表里。
        let ignoredExtensions: Set<String> = ["sqlite", "sqlite-wal", "sqlite-shm", "plist", "log"]
        var result: [LocalBackupFile] = []

        for root in roots {
            let items = (try? manager.contentsOfDirectory(
                at: root,
                includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey],
                options: [.skipsHiddenFiles]
            )) ?? []

            for url in items {
                let name = url.lastPathComponent
                if name.hasPrefix(".") { continue }
                if ignoredExtensions.contains(url.pathExtension.lowercased()) { continue }

                let values = try? url.resourceValues(forKeys: [
                    .isDirectoryKey, .fileSizeKey, .contentModificationDateKey
                ])
                let isDirectory = values?.isDirectory ?? false
                // 目录只有长得像备份的才列出来，免得把一堆缓存目录摆给用户。
                if isDirectory {
                    let ext = url.pathExtension.lowercased()
                    let looksLikeBackup = ["dmbak", "dmbaks", "dmabak", "dmabaks",
                                           "idmbak", "idmbaks", "zip"].contains(ext)
                    if !looksLikeBackup { continue }
                }

                result.append(LocalBackupFile(
                    id: url.path,
                    url: url,
                    name: name,
                    isDirectory: isDirectory,
                    size: values?.fileSize ?? 0,
                    modified: values?.contentModificationDate
                ))
            }
        }

        // 越新的越可能在等用户选。
        return result.sorted { ($0.modified ?? .distantPast) > ($1.modified ?? .distantPast) }
    }

    /// 把文件内容还原成 JSON 对象。解不开返回 nil。
    private static func decodeBackup(_ data: Data) -> Any? {
        // ① 明文 JSON：第三方转存、或以后官方改不加密。
        if let object = jsonObject(from: data) { return object }

        let text = (String(data: data, encoding: .utf8)
            ?? String(data: data, encoding: .isoLatin1)
            ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        var candidates: [Data] = []
        if let bytes = hexBytes(text) { candidates.append(bytes) }
        if let bytes = Data(base64Encoded: text, options: .ignoreUnknownCharacters) { candidates.append(bytes) }
        if !text.isEmpty, let bytes = text.data(using: .utf8) { candidates.append(bytes) }

        for candidate in candidates {
            // ② 主路径：AES-128-ECB 解出来再当 JSON 读。
            if let plain = aesDecrypt(candidate), let object = jsonObject(from: plain) {
                return object
            }
            // ③ 万一这一份没加密（就是 hex 包了一段明文）。
            if let object = jsonObject(from: candidate) { return object }
        }
        return nil
    }

    private static func jsonObject(from data: Data) -> Any? {
        var bytes = data
        // 去尾部的零填充（AES 零填充会在末尾补 0）。
        while let last = bytes.last, last == 0 { bytes.removeLast() }

        // 不要求内容一定从第一个字节开始是 { 或 [：有的打包方式会在前面加个头。
        guard let start = bytes.firstIndex(where: { $0 == UInt8(ascii: "{") || $0 == UInt8(ascii: "[") })
        else { return nil }
        bytes = bytes[start...]

        return try? JSONSerialization.jsonObject(with: bytes, options: [.fragmentsAllowed])
    }

    /// hex 文本 → 字节。中间夹杂换行、带引号、带 0x 前缀都认。
    ///
    /// 整串不是 hex 时退一步：找最长的一段连续 hex（有些版本会在 hex 前后加个头尾）。
    private static func hexBytes(_ text: String) -> Data? {
        var hex = text.filter { !$0.isWhitespace }
        hex = hex.trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
        if hex.hasPrefix("0x") || hex.hasPrefix("0X") { hex.removeFirst(2) }

        if hex.count >= 32, hex.count % 2 == 0, hex.allSatisfy({ $0.isHexDigit }) {
            return decodeHex(hex)
        }
        guard let run = longestHexRun(hex), run.count >= 32, run.count % 2 == 0 else { return nil }
        return decodeHex(run)
    }

    private static func decodeHex(_ hex: String) -> Data? {
        var data = Data(capacity: hex.count / 2)
        var index = hex.startIndex
        while index < hex.endIndex {
            let next = hex.index(index, offsetBy: 2)
            guard let byte = UInt8(hex[index..<next], radix: 16) else { return nil }
            data.append(byte)
            index = next
        }
        return data
    }

    /// 最长的连续 hex 片段。
    private static func longestHexRun(_ text: String) -> String? {
        var best = ""
        var current = ""
        for character in text {
            if character.isHexDigit {
                current.append(character)
            } else {
                if current.count > best.count { best = current }
                current = ""
            }
        }
        if current.count > best.count { best = current }
        // 起止落在奇数位时，从这个片段的头部截掉一个字符，凑成偶数长度。
        if best.count % 2 == 1 { best.removeFirst() }
        return best.isEmpty ? nil : best
    }

    /// AES-128-ECB 解密（不做 padding 校验，末尾的 0 由调用方裁掉）。
    private static func aesDecrypt(_ input: Data) -> Data? {
        guard !input.isEmpty, input.count % kCCBlockSizeAES128 == 0 else { return nil }
        let capacity = input.count + kCCBlockSizeAES128
        var output = Data(count: capacity)
        var moved = 0

        let status = output.withUnsafeMutableBytes { outBuffer -> CCCryptorStatus in
            input.withUnsafeBytes { inBuffer -> CCCryptorStatus in
                CCCrypt(
                    CCOperation(kCCDecrypt),
                    CCAlgorithm(kCCAlgorithmAES),
                    CCOptions(kCCOptionECBMode),
                    backupKey, backupKey.count,
                    nil,
                    inBuffer.baseAddress, input.count,
                    outBuffer.baseAddress, capacity,
                    &moved
                )
            }
        }
        guard status == kCCSuccess, moved > 0 else { return nil }
        return output.prefix(moved)
    }

    /// 认不出的文件：报前 16 个字节，够判断它是 zip、plist 还是别的东西。
    private static func preview(_ data: Data) -> String {
        let head = data.prefix(16).map { String(format: "%02X", $0) }.joined(separator: " ")
        return "开头 \(head)…，共 \(data.count) 字节"
    }

    // MARK: 备份 JSON → 待导入条目

    private static func flatten(_ root: Any) -> [[String: Any]] {
        if let array = root as? [Any] {
            return array.compactMap { record(from: $0) }
        }
        guard let dict = root as? [String: Any] else { return [] }
        if isRecord(dict) { return [dict] }

        // 官方把列表放在哪个键下没有文档，常见的几个都试一遍。
        for key in ["dateContentList", "dateContents", "dates", "events", "items", "list", "data", "records"] {
            guard let value = dict[key] else { continue }
            if let array = value as? [Any] { return array.compactMap { record(from: $0) } }
            if let inner = value as? [String: Any] { return flatten(inner) }
        }
        // 兜底：`{ uuid: 记录 }` 这种「键是 id」的写法。
        return dict.values.compactMap { $0 as? [String: Any] }.filter { isRecord($0) }
    }

    private static func record(from any: Any) -> [String: Any]? {
        guard let dict = any as? [String: Any] else { return nil }
        if isRecord(dict) { return dict }
        if let inner = dict["dateContent"] as? [String: Any] { return inner }
        return nil
    }

    private static func isRecord(_ dict: [String: Any]) -> Bool {
        dict["name"] != nil || dict["dueDate"] != nil || dict["dueDateString"] != nil
    }

    /// 备份里的每条记录本身就是「一条日子」（不像 .ics 那样按年预展开），
    /// 所以这里不合并，只用 `sourceKey` 去重 —— 键的拼法和 .ics 那条一致，
    /// 这样「先导 .ics、后来再导备份」不会变成两套。
    private static func items(fromRecords records: [[String: Any]]) -> [AnniversaryImportItem] {
        var byKey: [String: AnniversaryImportItem] = [:]

        for raw in records {
            // 回收站里的、已删除的不要。
            if boolean(raw["inTrash"]) { continue }
            if number(raw["deletedAt"]) > 0 { continue }

            guard let title = (string(raw["name"]) ?? string(raw["title"]))?
                .trimmingCharacters(in: .whitespacesAndNewlines),
                !title.isEmpty else { continue }
            guard let date = backupDate(raw) else { continue }

            let lunar = boolean(raw["lunarCalendar"]) || boolean(raw["isLunar"])
            let repeatType = Int(number(raw["repeatType"]))
            // 3 = 每年重复。间隔 > 1 的「每两年」我们没有对应档位，按每年收，至少不丢日子。
            let yearly = repeatType == 3
            let key = "dm:" + (lunar ? "农历|" : "公历|") + normalize(title) + "|" + monthDayKey(date)

            var item = AnniversaryImportItem(
                title: title,
                date: date,
                repeatsYearly: yearly,
                isLunar: lunar,
                isCountdown: !yearly && date > Date(),
                note: string(raw["note"]) ?? string(raw["remarks"]) ?? "",
                colorHex: colorHex(forCategory: Int(number(raw["buildInCategoryId"]))),
                sourceKey: key
            )
            item.isPinned = boolean(raw["alwaysOnTop"])

            // 同一条被写了两遍（云端残留），留更早那次当起点。
            if let old = byKey[key], old.date <= item.date { continue }
            byKey[key] = item
        }

        var items = Array(byKey.values)
        items.sort {
            if $0.date != $1.date { return $0.date < $1.date }
            return $0.title.localizedStandardCompare($1.title) == .orderedAscending
        }
        return items
    }

    /// 备份里的日期：优先用 `dueDateString`（就是「哪一天」，不带时区）。
    private static func backupDate(_ raw: [String: Any]) -> Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = gregorian.timeZone

        if let text = string(raw["dueDateString"]), !text.isEmpty {
            for pattern in ["yyyy-MM-dd", "yyyy/MM/dd", "yyyy-MM-dd HH:mm:ss", "yyyyMMdd"] {
                formatter.dateFormat = pattern
                if let date = formatter.date(from: text) { return gregorian.startOfDay(for: date) }
            }
        }
        // 毫秒时间戳（Days Matter 存的是当地零点那刻的 epoch）。
        let millis = number(raw["dueDate"])
        guard millis > 0 else { return nil }
        return gregorian.startOfDay(for: Date(timeIntervalSince1970: millis / 1000))
    }

    /// 内置分类：0 生日 / 1 节日 / 2 纪念日 / 3 工作 / 4 恋爱 / 5 其他。
    /// 颜色按分类取，同类同色，比随机上色更像原 App。
    private static func colorHex(forCategory id: Int) -> String {
        guard id >= 0, id < palette.count else { return palette[0] }
        return palette[id]
    }

    private static func string(_ any: Any?) -> String? {
        if let value = any as? String { return value }
        if let value = any as? NSNumber { return value.stringValue }
        return nil
    }

    private static func boolean(_ any: Any?) -> Bool {
        if let value = any as? Bool { return value }
        if let value = any as? NSNumber { return value.boolValue }
        if let value = any as? String {
            return ["true", "1", "yes"].contains(value.lowercased())
        }
        return false
    }

    private static func number(_ any: Any?) -> Double {
        if let value = any as? Bool { return value ? 1 : 0 }
        if let value = any as? NSNumber { return value.doubleValue }
        if let value = any as? String { return Double(value) ?? 0 }
        return 0
    }

    // MARK: 合并 / 去重

    /// 一条原始记录（iCal 的 VEVENT，或系统日历里的一次事件）。
    struct RawDay {
        var title: String
        var date: Date
        /// 带 `RRULE:FREQ=YEARLY`，本身就是「每年重复」。
        var yearly: Bool
        var note: String = ""
    }

    /// 同名记录合并成「一条日子」。
    ///
    /// Days Matter 的 .ics 有两种写法：真用 `RRULE` 的，和把未来 N 年逐条预展开的。
    /// 后者如果不合并，一年一条会把列表撑爆；只看农历月日又区分不出「每年同一天」和
    /// 「同名但根本不是同一个日子」。所以按下面的顺序判定：
    ///
    /// - 只有一条 → 单次（或它自己带 RRULE 就每年）
    /// - 公历月日全一样 → 每年重复（公历）
    /// - 公历月日不一样、农历月日全一样 → **按农历每年重复**（生日、忌日就是这种）
    /// - 都不一致 → 名字撞了，按年各存一条，谁也不吞掉谁
    private static func merged(_ raw: [RawDay], keyPrefix: String) -> [AnniversaryImportItem] {
        var buckets: [String: [RawDay]] = [:]
        for day in raw {
            let key = normalize(day.title)
            guard !key.isEmpty else { continue }
            buckets[key, default: []].append(day)
        }

        var items: [AnniversaryImportItem] = []
        for (_, list) in buckets {
            // 同一年、同一个月日重复出现时只留最后一次：预展开的数据里偶尔会混进被改过的旧条目。
            //
            // 键必须是「年 + 月日」，不能只用年 —— 只用年的话，同名的两个不同日子
            // （一年里两次「旅行」）会被当成重复吞掉一条。
            var bySlot: [String: RawDay] = [:]
            for day in list { bySlot["\(year(of: day.date))|\(monthDayKey(day.date))"] = day }
            let unique = bySlot.values.sorted { $0.date < $1.date }
            guard let first = unique.first else { continue }

            let solarKeys = Set(unique.map { monthDayKey($0.date) })
            let lunarKeys = Set(unique.map { lunarKey($0.date) })
            let hasYearlyRule = list.contains { $0.yearly }

            func build(repeats: Bool, lunar: Bool, mergedCount: Int) -> AnniversaryImportItem {
                let title = first.title.trimmingCharacters(in: .whitespacesAndNewlines)
                let key = keyPrefix + (lunar ? "农历|" : "公历|") + normalize(title) + "|" + monthDayKey(first.date)
                return AnniversaryImportItem(
                    title: title,
                    date: first.date,
                    repeatsYearly: repeats,
                    isLunar: lunar,
                    // 一次性且还在未来的日子更像「倒计时」（考试、上映），过去的就是纪念日。
                    isCountdown: !repeats && first.date > Date(),
                    note: first.note,
                    colorHex: "",
                    sourceKey: key,
                    mergedCount: mergedCount
                )
            }

            if unique.count == 1 {
                items.append(build(repeats: hasYearlyRule, lunar: false, mergedCount: 1))
            } else if solarKeys.count == 1 {
                items.append(build(repeats: true, lunar: false, mergedCount: unique.count))
            } else if lunarKeys.count == 1 {
                items.append(build(repeats: true, lunar: true, mergedCount: unique.count))
            } else if hasYearlyRule {
                items.append(build(repeats: true, lunar: false, mergedCount: unique.count))
            } else {
                for day in unique {
                    let title = day.title.trimmingCharacters(in: .whitespacesAndNewlines)
                    items.append(
                        AnniversaryImportItem(
                            title: title,
                            date: day.date,
                            repeatsYearly: false,
                            isLunar: false,
                            isCountdown: day.date > Date(),
                            note: day.note,
                            colorHex: "",
                            sourceKey: keyPrefix + "公历|" + normalize(title) + "|" + dayKey(day.date),
                            mergedCount: 1
                        )
                    )
                }
            }
        }

        // 稳定输出：先按日期，再按名称，用户看到的顺序和列表里一致。
        items.sort {
            if $0.date != $1.date { return $0.date < $1.date }
            return $0.title.localizedStandardCompare($1.title) == .orderedAscending
        }
        for index in items.indices {
            items[index].colorHex = palette[index % palette.count]
        }
        return items
    }

    private static func normalize(_ title: String) -> String {
        title
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\u{00A0}", with: " ")
            .lowercased()
    }

    private static func year(of date: Date) -> Int {
        gregorian.component(.year, from: date)
    }

    private static func monthDayKey(_ date: Date) -> String {
        let value = gregorian.dateComponents([.month, .day], from: date)
        return String(format: "%02d-%02d", value.month ?? 1, value.day ?? 1)
    }

    private static func dayKey(_ date: Date) -> String {
        let value = gregorian.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", value.year ?? 1970, value.month ?? 1, value.day ?? 1)
    }

    private static func lunarKey(_ date: Date) -> String {
        let value = LunarCalendar.components(of: date)
        // 闰月单独标出来，不然「闰四月」会和「四月」被判成同一天。
        return "\(value.month)-\(value.day)-\(value.isLeap ? 1 : 0)"
    }

    // MARK: iCal 解析

    /// 解析 `.ics` 里的 `VEVENT`。
    ///
    /// 只取四样东西：`SUMMARY`、`DTSTART`、`RRULE`、`DESCRIPTION`。`VALARM`、
    /// `ATTENDEE` 这些和「哪一天」无关，一律跳过 —— 导入的是日子，不是日程。
    static func parseICS(_ text: String) -> [RawDay] {
        var events: [RawDay] = []
        var summary: String?
        var start: Date?
        var yearly = false
        var note = ""
        var insideEvent = false

        for line in unfoldedLines(text) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            let upper = trimmed.uppercased()

            if upper == "BEGIN:VEVENT" {
                insideEvent = true
                summary = nil
                start = nil
                yearly = false
                note = ""
                continue
            }
            guard insideEvent else { continue }
            if upper == "END:VEVENT" {
                if let name = summary, let day = start, !name.isEmpty {
                    events.append(RawDay(title: name, date: day, yearly: yearly, note: note))
                }
                insideEvent = false
                continue
            }

            guard let colon = trimmed.firstIndex(of: ":") else { continue }
            let head = String(trimmed[trimmed.startIndex..<colon])
            let rawValue = String(trimmed[trimmed.index(after: colon)...])
            let name = head.split(separator: ";").first.map { String($0).uppercased() } ?? ""

            // 参数里可能带 TZID，时区不同会差一天。
            var tzid: String?
            for param in head.split(separator: ";").dropFirst() {
                let pair = param.split(separator: "=", maxSplits: 1)
                if pair.count == 2, pair[0].uppercased() == "TZID" {
                    tzid = String(pair[1])
                }
            }

            switch name {
            case "SUMMARY":
                summary = unescape(rawValue)
            case "DTSTART":
                start = parseICSDate(rawValue, tzid: tzid)
            case "RRULE":
                if rawValue.uppercased().contains("FREQ=YEARLY") { yearly = true }
            case "DESCRIPTION":
                note = unescape(rawValue)
            default:
                break
            }
        }
        return events
    }

    /// RFC 5545 的折行还原：以空格 / 制表符开头的行是上一行的续行。
    ///
    /// 中文标题很容易被折在中间，不还原就会把一个名字切成两条日子。
    private static func unfoldedLines(_ text: String) -> [String] {
        var lines: [String] = []
        var buffer = ""
        for piece in text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: false) {
            let line = String(piece)
            if line.hasPrefix(" ") || line.hasPrefix("\t") {
                buffer += String(line.dropFirst())
            } else {
                if !buffer.isEmpty { lines.append(buffer) }
                buffer = line
            }
        }
        if !buffer.isEmpty { lines.append(buffer) }
        return lines
    }

    private static func unescape(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\\n", with: "\n")
            .replacingOccurrences(of: "\\N", with: "\n")
            .replacingOccurrences(of: "\\,", with: ",")
            .replacingOccurrences(of: "\\;", with: ";")
            .replacingOccurrences(of: "\\\\", with: "\\")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// `20240312` / `20240312T090000` / `20240312T090000Z`。
    private static func parseICSDate(_ value: String, tzid: String?) -> Date? {
        var raw = value.trimmingCharacters(in: .whitespaces)
        let utc = raw.hasSuffix("Z")
        if utc { raw.removeLast() }

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")

        if raw.contains("T") {
            formatter.dateFormat = raw.count >= 15 ? "yyyyMMdd'T'HHmmss" : "yyyyMMdd'T'HHmm"
            formatter.timeZone = utc
                ? TimeZone(identifier: "UTC")
                : (tzid.flatMap(TimeZone.init(identifier:)) ?? .current)
            guard let date = formatter.date(from: raw) else { return nil }
            // 带时间的也只要「哪一天」：按本地时区取那天的零点，不把时分带进模型。
            return gregorian.startOfDay(for: date)
        }

        guard raw.count == 8 else { return nil }
        formatter.dateFormat = "yyyyMMdd"
        formatter.timeZone = tzid.flatMap(TimeZone.init(identifier:)) ?? .current
        return formatter.date(from: raw)
    }

    // MARK: 颜色

    private static func hex(from color: CGColor?) -> String {
        guard let color = color,
              let components = color.components,
              components.count >= 3 else { return "#8E8E93" }
        let r = Int((components[0] * 255).rounded())
        let g = Int((components[1] * 255).rounded())
        let b = Int((components[2] * 255).rounded())
        return String(format: "#%02X%02X%02X", min(255, max(0, r)), min(255, max(0, g)), min(255, max(0, b)))
    }
}
