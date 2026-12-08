import SwiftUI
import UIKit

// MARK: - 图标配色

/// 图标配色和 App 里的浅色底一一对应（樱粉 / 肉色 / 雾紫 / 奶油 / 薄荷 / 雾蓝），
/// 外加三套按参考图做的「可爱款」：星夜、奶黄星、晴空云。
///
/// 图标用的是这些颜色的**饱和版**：白心压在 #FDF1F4 这种很淡的底上根本看不出来，
/// 所以每一套都往深里调了一档，色相保持一致，换图标和换底色不会打架。
enum AppIconPalette: String, CaseIterable, Identifiable {
    case blush
    case peach
    case lilac
    case cream
    case mint
    case mist
    case starry
    case honey
    case sky
    // 原版四色：最早那版「白心 + 对勾」的插画，只把底色换成低饱和的粉 / 紫 / 蓝 / 青。
    // 这几套没有鹿角版本 —— 原版本来就没有角，加了反而不像「最开始那个」。
    case retroPink
    case retroViolet
    case retroBlue
    case retroTeal

    var id: String { rawValue }

    /// 老九套（有鹿角版本）与原版四色（没有）分开陈列。
    var isRetro: Bool {
        switch self {
        case .retroPink, .retroViolet, .retroBlue, .retroTeal: return true
        default: return false
        }
    }

    var supportsAntlers: Bool { !isRetro }

    var title: String {
        switch self {
        case .blush: return "樱粉"
        case .peach: return "肉色"
        case .lilac: return "雾紫"
        case .cream: return "奶油"
        case .mint: return "薄荷"
        case .mist: return "雾蓝"
        case .starry: return "星夜"
        case .honey: return "奶黄星"
        case .sky: return "晴空云"
        case .retroPink: return "原版·粉"
        case .retroViolet: return "原版·紫"
        case .retroBlue: return "原版·蓝"
        case .retroTeal: return "原版·青"
        }
    }

    /// 资源名后缀。主图标是 `AppIcon`，其余是 `AppIconPeach` / `AppIconPeachAntler` …
    ///
    /// 注意 `.blush` 也要给 "Blush"：主图标自己虽然叫 `AppIcon`，但它的
    /// **预览图**叫 `IconPreviewBlush`、鹿角版叫 `AppIconBlushAntler`。
    /// 以前这里对 `.blush` 返回空串，拼出来的预览名是 `IconPreview`（不存在），
    /// 于是「当前图标」大图和第一个色块一直是空白 —— 用户看到的「切换图标有 bug」就是这个。
    var assetSuffix: String {
        switch self {
        case .blush: return "Blush"
        case .peach: return "Peach"
        case .lilac: return "Lilac"
        case .cream: return "Cream"
        case .mint: return "Mint"
        case .mist: return "Mist"
        case .starry: return "Starry"
        case .honey: return "Honey"
        case .sky: return "Sky"
        case .retroPink: return "RetroPink"
        case .retroViolet: return "RetroViolet"
        case .retroBlue: return "RetroBlue"
        case .retroTeal: return "RetroTeal"
        }
    }

    /// 设置页里的小色点
    var swatch: Color {
        switch self {
        case .blush: return Color(hex: "#FF8FB1")
        case .peach: return Color(hex: "#F2A279")
        case .lilac: return Color(hex: "#9B7BE8")
        case .cream: return Color(hex: "#F3BC5E")
        case .mint: return Color(hex: "#57C6A1")
        case .mist: return Color(hex: "#6D96EF")
        case .starry: return Color(hex: "#4C5BC0")
        case .honey: return Color(hex: "#F0A93C")
        case .sky: return Color(hex: "#5B9BE0")
        case .retroPink: return Color(hex: "#E7A3B4")
        case .retroViolet: return Color(hex: "#AE92DF")
        case .retroBlue: return Color(hex: "#7E9CE0")
        case .retroTeal: return Color(hex: "#7FCFD0")
        }
    }
}

// MARK: - 一套具体图标

/// 「配色 + 有没有鹿角」= 一套图标。默认那套（樱粉、不带鹿角）就是 App 的主图标，
/// 不需要调用系统接口切换。
struct AppIconOption: Identifiable, Equatable {
    let palette: AppIconPalette
    let antlers: Bool

    var id: String { palette.rawValue + (antlers ? "-antler" : "") }

