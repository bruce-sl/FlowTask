import Foundation
import SwiftData
import SwiftUI

// MARK: - 记录开关

/// 经期记录的全局开关。
///
/// 关掉之后 App **完全不读写「健康」**，也不在日历上着色、不弹记录入口 ——
/// 给「不想被经期功能打扰」和「只想验证任务功能」两种场景用。
/// 本机已有的 `CycleRecord` 不会被删除，重新打开就原样回来。
enum CycleSettings {
    /// 与视图里的 `@AppStorage` 共用同一个键。
    static let enabledKey = "cycleTrackingEnabled"
    /// 首次启动是否已经弹过「健康」授权页：只弹一次，拒绝后也不再反复打扰。
    static let healthAuthRequestedKey = "flowtask.cycleHealthAuthRequested"
    /// 手动指定周期长度（天）。0 = 按记录自动算。
    ///
    /// 为什么要留这个口子：苹果健康的预测是它自己那套模型算出来的，HealthKit
    /// **没有**任何接口能把「预计哪天来」读出来（只有逐日的 menstrualFlow 样本）。
    /// 所以本 App 只能自己推算；两边平均下来差一天时，用户可以直接把周期长度钉成
    /// 和健康一致的数字，预测日期立刻对齐。
    static let manualCycleLengthKey = "flowtask.cycleManualLength"

    /// 默认开启；用 `object(forKey:)` 区分「从没设置过」和「设置过 false」。
    static var isEnabled: Bool {
        UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true
    }

    static var hasRequestedHealthAuth: Bool {
        get { UserDefaults.standard.bool(forKey: healthAuthRequestedKey) }
        set { UserDefaults.standard.set(newValue, forKey: healthAuthRequestedKey) }
    }

    /// 手动周期长度；0 表示自动。
    static var manualCycleLength: Int {
        let value = UserDefaults.standard.integer(forKey: manualCycleLengthKey)
        return (15...60).contains(value) ? value : 0
    }
}

// MARK: - 经量

/// 经量等级。
///
/// `rawValue` 与 HealthKit 的 `HKCategoryValueMenstrualFlow` 一一对应
/// （1 未标注 / 2 少量 / 3 中等 / 4 较多，5 =「无」不参与建模），
/// 这样本地与「健康」之间搬运样本时不需要再套一层映射表。
enum CycleFlowLevel: Int, CaseIterable, Identifiable {
    case unspecified = 1
    case light = 2
    case medium = 3
    case heavy = 4

    var id: Int { rawValue }

    var label: String {
        switch self {
        case .unspecified: return "未标注"
        case .light: return "少量"
        case .medium: return "中等"
        case .heavy: return "较多"
        }
    }

    var symbol: String {
        switch self {
        case .unspecified: return "circle.dotted"
        case .light: return "drop"
        case .medium: return "drop.fill"
        case .heavy: return "drop.triangle.fill"
        }
    }

    static func from(raw: Int) -> CycleFlowLevel {
        CycleFlowLevel(rawValue: raw) ?? .unspecified
    }
}

/// 记录来源：本地补记，还是从「健康」里拉回来的。
enum CycleOrigin: Int {
    case local = 0
    case health = 1
}

// MARK: - 经期记录

/// 一次连续经期。
///
/// 用「开始日 + 持续天数」而不是逐日存一条，是因为用户脑子里的经期就是
/// 「12 月 4 日来的，来了 5 天」；写入「健康」时再按天展开成逐日样本。
@Model
final class CycleRecord {
    var uuid: UUID
    /// 固定存当天 00:00（本地时区），跨时区/夏令时也不会漂。
    var startDate: Date
    var dayCount: Int
    var flowRaw: Int
    var note: String
    /// 逐日经量，下标 = 第几天 - 1，值 = `CycleFlowLevel.rawValue`，0 表示那天没单独标注。
    ///
    /// 「健康」里的月经量本来就是逐日一个值，双向同步搬的就是这一层。
    /// 存成逗号分隔的字符串而不是 `[Int]`：给已有库新增数组属性时，
    /// SwiftData 的轻量迁移不一定能拿到默认值。这里再用可选类型，
    /// 老库升级时新列是 NULL 也能安全读出来，不会因为迁移失败起不来。
    var flowDaysCSV: String?
    /// 被用户逐日取消掉的日期（`CycleMath.dayKey`，逗号分隔）。
    ///
    /// 典型场景：想在 12 月 4 日记一笔，手滑点成了 12 月 3 日。
    /// 取消是**按天**的，不是把整段删掉 —— 12 月 3 日那天不再算经期、不再着色、
    /// 也不会写进「健康」，其余几天原样保留。
    /// 同样用可空字符串存，老库升级时新列是 NULL 也能读出来。
    var canceledDaysCSV: String?
    /// App 写进「健康」后拿到的样本 UUID。
    /// 编辑或删除时按这些 ID 精确回收，避免在健康里留下一堆孤儿样本。
    var healthSampleIDs: [String]
    var originRaw: Int
    var lastSyncDate: Date?
    /// 本地改过、还没推回「健康」。
    var needsHealthSync: Bool

