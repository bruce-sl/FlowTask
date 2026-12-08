import SwiftUI
import UIKit

// MARK: - 页面底色

/// 全 App 的页面底色。
///
/// 之前所有页面都用 `UIColor.systemBackground`，深色模式下就是纯黑 —— 卡片、
/// 分割线、面板全挤在同一个亮度上，看起来又闷又平。这里改成一套「抬起来的深色」：
/// 底色比纯黑浅一档，面板 / 卡片 / 分割线再逐级提亮，层次就出来了。
///
/// 默认的「石墨」就是参考图的 #191919。
enum AppBackground: String, CaseIterable, Identifiable {
    case graphite
    case ink
    case slate
    case midnight
    case forest
    case sand
    // 浅色（白天用）：都很淡，当页面底不抢内容；选了其中任意一个，
    // App 会切到浅色外观，卡片变成白底，字用系统的深色。
    case blush
    case peach
    case lilac
    case cream
    case mint
    case mist
    case moon

    var id: String { rawValue }

    var title: String {
        switch self {
        case .graphite: return "石墨"
        case .ink: return "纯黑"
        case .slate: return "深空灰"
        case .midnight: return "夜蓝"
        case .forest: return "松绿"
        case .sand: return "暖褐"
        case .blush: return "樱粉"
        case .peach: return "肉色"
        case .lilac: return "雾紫"
        case .cream: return "奶油"
        case .mint: return "薄荷"
        case .mist: return "雾蓝"
        case .moon: return "月白"
        }
    }

    /// 页面底图色
    var hex: String {
        switch self {
        case .graphite: return "#191919"
        case .ink: return "#000000"
        case .slate: return "#232326"
        case .midnight: return "#12161F"
        case .forest: return "#111A16"
        case .sand: return "#1E1815"
        case .blush: return "#FDF1F4"
        case .peach: return "#FCF0E7"
        case .lilac: return "#F4EFFA"
        case .cream: return "#FCF7EC"
        case .mint: return "#EFF7F2"
        case .mist: return "#EEF3FB"
        case .moon: return "#F6F4EF"
        }
    }

    /// 浅色底（白天的粉 / 肉 / 紫）。这些只适合配浅色外观。
    var isPastel: Bool {
        switch self {
        case .blush, .peach, .lilac, .cream, .mint, .mist, .moon: return true
        default: return false
        }
    }

    /// 页面底色
    var base: Color { Color(hex: hex) }

    /// 深色外观下真正铺的颜色。
    ///
    /// 浅色底（粉 / 肉 / 紫）在深色外观里没法用 —— 白字压浅粉看不到。
    /// 这种情况退回石墨，而不是硬把浅粉铺在深色界面上。
    private var darkBase: Color { isPastel ? AppBackground.graphite.base : base }

    /// 页面底色，按当前外观给最终值。
    func pageColor(for scheme: ColorScheme) -> Color {
        if scheme == .dark { return darkBase }
        if isPastel { return base }
        return Color(uiColor: .systemGroupedBackground)
    }

    /// 纯页面底色（日历网格底部渐隐要用同一个值，否则会露出一条接缝）。
    func plainPageColor(for scheme: ColorScheme) -> Color {
        if scheme == .dark { return darkBase }
        if isPastel { return base }
        return Color(uiColor: .systemBackground)
    }

    /// 页面底图里「内置图案」用的颜色。
    ///
    /// 浅粉底上撒白点等于没撒（白对白看不出），所以浅色底压深一档、深色底提亮一档；
    /// 取的是同一套色相，只是明度差一点，看起来像底色上的纹理而不是脏点。
    func patternTint(for scheme: ColorScheme) -> Color {
        let base = (scheme == .dark && isPastel) ? AppBackground.graphite.hex : hex
        return Color(hex: Self.shift(base, by: scheme == .dark ? 0x40 : -0x30))
    }

    /// 卡片 / 面板这类「浮在页面上的面」用什么颜色。
    ///
    /// 深色外观用抬了一档的主题色；浅色外观用白底；选了浅色底（粉 / 肉 / 紫）时也是白底，
    /// 只是页面底变粉 —— 这样卡片才浮得起来。
    func surface(for scheme: ColorScheme) -> Color {
        if scheme == .dark {
            return isPastel ? AppBackground.graphite.elevated : elevated
        }
        return Color(uiColor: .secondarySystemGroupedBackground)
    }

    /// 标签栏底色：浅色外观下不能继续刷深色板（那会变成一条黑边）。
    func tabBar(for scheme: ColorScheme) -> Color {
        if scheme == .dark { return tabBar }
        if isPastel { return Color(hex: Self.shift(hex, by: -8)) }
        return Color(uiColor: .systemBackground)
    }

    /// 浮在页面上的东西：快捷创建面板、卡片、标签栏
    var elevated: Color { Color(hex: Self.shift(hex, by: 0x0C)) }

    /// 面板里再抬高一层（输入区、工具条胶囊底）
    var elevatedDeep: Color { Color(hex: Self.shift(hex, by: 0x18)) }

    /// 细分割线
    var hairline: Color { Color(hex: Self.shift(hex, by: 0x1A)) }

    /// 标签栏底色（比页面亮一档，和参考图一致）
    var tabBar: Color { Color(hex: Self.shift(hex, by: 0x0E)) }

    static let storageKey = "appBackground"

    static func from(raw: String) -> AppBackground {
        AppBackground(rawValue: raw) ?? .graphite
    }