    /// 主图标在安装包里就叫 `AppIcon`（没有配色后缀），其余都带后缀。
    var assetName: String {
        if isPrimary { return "AppIcon" }
        return "AppIcon" + palette.assetSuffix + (antlers ? "Antler" : "")
    }

    /// 设置页预览用的普通图片（appiconset 不能直接喂给 `Image`）
    var previewName: String { "IconPreview" + palette.assetSuffix + (antlers ? "Antler" : "") }

    var isPrimary: Bool { palette == .blush && !antlers }

    var title: String { palette.title + (antlers ? " · 鹿角" : "") }

    /// 原版四色只有「纯心形」一套。
    static let retroOptions: [AppIconOption] = AppIconPalette.allCases
        .filter(\.isRetro)
        .map { AppIconOption(palette: $0, antlers: false) }

    /// 老九套（可带鹿角）。
    static let classicOptions: [AppIconOption] = AppIconPalette.allCases
        .filter { !$0.isRetro }
        .flatMap { palette in
            [AppIconOption(palette: palette, antlers: false),
             AppIconOption(palette: palette, antlers: true)]
        }

    static let all: [AppIconOption] = classicOptions + retroOptions
}

enum AppIconError: LocalizedError {
    case unsupported
    case notBundled
    case system(String)

    var errorDescription: String? {
        switch self {
        case .unsupported:
            return "这台设备不支持更换 App 图标。"
        case .notBundled:
            return "当前安装包里没有这套图标，可能是打包时漏掉了。"
        case .system(let message):
            return message
        }
    }
}

// MARK: - 系统接口

/// 换图标就是 `setAlternateIconName`：图标文件本身在安装包里，系统只是换一个「用哪一套」的标记。
///
/// 两个坑：
/// 1. `actool` 生成 `CFBundleAlternateIcons` 时，key 不一定是资源名（可能把 `AppIcon` 前缀去掉），
///    所以这里按「精确匹配 → 去掉前缀匹配」两种方式找，找不到就让 UI 把那套标灰，不会瞎传名字。
/// 2. 名字必须来自 Info.plist 里声明过的 key，传一个没声明的名字会直接报错。
enum AppIcons {
    /// 安装包里声明了哪些可切换图标。只解析一次 plist，之后直接复用。
    static let bundledKeys: [String] = {
        var keys: Set<String> = []
        for name in ["CFBundleIcons", "CFBundleIcons~ipad"] {
            guard let dict = Bundle.main.infoDictionary?[name] as? [String: Any],
                  let alternates = dict["CFBundleAlternateIcons"] as? [String: Any] else { continue }
            keys.formUnion(alternates.keys)
        }
        return keys.sorted()
    }()

    @MainActor
    static var supportsAlternateIcons: Bool {
        UIApplication.shared.supportsAlternateIcons
    }

    /// 资源名 → Info.plist 里的 key。主图标返回 nil。
    static func resolvedKey(for option: AppIconOption) -> String? {
        guard !option.isPrimary else { return nil }
        let keys = bundledKeys
        if keys.contains(option.assetName) { return option.assetName }
        let tail = option.assetName.replacingOccurrences(of: "AppIcon", with: "").lowercased()
        guard !tail.isEmpty else { return nil }
        return keys.first { key in
            let lower = key.lowercased()
            return lower == tail || lower.hasSuffix(tail)
        }
    }

    static func isAvailable(_ option: AppIconOption) -> Bool {
        option.isPrimary || resolvedKey(for: option) != nil
    }

    /// 系统当前正在用的那套
    @MainActor
    static var current: AppIconOption {
        guard let name = UIApplication.shared.alternateIconName else {
            return AppIconOption(palette: .blush, antlers: false)
        }
        return AppIconOption.all.first { resolvedKey(for: $0) == name }
            ?? AppIconOption(palette: .blush, antlers: false)
    }

    /// 切换图标。已经在用这套时什么都不做（避免 iOS 反复弹「您已更改图标」）。
    @MainActor
    static func apply(_ option: AppIconOption) async throws {
        guard supportsAlternateIcons else { throw AppIconError.unsupported }
        let target = resolvedKey(for: option)
        if !option.isPrimary && target == nil { throw AppIconError.notBundled }
        if UIApplication.shared.alternateIconName == target { return }

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            UIApplication.shared.setAlternateIconName(target) { error in
                if let error {
                    continuation.resume(throwing: AppIconError.system(error.localizedDescription))
                } else {
                    continuation.resume()
                }
            }
        }
    }
}