    init(
        uuid: UUID = UUID(),
        startDate: Date = Date(),
        dayCount: Int = 5,
        flow: CycleFlowLevel = .medium,
        note: String = "",
        origin: CycleOrigin = .local
    ) {
        self.uuid = uuid
        self.startDate = Calendar.current.startOfDay(for: startDate)
        self.dayCount = min(15, max(1, dayCount))
        self.flowRaw = flow.rawValue
        self.note = note
        self.flowDaysCSV = ""
        self.canceledDaysCSV = ""
        self.healthSampleIDs = []
        self.originRaw = origin.rawValue
        self.lastSyncDate = nil
        self.needsHealthSync = false
    }

    var flow: CycleFlowLevel {
        get { CycleFlowLevel.from(raw: flowRaw) }
        set { flowRaw = newValue.rawValue }
    }

    var origin: CycleOrigin {
        get { CycleOrigin(rawValue: originRaw) ?? .local }
        set { originRaw = newValue.rawValue }
    }

    var normalizedDayCount: Int { min(15, max(1, dayCount)) }

    /// 这条记录还活在库里吗。
    ///
    /// 记录被删掉之后 SwiftData 会把它标记成失效，再去读它的任何属性都可能直接把进程带走
    /// （`This model instance was invalidated…`）。视图遍历 `@Query` 结果之前先过一道这个判断。
    var isAlive: Bool { modelContext != nil }

    // MARK: 逐日经量

    /// 逐日经量的原始值（0 = 没单独标注）。
    var dayFlowRaws: [Int] {
        get { (flowDaysCSV ?? "").split(separator: ",").compactMap { Int($0) } }
        set { flowDaysCSV = newValue.map(String.init).joined(separator: ",") }
    }

    /// 第 index 天（从 1 开始）**单独**标注的经量；没标注返回 nil。
    func explicitFlow(atDayIndex index: Int) -> CycleFlowLevel? {
        let values = dayFlowRaws
        guard index >= 1, index <= values.count else { return nil }
        let raw = values[index - 1]
        return raw == 0 ? nil : CycleFlowLevel.from(raw: raw)
    }

    /// 第 index 天实际生效的经量：单独标注优先，否则沿用整体经量。
    func flow(atDayIndex index: Int) -> CycleFlowLevel {
        explicitFlow(atDayIndex: index) ?? flow
    }

    func setExplicitFlow(_ level: CycleFlowLevel?, atDayIndex index: Int) {
        guard index >= 1 else { return }
        var values = dayFlowRaws
        while values.count < index { values.append(0) }
        values[index - 1] = level?.rawValue ?? 0
        dayFlowRaws = values
    }

    /// 天数变短后裁掉超出的逐日经量，避免下次改回长天数时冒出旧值。
    func trimDayFlows() {
        var values = dayFlowRaws
        guard values.count > normalizedDayCount else { return }
        values.removeLast(values.count - normalizedDayCount)
        dayFlowRaws = values
    }

    // MARK: 逐日取消（误选了一天时用）

    /// 被取消的日期（`CycleMath.dayKey`）。
    var canceledDayKeys: [Int] {
        get { (canceledDaysCSV ?? "").split(separator: ",").compactMap { Int($0) } }
        set { canceledDaysCSV = newValue.map(String.init).joined(separator: ",") }
    }

    /// 这一天是不是被用户从这次经期里取消了。
    func isCanceled(_ date: Date) -> Bool {
        let key = CycleMath.dayKey(date)
        return canceledDayKeys.contains(key)
    }

    /// 取消 / 恢复某一天。取消只影响这一天，其余几天照旧。
    func setCanceled(_ canceled: Bool, on date: Date) {
        var keys = canceledDayKeys
        let key = CycleMath.dayKey(date)
        if canceled {
            if !keys.contains(key) { keys.append(key) }
        } else {
            keys.removeAll { $0 == key }
        }
        canceledDayKeys = keys.sorted()
    }

