import Foundation
import CommonCrypto

/// WinZip AES（ZIP 里的 method 99 / AE-1·AE-2）解密。
///
/// 为什么需要：Days Matter 导出的 `.idmbak(s)` 不只是 ZIP，条目还是**加密**的 ——
/// 本地头第 9、10 字节是 `63 00`（=99），那是 WinZip AES 的压缩方法标记。
/// 上一版只做了 ZIP 解压，遇到 99 直接放弃，所以用户看到的还是「认不出这个备份的格式」。
///
/// 格式（PKWARE APPNOTE 里 WinZip 那一段）：
/// - 条目数据 = salt ‖ password verification(2) ‖ 密文 ‖ auth code(10)
/// - salt 长度由强度决定：AE-1 8、AE-2 12、AE-3 16
/// - 真正用哪种压缩写在 0x9901 扩展字段里（本地头里那个 99 只是占位）
/// - 密钥 = PBKDF2-HMAC-SHA1(密码, salt, 1000 次)，产出 2×keyLen+2：
///   前 keyLen 是 AES 密钥、接着 keyLen 是 HMAC 密钥、最后 2 字节做密码校验
/// - 密文用 AES-CTR（计数器是 16 字节小端，从 1 开始）
///
/// CommonCrypto 没有现成的 CTR，这里自己拼：把计数器序列一次性做 ECB 加密，再和密文异或。
enum ZipAESCrypto {

    struct KeyMaterial {
        let aesKey: Data
        let hmacKey: Data
        let verification: UInt16
    }

    /// 强度 → 密钥长度。AE-1 / AE-2 / AE-3 分别是 128 / 192 / 256 位。
    static func keyLength(forStrength strength: Int) -> Int {
        switch strength {
        case 1: return 16
        case 2: return 24
        default: return 32
        }
    }

    /// 强度 → salt 长度。
    static func saltLength(forStrength strength: Int) -> Int {
        switch strength {
        case 1: return 8
        case 2: return 12
        default: return 16
        }
    }

