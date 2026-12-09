import SwiftUI

/// 经期日正好是「今天」时，那个空心环用什么颜色。
///
/// 1.80 之前固定白色：黑环压在实心玫红盘上很脏，白色至少干净。
/// 但粉盘本身很浅，白环贴在外沿只剩一条很淡的边，「今天」和「经期」两个信息糊在一起，
/// 浅色外观下几乎看不出区别（1.81 反馈）。
///
/// 现在默认换成**深粉**：和经期粉同一个色系、但明显更深一档，
/// 一眼能分开「粉盘 = 经期、深粉环 = 今天」。
/// 也有人更喜欢白色或浅灰，所以在「日历设置 → 经期日遇上今天」里给了开关：
/// 关掉就跟随「今日环配色」那六套，打开就用下面这三种单独的颜色。
enum CycleTodayRingStyle: String, CaseIterable, Identifiable {
    case white
    case deepPink
    case lightGray

    /// 是否启用单独颜色（关掉 = 跟随「今日环配色」）。
    static let enabledKey = "cycleTodayRingSeparate"
    /// 选中的单独颜色。
    static let styleKey = "cycleTodayRingStyle"

    static let fallback: CycleTodayRingStyle = .deepPink

    var id: String { rawValue }

    var title: String {
        switch self {
        case .white: return "白色"
        case .deepPink: return "深粉色"
        case .lightGray: return "浅灰色"
        }
    }

    /// 环的颜色。
    ///
    /// 环只有 1.6pt，且压在玫红盘的外沿上：浅色那一档若和 `CyclePalette.rose`（#F26D96）
    /// 太接近，就分不出「环」和「盘」。深粉取 #C2185B（浅色，白底对比度 6.0）/
    /// #F0357C（深色，在 #191919 上对比度 4.7 才看得见）；
    /// 浅灰取系统灰的深/浅两档，白底与深底上都够清楚。
    func color(for scheme: ColorScheme) -> Color {
        switch self {
        case .white:
            return Color.white.opacity(0.95)
        case .deepPink:
            return Color(hex: scheme == .dark ? "#F0357C" : "#C2185B")
        case .lightGray:
            return Color(hex: scheme == .dark ? "#C7C7CC" : "#8E8E93")
        }
    }
}