    /// 落在本次经期范围内的取消天数。
    var canceledDayCount: Int {
        let keys = Set(dayRange.map { CycleMath.dayKey($0) })
        return canceledDayKeys.filter { keys.contains($0) }.count
    }

    /// 实际还记为经期的天数。
    var activeDayCount: Int {
        max(0, normalizedDayCount - canceledDayCount)
    }

    /// 整段都被取消了 —— 相当于这次记录作废，保存时直接删掉。
    var isFullyCanceled: Bool { activeDayCount == 0 }

    /// 日期改了之后，把已经不在范围内的取消标记丢掉，避免下次改回来时又冒出来。
    func trimCanceledDays() {
        let keys = Set(dayRange.map { CycleMath.dayKey($0) })
        let kept = canceledDayKeys.filter { keys.contains($0) }
        guard kept.count != canceledDayKeys.count else { return }
        canceledDayKeys = kept
    }

    /// 各天用过的经量（按等级顺序），没有单独标注时为空。被取消的天不计入。
    var usedFlowLevels: [(level: CycleFlowLevel, days: Int)] {
        let levels = dayRange.enumerated()
            .filter { !isCanceled($0.element) }
            .map { flow(atDayIndex: $0.offset + 1) }
        let grouped = Dictionary(grouping: levels, by: \.rawValue)
        return CycleFlowLevel.allCases.compactMap { level -> (level: CycleFlowLevel, days: Int)? in
            guard let count = grouped[level.rawValue]?.count, count > 0 else { return nil }
            return (level: level, days: count)
        }
    }

    /// 最后一天（含）。第 1 天就是 `startDate`。
    var endDate: Date {
        let calendar = Calendar.current
        return calendar.date(byAdding: .day, value: normalizedDayCount - 1, to: startDate) ?? startDate
    }

    /// 展开成逐日日期，写「健康」和画月历都用它。
    var dayRange: [Date] {
        let calendar = Calendar.current
        return (0..<normalizedDayCount).compactMap {
            calendar.date(byAdding: .day, value: $0, to: startDate)
        }
    }

    func contains(_ date: Date) -> Bool {
        guard coversRange(date) else { return false }
        // 被取消的那一天不算经期：日历不再着色、当天列表不再多一行。
        return !isCanceled(Calendar.current.startOfDay(for: date))
    }

    /// 这一天是否落在日期范围内（**不看**是否被逐日取消）。
    ///
    /// 「今天」卡片要用它：某天被取消后仍然要把那张卡片留在屏幕上，
    /// 否则开关一关、卡片整体消失，用户会以为记录被整段删了。
    func coversRange(_ date: Date) -> Bool {
        let calendar = Calendar.current
        let day = calendar.startOfDay(for: date)
        let start = calendar.startOfDay(for: startDate)
        guard day >= start else { return false }
        let diff = calendar.dateComponents([.day], from: start, to: day).day ?? 0
        return diff < normalizedDayCount
    }

    /// 第几天（从 1 开始），**不看**是否被取消。
    func rawDayIndex(of date: Date) -> Int? {
        guard coversRange(date) else { return nil }
        let calendar = Calendar.current
        let start = calendar.startOfDay(for: startDate)
        let day = calendar.startOfDay(for: date)
        let diff = calendar.dateComponents([.day], from: start, to: day).day ?? 0
        return diff + 1
    }

    /// 第几天（从 1 开始）；不在范围内返回 nil。
    func dayIndex(of date: Date) -> Int? {
        guard contains(date) else { return nil }
        let calendar = Calendar.current
        let start = calendar.startOfDay(for: startDate)
        let day = calendar.startOfDay(for: date)
        let diff = calendar.dateComponents([.day], from: start, to: day).day ?? 0
        return diff + 1
    }

    /// 第一个还记为经期的日子（第 1 天被取消时会顺延）。
    var firstActiveDay: Date? {
        dayRange.first { !isCanceled($0) }
    }

    /// 最后一个还记为经期的日子。
    var lastActiveDay: Date? {
        dayRange.last { !isCanceled($0) }
    }