    /// 真正生效的底色。
    ///
    /// 存储键为空 = 用户没选过，交给外观决定：深色用石墨，浅色用「浅色」那一行的第一个
    /// （樱粉）。以前这里死认石墨，导致系统是浅色模式时设置里显示「石墨」被选中、
    /// 页面却既不是石墨也不是浅色 —— 默认值应该跟着外观走。
    static func resolved(raw: String, scheme: ColorScheme) -> AppBackground {
        if let value = AppBackground(rawValue: raw) { return value }
        return scheme == .dark ? .graphite : .blush
    }

    /// 同理，但外观未知时按系统当前外观算（给 UIColor 这类静态上下文用）。
    static func resolved(raw: String) -> AppBackground {
        let style = UITraitCollection.current.userInterfaceStyle
        return resolved(raw: raw, scheme: style == .light ? .light : .dark)
    }

    /// 设置里存的值。没设置过时返回 nil（= 跟随外观）。
    static var stored: AppBackground? {
        let raw = UserDefaults.standard.string(forKey: storageKey) ?? ""
        return AppBackground(rawValue: raw)
    }

    /// 没设置过时按深色外观算（需要外观的调用方请用 `resolved(raw:scheme:)`）。
    static var current: AppBackground {
        stored ?? .graphite
    }

    /// 把 #RRGGBB 整体提亮 `by`（0...255 的绝对值），分量各自夹到 255。
    private static func shift(_ hex: String, by amount: Int) -> String {
        let sanitized = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var value: UInt64 = 0
        Scanner(string: sanitized).scanHexInt64(&value)
        guard sanitized.count == 6 else { return hex }
        // 夹到 0...255：浅色底要用负偏移压暗一点，不夹的话会算出越界分量。
        let r = min(255, max(0, Int((value >> 16) & 0xFF) + amount))
        let g = min(255, max(0, Int((value >> 8) & 0xFF) + amount))
        let b = min(255, max(0, Int(value & 0xFF) + amount))
        return String(format: "#%02X%02X%02X", r, g, b)
    }
}

// MARK: - 铺底工具

/// 只铺页面底色（自绘页面用：周视图、日历、纪念日）。
///
/// 底色之上还会叠「页面底图」（自定义图片或内置图案），见 `PageBackdropCanvas`。
struct AppBackgroundFill: View {
    @AppStorage(AppBackground.storageKey) private var raw = ""
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        PageBackdropCanvas(background: AppBackground.resolved(raw: raw, scheme: colorScheme))
            .ignoresSafeArea()
    }
}

/// `List` / `Form` 页面：先把系统自带的分组底色去掉，再铺主题色。
private struct AppPageBackgroundModifier: ViewModifier {
    @AppStorage(AppBackground.storageKey) private var raw = ""
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        content
            .scrollContentBackground(.hidden)
            .background {
                PageBackdropCanvas(
                    background: AppBackground.resolved(raw: raw, scheme: colorScheme)
                )
                .ignoresSafeArea()
            }
    }
}

extension View {
    /// 给 `List` / `Form` 页面铺上全局底色。
    func appPageBackground() -> some View {
        modifier(AppPageBackgroundModifier())
    }
}

// MARK: - 设置里的底色选择器

/// 一排色块，点一下立即生效。深色外观下才有效果，所以顺带写清楚。
struct AppBackgroundPicker: View {
    @AppStorage(AppBackground.storageKey) private var raw = ""
    /// 和设置里的「主题」是同一个键：选浅色底时顺手切成浅色外观。
    /// 否则会出现「粉底 + 深色外观」这种白字压在浅粉上的组合。
    @AppStorage("appearance") private var appearance = 0
    @Environment(\.colorScheme) private var colorScheme

    /// 没选过时看成「跟随外观」：深色外观是石墨，浅色外观是樱粉。
    private var selected: AppBackground {
        AppBackground.resolved(raw: raw, scheme: colorScheme)
    }

    private var darkCases: [AppBackground] { AppBackground.allCases.filter { !$0.isPastel } }
    private var lightCases: [AppBackground] { AppBackground.allCases.filter { $0.isPastel } }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            row(title: "深色", items: darkCases)
            row(title: "浅色", items: lightCases)

            Text("当前：\(selected.title)")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
    }

    /// 每行 4 个色块：浅色一共有 7 个，一行排不下会挤成一条细线。
    private func row(title: String, items: [AppBackground]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)

            ForEach(Array(chunks(items).enumerated()), id: \.offset) { _, chunk in
                swatchRow(chunk)
            }
        }
    }

    private func chunks(_ items: [AppBackground]) -> [[AppBackground]] {
        stride(from: 0, to: items.count, by: 4).map {
            Array(items[$0..<min($0 + 4, items.count)])
        }
    }

    private func swatchRow(_ items: [AppBackground]) -> some View {
        HStack(spacing: 12) {
                ForEach(items) { item in
                    Button {
                        withAnimation(.easeOut(duration: 0.2)) {
                            raw = item.rawValue
                            // 浅色底必须配浅色外观；深色底不强改（跟随系统 / 深色都合理）。
                            if item.isPastel { appearance = 1 }
                        }
                    } label: {
                        Circle()
                            .fill(item.base)
                            .frame(width: 34, height: 34)
                            .overlay {
                                Circle()
                                    .strokeBorder(
                                        Color.primary.opacity(selected == item ? 0.9 : 0.22),
                                        lineWidth: selected == item ? 2 : 0.8
                                    )
                            }
                            .overlay {
                                if selected == item {
                                    Image(systemName: "checkmark")
                                        .font(.system(size: 12, weight: .bold))
                                        .foregroundStyle(item.isPastel ? Color.black.opacity(0.65) : .white)
                                }
                            }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(item.title)
                }
                Spacer(minLength: 0)
        }
    }
}
