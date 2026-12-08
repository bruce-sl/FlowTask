import SwiftUI
import UIKit

// MARK: - 纪念日 / 倒计时的配色

/// 一套「浅色底」的卡片配色。
///
/// 都往低饱和的暖色走：肉色、樱粉、藕荷、奶油…… 白天看着不刺眼，夜里也不发光。
/// 每个主题给三样东西：渐变起止色（卡片底）+ 一个稍深的强调色（小字、胶囊、数字）。
/// 文字统一用暖调深色，不用纯黑 —— 纯黑压在浅粉上会显得脏。
struct AnniversaryTheme: Identifiable, Hashable {
    let id: Int
    let name: String
    let topHex: String
    let bottomHex: String
    let accentHex: String

    var top: Color { Color(hex: topHex) }
    var bottom: Color { Color(hex: bottomHex) }
    var accent: Color { Color(hex: accentHex) }

    var gradient: LinearGradient {
        LinearGradient(colors: [top, bottom], startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    /// 卡片最多 8 个主题，一屏能选完，不搞分页。
    static let all: [AnniversaryTheme] = [
        AnniversaryTheme(id: 1, name: "蜜桃", topHex: "#FCE8DC", bottomHex: "#F6D2BF", accentHex: "#C9815F"),
        AnniversaryTheme(id: 2, name: "樱粉", topHex: "#FDE7EF", bottomHex: "#F6CEDD", accentHex: "#C96F93"),
        AnniversaryTheme(id: 3, name: "藕荷", topHex: "#F2E9F8", bottomHex: "#E2D2F0", accentHex: "#8F6DAE"),
        AnniversaryTheme(id: 4, name: "玫瑰灰", topHex: "#F4E8E9", bottomHex: "#E6D1D5", accentHex: "#A8767F"),
        AnniversaryTheme(id: 5, name: "奶油", topHex: "#FBF3E2", bottomHex: "#F2E2C7", accentHex: "#AD8B55"),
        AnniversaryTheme(id: 6, name: "薄荷", topHex: "#E7F3ED", bottomHex: "#D1E7DC", accentHex: "#5F9179"),
        AnniversaryTheme(id: 7, name: "雾蓝", topHex: "#E8EFF9", bottomHex: "#D4E0F1", accentHex: "#6C86AC"),
        AnniversaryTheme(id: 8, name: "月白", topHex: "#F5F2EC", bottomHex: "#E7E0D6", accentHex: "#8A8374")
    ]

    static func from(raw: Int?) -> AnniversaryTheme? {
        guard let raw else { return nil }
        return all.first { $0.id == raw }
    }
}

/// 浅色底上的文字色：暖调深灰，比纯黑柔和。
enum AnniversaryInk {
    static let primary = Color(hex: "#3B3436")
    static let secondary = Color(hex: "#6E6467")
}

extension Anniversary {
    var theme: AnniversaryTheme? { AnniversaryTheme.from(raw: themeRaw) }

    var isPinned: Bool { pinnedAt != nil }

    var coverImage: UIImage? {
        guard let coverImageData, !coverImageData.isEmpty else { return nil }
        return UIImage(data: coverImageData)
    }

    var hasCover: Bool { coverImage != nil }

    /// 小字 / 胶囊 / 图标的颜色：有主题用主题强调色，否则用用户挑的颜色。
    var accentColor: Color { theme?.accent ?? Color(hex: colorHex) }

    /// 卡片上的主文字色。
    ///
    /// 三种底要分开对待：
    /// - 压了自定义图片：一律白字（图片深浅不可控，底下还有一层暗罩兜底）；
    /// - 选了浅色主题：用暖调墨色，纯黑压在浅粉上会显脏；
    /// - 没选主题：卡片底是「页面卡片色 + 一点用户色的薄层」，深浅跟着外观走，
    ///   所以文字必须用能自适应的 `.primary` / `.secondary`。
    ///   以前这里一律用固定深墨色，深色界面上就是「深灰字压深灰底」，
    ///   首页那张大卡片几乎读不出字来。
    var cardTextColor: Color {
        if hasCover { return .white }
        return theme != nil ? AnniversaryInk.primary : Color.primary
    }

    var cardSubTextColor: Color {
        if hasCover { return Color.white.opacity(0.86) }
        return theme != nil ? AnniversaryInk.secondary : Color.secondary
    }
}

// MARK: - 卡片底

/// 纪念日卡片的底：自定义图片 > 浅色主题 > 用户选的颜色。
///
/// 抽成一个视图是为了让首页大卡、详情页 hero、管理页缩略图长得完全一致 ——
/// 三处各写一遍，早晚会有一处漏改。
struct AnniversaryCardSurface: View {
    let item: Anniversary
    var cornerRadius: CGFloat = 20

    @Environment(\.colorScheme) private var colorScheme

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
    }

    var body: some View {
        shape
            .fill(fillStyle)
            .overlay { tintLayer }
            .overlay { coverLayer }
            .overlay {
                shape.strokeBorder(borderColor, lineWidth: 0.8)
            }
            .clipShape(shape)
    }

    /// 有主题就铺主题渐变；没有主题也必须铺一块**不透明**的卡片底。
    ///
    /// 以前没有主题时铺的是「用户色的 0.2 → 0.05」透明渐变，等于什么都没铺：
    /// 深色页面上卡片底就是页面底，正文压上去完全看不见（首页那张大卡的标题发黑）。
    private var fillStyle: AnyShapeStyle {
        if let theme = item.theme {
            return AnyShapeStyle(theme.gradient)
        }
        let base: Color = colorScheme == .dark
            ? AppBackground.current.elevated
            : Color(uiColor: .secondarySystemGroupedBackground)
        return AnyShapeStyle(base)
    }

    /// 没主题时给卡片底染一层用户选的颜色，保留「每个日子有自己的颜色」这件事，
    /// 但浓度低到不影响文字识别。
    @ViewBuilder
    private var tintLayer: some View {
        if item.theme == nil, !item.hasCover {
            let tint = Color(hex: item.colorHex)
            LinearGradient(
                colors: [
                    tint.opacity(colorScheme == .dark ? 0.30 : 0.16),
                    tint.opacity(colorScheme == .dark ? 0.10 : 0.04)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        }
    }

    private var borderColor: Color {
        item.hasCover ? Color.white.opacity(0.18) : item.accentColor.opacity(0.22)
    }

    @ViewBuilder
    private var coverLayer: some View {
        if let cover = item.coverImage {
            Image(uiImage: cover)
                .resizable()
                .scaledToFill()
                .overlay {
                    // 下半部分压暗，白字压在任何一张照片上都还能看清。
                    LinearGradient(
                        colors: [Color.black.opacity(0.10), Color.black.opacity(0.46)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                }
        }
    }
}

/// 列表里的小方块：有图用图，有主题用主题渐变，都没有就用用户选的颜色。
struct AnniversaryThumbnail: View {
    let item: Anniversary
    var size: CGFloat = 38

    private var icon: String { item.isCountdown ? "hourglass" : "calendar" }

    var body: some View {
        ZStack {
            if let cover = item.coverImage {
                Image(uiImage: cover)
                    .resizable()
                    .scaledToFill()
            } else if let theme = item.theme {
                theme.gradient
                Image(systemName: icon)
                    .font(.system(size: size * 0.36, weight: .semibold))
                    .foregroundStyle(theme.accent)
            } else {
                Color(hex: item.colorHex).opacity(0.15)
                Image(systemName: icon)
                    .font(.system(size: size * 0.36, weight: .semibold))
                    .foregroundStyle(Color(hex: item.colorHex))
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.32, style: .continuous))
    }
}