    /// 「12月4日 - 12月8日」；同一天只显示一次。首尾被取消时按实际剩下的日子显示。
    var rangeLabel: String {
        guard let first = firstActiveDay, let last = lastActiveDay else {
            return CycleDateText.monthDay.string(from: startDate)
        }
        let start = CycleDateText.monthDay.string(from: first)
        guard last > first else { return start }
        return "\(start) - \(CycleDateText.monthDay.string(from: last))"
    }

    /// 「共 5 天 · 中等」；各天经量不一样时展开成「共 5 天 · 少量 2 天 / 中等 3 天」。
    /// 有被取消的日子时补一句「已取消 N 天」，让用户知道那天没算进来。
    var detailLabel: String {
        let days = max(1, activeDayCount)
        let levels = usedFlowLevels
        let cancelNote = canceledDayCount > 0 ? "（已取消 \(canceledDayCount) 天）" : ""
        guard levels.count > 1 else {
            let single = levels.first?.level ?? flow
            return "共 \(days) 天 · \(single.label)\(cancelNote)"
        }
        let parts = levels.map { "\($0.level.label) \($0.days) 天" }
        return "共 \(days) 天 · " + parts.joined(separator: " / ") + cancelNote
    }
}

/// 经期页面里用到的日期格式（静态缓存，避免每次重绘都新建 DateFormatter）。
private enum CycleDateText {
    static let monthDay: DateFormatter = {
        let f = DateFormatter()
        f.locale = Date.chineseLocale
        f.dateFormat = "M月d日"
        return f
    }()

    static let monthDayWeekday: DateFormatter = {
        let f = DateFormatter()
        f.locale = Date.chineseLocale
        f.dateFormat = "M月d日 EEEE"
        return f
    }()

    static let yearMonth: DateFormatter = {
        let f = DateFormatter()
        f.locale = Date.chineseLocale
        f.dateFormat = "yyyy年M月"
        return f
    }()

    static func monthDayText(_ date: Date) -> String { monthDay.string(from: date) }
    static func monthDayWeekdayText(_ date: Date) -> String { monthDayWeekday.string(from: date) }
    static func yearMonthText(_ date: Date) -> String { yearMonth.string(from: date) }
}

/// 允许外部复用同一套中文日期文案。
enum CycleFormat {
    static func monthDay(_ date: Date) -> String { CycleDateText.monthDayText(date) }
    static func monthDayWeekday(_ date: Date) -> String { CycleDateText.monthDayWeekdayText(date) }
    static func yearMonth(_ date: Date) -> String { CycleDateText.yearMonthText(date) }
}

// MARK: - 统计与预测

struct CycleStats {
    var averageCycleLength: Int = 28
    var averagePeriodLength: Int = 5
    var lastStart: Date?
    var nextStart: Date?
    /// 距离下次经期还有几天；负数表示已经推迟几天。
    var daysUntilNext: Int?
    /// 今天落在经期里时，是第几天。
    var currentDayIndex: Int?
    var recordedCount: Int = 0
    /// 参与平均的周期数（相邻两次开始日的间隔条数）。
    var cycleSampleCount: Int = 0
    /// 周期长度是不是用户手动钉住的（钉住时 `averageCycleLength` 就是那个值）。
    var isLengthManual: Bool = false
}

enum CycleMath {
    /// 一次经期最长记 15 天（模型层的硬上限，`CycleRecord.normalizedDayCount` 同源）。
    static let maxPeriodDays = 15

    static func dayKey(_ date: Date) -> Int {
        Int(Calendar.current.startOfDay(for: date).timeIntervalSince1970)
    }

    static func record(covering date: Date, in records: [CycleRecord]) -> CycleRecord? {
        records.first { $0.contains(date) }
    }

    /// 这一天落在哪条记录的「日期范围」里、但被逐日取消掉了。
    ///
    /// 月历要单独画出这种日子（灰色的虚线圈 + 划掉的数字），
    /// 否则取消之后这一天就彻底回到普通样式，用户看不出自己刚取消过什么。
    static func canceledRecord(_ date: Date, in records: [CycleRecord]) -> CycleRecord? {
        records.first { $0.isCanceled(date) }
    }