    /// PBKDF2-HMAC-SHA1 派生三段密钥。密码不对时返回的 `verification` 就对不上。
    static func derive(password: String, salt: Data, strength: Int) -> KeyMaterial? {
        let keyLength = keyLength(forStrength: strength)
        let total = keyLength * 2 + 2
        var derived = [UInt8](repeating: 0, count: total)
        let passwordBytes = Array(password.utf8)

        let status: Int32 = passwordBytes.withUnsafeBufferPointer { pw -> Int32 in
            salt.withUnsafeBytes { raw -> Int32 in
                guard let saltPtr = raw.bindMemory(to: UInt8.self).baseAddress else {
                    return Int32(kCCParamError)
                }
                // 密码为空时 baseAddress 是 nil，CommonCrypto 接受 nil + 长度 0，
                // 所以这里不能提前 return，交给它自己判断。
                if let pwPtr = pw.baseAddress {
                    return pwPtr.withMemoryRebound(to: Int8.self, capacity: pw.count) { typed in
                        CCKeyDerivationPBKDF(
                            CCPBKDFAlgorithm(kCCPBKDF2),
                            typed, pw.count,
                            saltPtr, salt.count,
                            CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA1),
                            1000,
                            &derived,
                            total
                        )
                    }
                }
                return CCKeyDerivationPBKDF(
                    CCPBKDFAlgorithm(kCCPBKDF2),
                    nil, 0,
                    saltPtr, salt.count,
                    CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA1),
                    1000,
                    &derived,
                    total
                )
            }
        }
        guard status == kCCSuccess else { return nil }

        let verification = UInt16(derived[keyLength * 2]) | (UInt16(derived[keyLength * 2 + 1]) << 8)
        return KeyMaterial(
            aesKey: Data(derived[0..<keyLength]),
            hmacKey: Data(derived[keyLength..<(keyLength * 2)]),
            verification: verification
        )
    }

    /// 解开一条已加密的条目数据。
    ///
    /// - Parameters:
    ///   - payload: 条目的原始字节（从 salt 开始）
    ///   - password: 候选密码
    ///   - strength: 1 / 2 / 3，来自 0x9901 扩展字段
    static func decrypt(payload: [UInt8], password: String, strength: Int) -> [UInt8]? {
        let saltLen = saltLength(forStrength: strength)
        // salt + 2 字节校验 + 10 字节认证码，比这还短肯定不是合法条目
        guard payload.count > saltLen + 2 + 10 else { return nil }

        let salt = Data(payload[0..<saltLen])
        guard let material = derive(password: password, salt: salt, strength: strength) else { return nil }

        // 先过密码校验值：不对就立刻返回，省掉整段解密
        let stored = UInt16(payload[saltLen]) | (UInt16(payload[saltLen + 1]) << 8)
        guard stored == material.verification else { return nil }

        let cipherStart = saltLen + 2
        let cipherEnd = payload.count - 10
        guard cipherEnd > cipherStart else { return nil }
        let cipher = Array(payload[cipherStart..<cipherEnd])

        guard let plain = ctr(cipher, key: material.aesKey) else { return nil }

        // AE-2 不写 CRC，靠这 10 字节认证码判断有没有解错（密码碰巧蒙对校验值时这里会拦住）。
        if let auth = authenticationCode(cipher: cipher, hmacKey: material.hmacKey) {
            let expected = Array(payload[cipherEnd..<payload.count])
            if auth != expected { return nil }
        }
        return plain
    }

    // MARK: 底层

    /// AES-CTR：计数器 16 字节小端、从 1 开始。
    private static func ctr(_ input: [UInt8], key: Data) -> [UInt8]? {
        guard !input.isEmpty else { return [] }
        let blockCount = (input.count + 15) / 16

        // 一次性拼好 N 个计数块，做一遍 ECB 加密，比逐块调用省得多。
        var counters = [UInt8](repeating: 0, count: blockCount * 16)
        for index in 0..<blockCount {
            let value = UInt32(index + 1)
            let base = index * 16
            counters[base] = UInt8(truncatingIfNeeded: value)
            counters[base + 1] = UInt8(truncatingIfNeeded: value >> 8)
            counters[base + 2] = UInt8(truncatingIfNeeded: value >> 16)
            counters[base + 3] = UInt8(truncatingIfNeeded: value >> 24)
        }

        guard let keystream = ecbEncrypt(counters, key: key), keystream.count >= input.count else {
            return nil
        }
        var output = [UInt8](repeating: 0, count: input.count)
        for index in 0..<input.count {
            output[index] = input[index] ^ keystream[index]
        }
        return output
    }

    private static func ecbEncrypt(_ input: [UInt8], key: Data) -> [UInt8]? {
        guard !input.isEmpty, input.count % 16 == 0 else { return nil }
        var output = [UInt8](repeating: 0, count: input.count + 16)
        var moved = 0

        let status = key.withUnsafeBytes { keyBytes -> CCCryptorStatus in
            CCCrypt(
                CCOperation(kCCEncrypt),
                CCAlgorithm(kCCAlgorithmAES),
                CCOptions(kCCOptionECBMode),
                keyBytes.baseAddress, key.count,
                nil,
                input, input.count,
                &output, output.count,
                &moved
            )
        }
        guard status == kCCSuccess, moved == input.count else { return nil }
        return Array(output[0..<moved])
    }

    /// HMAC-SHA1 取前 10 字节，就是 WinZip AES 的认证码。
    private static func authenticationCode(cipher: [UInt8], hmacKey: Data) -> [UInt8]? {
        var mac = [UInt8](repeating: 0, count: Int(CC_SHA1_DIGEST_LENGTH))
        hmacKey.withUnsafeBytes { keyBytes in
            CCHmac(
                CCHmacAlgorithm(kCCHmacAlgSHA1),
                keyBytes.baseAddress, hmacKey.count,
                cipher, cipher.count,
                &mac
            )
        }
        // 全 0 说明 CCHmac 没写进去（极不可能），当作失败，别放过一条错数据。
        if mac.allSatisfy({ $0 == 0 }) { return nil }
        return Array(mac[0..<10])
    }
}
