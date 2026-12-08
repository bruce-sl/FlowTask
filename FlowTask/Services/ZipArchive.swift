import Foundation
import Compression

/// 最小可用的 ZIP 读取器（只读，不写）。
///
/// 为什么需要它：Days Matter 导出的 `.dmbaks` 备份**其实是一个 ZIP 压缩包**
/// （文件头 `50 4B 03 04`），里面装着 `.dmbak`（hex + AES 的密文）或直接是 JSON。
/// 早前几版一直以为它是单文件或「包」，读到 402,256 字节的 ZIP 内容当然解不开。
///
/// 不用第三方库的原因：整个 App 一直坚持零依赖，而 ZIP 的读取部分其实很小 ——
/// 扫一遍中央目录拿到条目表，再按条目的偏移取数据，deflate 交给系统的
/// `Compression` 框架（`COMPRESSION_ZLIB` 处理的就是裸 deflate 流）。
///
/// 支持范围：stored（0）与 deflate（8）两种压缩方式、普通 zip 与 zip64 的条目表探测。
/// 不支持：加密 ZIP、分卷、需要密码的条目 —— 遇到就跳过，交给上层报「认不出格式」。
enum ZipArchive {

    /// 中央目录里的一条记录。
    struct Entry {
        let name: String
        let method: UInt16
        let compressedSize: Int
        let uncompressedSize: Int
        let localHeaderOffset: Int
        /// WinZip AES 的强度（1/2/3）。非加密条目是 0。
        let aesStrength: Int
        /// 加密条目里「真正的压缩方法」，写在 0x9901 扩展字段里。
        let realMethod: UInt16

        var isDirectory: Bool { name.hasSuffix("/") }
        var fileExtension: String { (name as NSString).pathExtension.lowercased() }
        /// method 99 本身就是 WinZip AES 的固定标记；强度解析失败时也当加密处理，
        /// 否则会被当成普通条目直接解，出来全是乱码。
        var isEncrypted: Bool { aesStrength > 0 || method == 99 }

        /// 解出来之后该用哪种方式还原：加密条目看 `realMethod`，普通条目看 `method`。
        var effectiveMethod: UInt16 { isEncrypted ? realMethod : method }
    }

    /// 密码不对（或包里每一条都加密了但没给密码）时上层要知道「差的是密码，不是格式」。
    enum ArchiveError: Error {
        case passwordRequired
        case wrongPassword
    }

    /// 是不是 ZIP（含空包、分卷的魔数）。
    static func looksLikeZip(_ data: Data) -> Bool {
        guard data.count >= 4 else { return false }
        let head = [UInt8](data.prefix(4))
        return head == [0x50, 0x4B, 0x03, 0x04]   // 普通条目
            || head == [0x50, 0x4B, 0x05, 0x06]   // 空包（只有结尾记录）
            || head == [0x50, 0x4B, 0x07, 0x08]   // 分卷
    }

    // MARK: 条目表

    /// 读出中央目录里的全部条目。解不出（损坏、zip64 结构异常）就返回空数组。
    static func entries(in data: Data) -> [Entry] {
        let bytes = [UInt8](data)
        guard let eocd = endOfCentralDirectory(in: bytes) else { return [] }

        let total = u16(bytes, eocd + 10) ?? 0
        var offset = u32(bytes, eocd + 16) ?? 0
        guard total > 0, offset >= 0, offset < bytes.count else { return [] }

        var result: [Entry] = []
        for _ in 0..<total {
            guard u32(bytes, offset) == 0x02014B50 else { break }
            let method = u16(bytes, offset + 10) ?? 0
            let compressed = u32(bytes, offset + 20) ?? 0
            let uncompressed = u32(bytes, offset + 24) ?? 0
            let nameLength = u16(bytes, offset + 28) ?? 0
            let extraLength = u16(bytes, offset + 30) ?? 0
            let commentLength = u16(bytes, offset + 32) ?? 0
            let localOffset = u32(bytes, offset + 42) ?? 0

            let nameStart = offset + 46
            guard nameStart + nameLength <= bytes.count else { break }
            let name = String(
                decoding: bytes[nameStart..<(nameStart + nameLength)],
                as: UTF8.self
            )

            // 加密标记藏在扩展字段里：0x9901 → 版本(2) "AE"(2) 强度(1) 真实方法(2)。
            var strength = 0
            var realMethod: UInt16 = 0
            if extraLength > 0,
               nameStart + nameLength + extraLength <= bytes.count {
                let extraStart = nameStart + nameLength
                var cursor = extraStart
                let extraEnd = extraStart + extraLength
                while cursor + 4 <= extraEnd {
                    guard let tag = u16(bytes, cursor), let size = u16(bytes, cursor + 2) else { break }
                    let body = cursor + 4
                    if tag == 0x9901, size >= 7, body + 7 <= extraEnd {
                        // 2 字节版本 + 「AE」两个字节 + 1 字节强度 + 2 字节真实方法
                        strength = Int(bytes[body + 4])
                        realMethod = UInt16(bytes[body + 5]) | (UInt16(bytes[body + 6]) << 8)
                    }
                    cursor = body + size
                }
            }

            // 0xFFFFFFFF 表示「真值在 zip64 扩展字段里」，这个包里不该出现，跳过更安全。
            if compressed != 0xFFFFFFFF, localOffset != 0xFFFFFFFF {
                result.append(Entry(
                    name: name,
                    method: UInt16(truncatingIfNeeded: method),
                    compressedSize: compressed,
                    uncompressedSize: uncompressed,
                    localHeaderOffset: localOffset,
                    aesStrength: strength,
                    realMethod: realMethod
                ))
            }

            offset = nameStart + nameLength + extraLength + commentLength
        }
        return result
    }