    /// 平均周期 / 平均经期 / 预测下次开始日。
    ///
    /// 周期取相邻两次开始日的间隔，只保留 15…60 天的合理值（漏记一次就会冒出
    /// 60 天以上的间隔，那种值一进平均就把预测带偏）；经期长度取最近 6 次。
    ///
    /// 周期平均值用**加权**（越近的周期权重越大），不是简单平均：
    /// 苹果健康就是「最近的周期占更大权重」的口径，而简单平均会被几个月前的老数据拽住，
    /// 最近两次一长一短就常见差 1 天 —— 用户对比时看到的就是「健康 12月7日 / App 12月8日」。
    static func stats(records: [CycleRecord], today: Date = Date()) -> CycleStats {
        let calendar = Calendar.current
        var result = CycleStats()
        result.recordedCount = records.count

        let sorted = records.filter { $0.activeDayCount > 0 }.sorted { $0.startDate < $1.startDate }
        guard let last = sorted.last else { return result }

        var lengths: [Int] = []
        var previous: Date?
        for record in sorted.suffix(7) {
            if let previous,
               let days = calendar.dateComponents(
                   [.day],
                   from: calendar.startOfDay(for: previous),
                   to: calendar.startOfDay(for: record.startDate)
               ).day,
               (15...60).contains(days) {
                lengths.append(days)
            }
            previous = record.startDate
        }

        result.cycleSampleCount = lengths.count
        if !lengths.isEmpty {
            // 权重 1…n（`lengths` 是时间正序，最后一个是最近的一次周期）。
            var weighted = 0.0
            var weights = 0.0
            for (index, value) in lengths.enumerated() {
                let weight = Double(index + 1)
                weighted += Double(value) * weight
                weights += weight
            }
            result.averageCycleLength = min(60, max(15, Int((weighted / weights).rounded())))
        }
        // 手动钉住的周期长度优先：唯一能让预测和「健康」完全对齐的办法。
        let manual = CycleSettings.manualCycleLength
        if manual > 0 {
            result.averageCycleLength = manual
            result.isLengthManual = true
        }

        let periodLengths = sorted.suffix(6).map { max(1, $0.activeDayCount) }
        if !periodLengths.isEmpty {
            let average = Double(periodLengths.reduce(0, +)) / Double(periodLengths.count)
            result.averagePeriodLength = min(15, max(1, Int(average.rounded())))
        }

        result.lastStart = calendar.startOfDay(for: last.startDate)

        let reference: Date
        if let current = record(covering: today, in: sorted) {
            result.currentDayIndex = current.dayIndex(of: today)
            reference = calendar.startOfDay(for: current.startDate)
        } else {
            reference = calendar.startOfDay(for: last.startDate)
        }
        if let next = calendar.date(byAdding: .day, value: result.averageCycleLength, to: reference) {
            result.nextStart = next
            result.daysUntilNext = calendar.dateComponents(
                [.day],
                from: calendar.startOfDay(for: today),
                to: next
            ).day
        }
        return result
    }

    /// 预测的经期日（还没过完的那一段）。已经过去的日子不再画预测，免得月历里一片虚线圈。
    static func predictedDayKeys(stats: CycleStats, today: Date = Date()) -> Set<Int> {
        guard let next = stats.nextStart else { return [] }
        let calendar = Calendar.current
        let todayStart = calendar.startOfDay(for: today)
        var keys: Set<Int> = []
        for offset in 0..<max(1, stats.averagePeriodLength) {
            guard let day = calendar.date(byAdding: .day, value: offset, to: next) else { continue }
            guard calendar.startOfDay(for: day) >= todayStart else { continue }
            keys.insert(dayKey(day))
        }
        return keys
    }

    static func isPeriodDay(_ date: Date, records: [CycleRecord]) -> Bool {
        record(covering: date, in: records) != nil
    }
}

// MARK: - 取消痕迹（记录删掉之后也要记住）

/// 在 App 里删掉过的经期（开始日的 `CycleMath.dayKey`）。
///
/// 「健康」同步靠它挡住重复拉取；月历也读同一份名单 —— 这次经期已经删了，
/// 这一天就不该再有任何标记，哪怕它正好是「今天」。
enum CycleDeletedPeriods {
    static let defaultsKey = "flowtask.cycleTombstones"
    private static let maxCount = 400
    /// 内存缓存：月历每一格都要问一次「这天删过没有」，
    /// 一屏 42 格 × 前后几个月的页面，每次都去 UserDefaults 反序列化一遍太浪费。
    private static var cache: Set<Int>?

    static func keys() -> Set<Int> {
        if let cache { return cache }
        let stored = Set(UserDefaults.standard.array(forKey: defaultsKey) as? [Int] ?? [])
        let kept = sanitize(stored)
        cache = kept
        return kept
    }

    static func contains(_ date: Date) -> Bool {
        keys().contains(CycleMath.dayKey(date))
    }

