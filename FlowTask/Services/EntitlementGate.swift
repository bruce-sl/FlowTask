import Foundation

/// 判断**当前这个安装包的签名**里到底带没带某项系统能力。
///
/// 为什么需要这个：本项目的安装包是 CI 编的未签名 IPA，再由 AltStore / SideStore
/// 用**免费 Apple ID** 重新签名。免费描述文件只支持极少数能力，`com.apple.developer.healthkit`
/// 必然不在其中。而 HealthKit 在缺少该权限时**没有 error 通道**——任何一次
/// `HKHealthStore` 调用都会以不可捕获的 ObjC 异常直接结束进程，界面上看就是「打开就闪退」。
///
/// 所以只能在使用之前先自查：读 App 包里的 `embedded.mobileprovision`（重签名一定会带上它），
/// 里面是明文 plist，找一下键名就知道有没有这项能力。
enum EntitlementGate {
    /// 描述文件里的键名是否包含 `key`。
    ///
    /// 没有描述文件时（模拟器 / 开发机直装 / Xcode 直接跑）返回 `true`：那类环境由系统
    /// 正常判定，不需要也不应该被这里拦掉。
    static func has(_ key: String) -> Bool {
        guard let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
              let data = try? Data(contentsOf: url) else {
            return true
        }
        // 描述文件是 CMS 签名包，中间那段 XML plist 是明文；用 isoLatin1 保证任何字节都能解码。
        guard let text = String(data: data, encoding: .isoLatin1) else { return true }
        return text.contains(key)
    }

    /// 这个安装包能不能用 HealthKit。
    static var hasHealthKit: Bool { has("com.apple.developer.healthkit") }
}