    // MARK: 取数据

    /// 取出某一条的原始内容（已解密、已解压）。解不开返回 nil。
    ///
    /// 加密条目（WinZip AES）要密码：`password` 传 nil 时一律返回 nil，
    /// 上层据此判断「这份备份是加密的」。
    static func data(for entry: Entry, in archive: Data, password: String? = nil) -> Data? {
        let bytes = [UInt8](archive)
        let local = entry.localHeaderOffset
        guard u32(bytes, local) == 0x04034B50 else { return nil }
        let nameLength = u16(bytes, local + 26) ?? 0
        let extraLength = u16(bytes, local + 28) ?? 0
        let start = local + 30 + nameLength + extraLength
        guard start >= 0, entry.compressedSize > 0, start + entry.compressedSize <= bytes.count else {
            return nil
        }

        var payload = Array(bytes[start..<(start + entry.compressedSize)])

        if entry.isEncrypted {
            guard let password else { return nil }
            // 强度没解析出来（有些打包工具把 0x9901 写在别处）就三档都试一遍：
            // 强度错了 salt 长度就错，密码校验值必然对不上，试错的代价很小。
            let strengths = entry.aesStrength > 0 ? [entry.aesStrength] : [1, 2, 3]
            var decrypted: [UInt8]?
            for strength in strengths {
                if let result = ZipAESCrypto.decrypt(
                    payload: payload,
                    password: password,
                    strength: strength
                ) {
                    decrypted = result
                    break
                }
            }
            guard let decrypted else { return nil }
            payload = decrypted
        }

        // 加密条目真正的压缩方式写在扩展字段里；没读到就把 deflate / stored 都试一次。
        let methods: [UInt16] = entry.isEncrypted && entry.realMethod == 0
            ? [8, 0]
            : [entry.effectiveMethod]

        for method in methods {
            switch method {
            case 0:
                // stored：解出来的就是原文
                if entry.isEncrypted { return Data(payload) }
                return Data(payload)
            case 8:
                if let inflated = inflate(payload, hint: entry.uncompressedSize) {
                    return Data(inflated)
                }
            default:
                continue
            }
        }
        return nil
    }

    /// 包里有没有加密条目。加密但没给密码时，上层就该弹密码输入而不是说「格式不认识」。
    static func isEncrypted(_ archive: Data) -> Bool {
        entries(in: archive).contains(where: \.isEncrypted)
    }

    /// 把所有不是目录的条目按「像不像数据」排一下交回去。
    ///
    /// 排序规则：`.dmbak / .idmbak / .json` 这类优先，其次是体积大的 ——
    /// 备份包里常带说明文件和封面图，先试数据文件能少走弯路。
    static func payloads(in archive: Data, password: String? = nil) -> [(name: String, data: Data)] {
        let preferred = ["dmbak", "dmbaks", "dmabak", "dmabaks", "idmbak", "idmbaks", "json", "txt", "plist"]
        let ordered = entries(in: archive)
            .filter { !$0.isDirectory && $0.compressedSize > 0 }
            .sorted { lhs, rhs in
                let left = preferred.firstIndex(of: lhs.fileExtension) ?? preferred.count
                let right = preferred.firstIndex(of: rhs.fileExtension) ?? preferred.count
                if left != right { return left < right }
                return lhs.uncompressedSize > rhs.uncompressedSize
            }

        return ordered.compactMap { entry in
            guard let data = data(for: entry, in: archive, password: password) else { return nil }
            return (entry.name, data)
        }
    }

    // MARK: 底层读取

    /// 结尾记录（EOCD）在包的最末尾，后面可能跟着最多 64KB 的注释，所以从后往前扫。
    private static func endOfCentralDirectory(in bytes: [UInt8]) -> Int? {
        guard bytes.count >= 22 else { return nil }
        let floor = max(0, bytes.count - 22 - 0xFFFF)
        var index = bytes.count - 22
        while index >= floor {
            if u32(bytes, index) == 0x06054B50 { return index }
            index -= 1
        }
        return nil
    }

    private static func u16(_ bytes: [UInt8], _ offset: Int) -> Int? {
        guard offset >= 0, offset + 2 <= bytes.count else { return nil }
        return Int(bytes[offset]) | (Int(bytes[offset + 1]) << 8)
    }

    private static func u32(_ bytes: [UInt8], _ offset: Int) -> Int? {
        guard offset >= 0, offset + 4 <= bytes.count else { return nil }
        return Int(bytes[offset])
            | (Int(bytes[offset + 1]) << 8)
            | (Int(bytes[offset + 2]) << 16)
            | (Int(bytes[offset + 3]) << 24)
    }

    /// 裸 deflate 解压。
    ///
    /// `compression_decode_buffer` 在输出缓冲不够时返回 0，所以按「中央目录里记的原大小」
    /// 先给一次机会，不够就放大重试 —— 有些打包工具写的大小是 0 或不准。
    private static func inflate(_ input: [UInt8], hint: Int) -> [UInt8]? {
        if input.isEmpty { return [] }
        var capacity = max(hint > 0 ? hint : input.count * 8, 64 * 1024)

        for _ in 0..<4 {
            var output = [UInt8](repeating: 0, count: capacity)
            let written = compression_decode_buffer(
                &output, capacity,
                input, input.count,
                nil, COMPRESSION_ZLIB
            )
            if written > 0 { return Array(output[0..<written]) }
            capacity *= 4
            if capacity > 96 * 1024 * 1024 { break }
        }
        return nil
    }
}