    static func add(_ key: Int) {
        var values = keys()
        guard values.insert(key).inserted else { return }
        store(values)
    }

    static func remove(_ key: Int) {
        var values = keys()
        guard values.remove(key) != nil else { return }
        store(values)
    }

    /// 启动体检：把明显不对的键清掉，顺便把缓存同步成盘上的值。
    static func prune() {
        store(keys())
    }

    private static func sanitize(_ values: Set<Int>) -> Set<Int> {
        // 2000-01-01 之前 / 今天 + 400 天之后的键不可能对应一条真实经期。
        let floor = 946_684_800
        let ceiling = CycleMath.dayKey(Date().addingTimeInterval(400 * 86_400))
        // 半年前的「已删除」不再拦着。
        //
        // 这颗钉子原本是**永不过期**的：只要在 App 里删过一次（或者记录被清理过），
        // 那个开始日就被永久标记，以后在「健康」里重新记同一天也永远拉不回来 ——
        // 用户看到的就是「健康里记了，App 里没有」。删的时候本 App 写进健康的样本
        // 其实已经删掉了，钉子只需要管住删除后这一小段时间。
        let expiry = CycleMath.dayKey(Date().addingTimeInterval(-180 * 86_400))
        let kept = values.filter { $0 >= max(floor, expiry) && $0 <= ceiling }
        return Set(kept.sorted().suffix(maxCount))
    }

    private static func store(_ values: Set<Int>) {
        let kept = sanitize(values)
        cache = kept
        UserDefaults.standard.set(Array(kept).sorted(), forKey: defaultsKey)
    }
}

/// 用户点名取消掉的日期。
///
/// 为什么光靠记录不够：一次记录只剩最后一天时，取消那一天会把整次记录收掉。
/// 记录一没，那天就再也查不到「被取消」的痕迹，月历只能按普通日期画 ——
/// 可「今天」恰好是这一天时，蓝圈 / 蓝底会重新冒出来，看着像取消没生效。
/// 所以这里按绝对日期再记一份：名单里的日子一律按普通日期画，连「今天」的高亮也不给。
enum CycleCancelMarks {
    private static let key = "flowtask.cycleCanceledDays"
    private static let maxCount = 800
    /// 同 `CycleDeletedPeriods`：缓存一份，别让月历每格都去反序列化一次。
    private static var cache: Set<Int>?

    static func keys() -> Set<Int> {
        if let cache { return cache }
        let stored = Set(UserDefaults.standard.array(forKey: key) as? [Int] ?? [])
        let kept = sanitize(stored)
        cache = kept
        return kept
    }

    static func contains(_ date: Date) -> Bool {
        keys().contains(CycleMath.dayKey(date))
    }

    /// 月历用：这一天被取消过（逐日取消，或整次记录已经删掉）。
    static func isMarked(_ date: Date) -> Bool {
        contains(date) || CycleDeletedPeriods.contains(date)
    }

    static func add(_ dates: [Date]) {
        guard !dates.isEmpty else { return }
        var values = keys()
        for date in dates { values.insert(CycleMath.dayKey(date)) }
        store(values)
    }

    static func add(_ date: Date) {
        add([date])
    }

    static func remove(_ date: Date) {
        var values = keys()
        guard values.remove(CycleMath.dayKey(date)) != nil else { return }
        store(values)
    }

    /// 启动体检。
    static func prune() {
        store(keys())
    }

    /// 太老的日期以后也不会再是「今天」，顺手清掉，避免名单越攒越长。
    private static func sanitize(_ values: Set<Int>) -> Set<Int> {
        let cutoff = CycleMath.dayKey(Date().addingTimeInterval(-400 * 86_400))
        var kept = values.filter { $0 >= cutoff }.sorted()
        if kept.count > maxCount { kept = Array(kept.suffix(maxCount)) }
        return Set(kept)
    }

    private static func store(_ values: Set<Int>) {
        let kept = sanitize(values)
        cache = kept
        UserDefaults.standard.set(Array(kept).sorted(), forKey: key)
    }
}

extension Array {
    /// 按固定长度切段；最后一段可以不满。
    func chunked(into size: Int) -> [[Element]] {
        guard size > 0, count > size else { return isEmpty ? [] : [self] }
        var chunks: [[Element]] = []
        var index = 0
        while index < count {
            let end = Swift.min(index + size, count)
            chunks.append(Array(self[index..<end]))
            index = end
        }
        return chunks
    }
}
