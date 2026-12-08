import SwiftUI
import UIKit

// MARK: - 页面底图：数据与文件

/// 页面底图的几种「内置图案」。
///
/// 这几个图案是照参考图（E:/桌面/APP/LH 那几张粉彩插画）的感觉做的：
/// 小星星、小雏菊、云朵、圆点 —— 都很淡，只当背景纹理，不抢内容。
/// 用户也可以自己从相册传一张图，图片会缩到 1600px 存到 App 的 Application Support 里。
enum BackdropPreset: String, CaseIterable, Identifiable {
    case none
    case stars
    case daisies
    case clouds
    case dots

    var id: String { rawValue }

    var title: String {
        switch self {
        case .none: return "无"
        case .stars: return "星空"
        case .daisies: return "小雏菊"
        case .clouds: return "云朵"
        case .dots: return "圆点"
        }
    }

    var symbol: String {
        switch self {
        case .none: return "slash"
        case .stars: return "sparkles"
        case .daisies: return "camera.macro"
        case .clouds: return "cloud.fill"
        case .dots: return "circle.grid.3x3.fill"
        }
    }
}

/// 底图来源：不铺 / 相册图片 / 某个内置图案。
enum BackdropKind: String {
    case none
    case photo
}

/// 自定义底图的存储。
///
/// 用单例而不是 EnvironmentObject：铺底这件事发生在 `background {}` 里，
/// 那些视图的层级很深，任何一个层级漏注入环境对象都会直接崩。
final class PageBackdropStore: ObservableObject {
    static let shared = PageBackdropStore()

    static let enabledKey = "pageBackdropEnabled"
    /// 「用图片」还是「不用图片」。图案本身存在 presetKey 里。
    static let photoKey = "pageBackdropUsesPhoto"
    static let presetKey = "pageBackdropPreset"
    /// 底色覆盖浓度：越高文字越清楚、图越淡。
    static let dimKey = "pageBackdropDim"

    /// 相册图片最长边。1600 够铺满任何 iPhone 屏幕，解码内存也只有 10MB 左右。
    private static let maxSide: CGFloat = 1600
    private static let fileName = "page-backdrop.jpg"

    @Published private(set) var image: UIImage?
    private var loading = false

    private init() {
        // 首帧不读盘：读一张 1600px 的 JPEG 要几十毫秒，压在启动的第一帧上就是「打开卡一下」。
        // 需要的时候由界面调 `loadIfNeeded()`，在后台队列解码、主队列赋值。
    }

    /// 按需把磁盘上的底图读进内存（每次启动只读一次）。
    func loadIfNeeded() {
        guard image == nil, !loading else { return }
        let url = Self.fileURL
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        loading = true
        DispatchQueue.global(qos: .userInitiated).async {
            let loaded = UIImage(contentsOfFile: url.path)
            DispatchQueue.main.async {
                self.loading = false
                if self.image == nil { self.image = loaded }
            }
        }
    }

    private static var directory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    }

    private static var fileURL: URL {
        directory.appendingPathComponent(fileName)
    }

    private static func loadFromDisk() -> UIImage? {
        guard let data = try? Data(contentsOf: fileURL) else { return nil }
        return UIImage(data: data)
    }

    /// 存一张新图片：等比缩到最长边 1600，转 JPEG 落盘，再更新内存里的图。
    @discardableResult
    func save(_ data: Data) -> Bool {
        guard let original = UIImage(data: data) else { return false }
        let resized = Self.downscale(original, maxSide: Self.maxSide)
        guard let jpeg = resized.jpegData(compressionQuality: 0.86) else { return false }
        do {
            try FileManager.default.createDirectory(
                at: Self.directory, withIntermediateDirectories: true
            )
            try jpeg.write(to: Self.fileURL, options: .atomic)
        } catch {
            return false
        }
        image = resized
        return true
    }

    func removeImage() {
        try? FileManager.default.removeItem(at: Self.fileURL)
        image = nil
    }

    private static func downscale(_ image: UIImage, maxSide: CGFloat) -> UIImage {
        let size = image.size
        let longest = max(size.width, size.height)
        guard longest > maxSide, longest > 0 else { return image }
        let scale = maxSide / longest
        let target = CGSize(width: size.width * scale, height: size.height * scale)
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: target, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: target))
        }
    }
}

// MARK: - 铺底画布

/// 页面真正的底：底色 + 可选的自定义底图 / 内置图案 + 一层主题色覆盖。
///
/// 覆盖层用的是**页面底色本身**（不是黑），所以浅色主题下是「蒙一层白」、
/// 深色主题下是「蒙一层暗」，两边的文字对比度都保得住。
struct PageBackdropCanvas: View {
    let background: AppBackground
    /// 图案选择器里的小预览：强制画出某个图案，绕过开关和相册图片。
    var presetOverride: BackdropPreset? = nil

    @AppStorage(PageBackdropStore.enabledKey) private var enabled = false
    @AppStorage(PageBackdropStore.photoKey) private var usesPhoto = false
    @AppStorage(PageBackdropStore.presetKey) private var presetRaw = BackdropPreset.none.rawValue
    @AppStorage(PageBackdropStore.dimKey) private var dim = 0.40
    @ObservedObject private var store = PageBackdropStore.shared
    @Environment(\.colorScheme) private var colorScheme

    private var preset: BackdropPreset {
        presetOverride ?? BackdropPreset(rawValue: presetRaw) ?? .none
    }

    private var showsPhoto: Bool {
        presetOverride == nil && enabled && usesPhoto && store.image != nil
    }
    private var showsPattern: Bool {
        guard let presetOverride else { return enabled && !showsPhoto && preset != .none }
        return presetOverride != .none
    }

    var body: some View {
        ZStack {
            background.pageColor(for: colorScheme)

            if showsPhoto, let image = store.image {
                // Color.clear.overlay 让图片不参与尺寸计算，再 clipped 收边，
                // 否则 scaledToFill 的图片会把容器撑大（纪念日封面踩过这个坑）。
                Color.clear
                    .overlay {
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFill()
                    }
                    .clipped()
            } else if showsPattern {
                BackdropPatternView(
                    preset: preset,
                    tint: background.patternTint(for: colorScheme),
                    isDark: colorScheme == .dark
                )
            }

            if showsPhoto || showsPattern {
                background.pageColor(for: colorScheme)
                    .opacity(min(max(dim, 0), 0.85))
            }
        }
        .task { store.loadIfNeeded() }
    }
}

// MARK: - 内置图案

/// 用 Canvas 现画图案，不打包图片资源：屏幕多大都清晰，安装包也不涨。
private struct BackdropPatternView: View {
    let preset: BackdropPreset
    let tint: Color
    let isDark: Bool

    var body: some View {
        Canvas { context, size in
            // 图案尺寸按屏幕短边缩放，换到 iPad 上不会变成一片小碎屑。
            let unit = min(size.width, size.height)
            var rng = SeededRandom(seed: 0x5EED_2026)
            // 深色底上图案一律用白色（提亮的底色本身就是暗的）；
            // 浅色底用「压深一档」的底色，白点压在白底上根本看不见。
            let ink: Color = isDark ? Color.white : tint
            let baseAlpha: Double = isDark ? 1.0 : 0.80

            switch preset {
            case .none:
                break
            case .stars:
                // 一片四角星，外加几颗大一点的亮星。
                // 不放月亮：底色覆盖会把它压成一颗灰球，反而像脏点。
                for _ in 0..<72 {
                    let x = rng.next() * size.width
                    let y = rng.next() * size.height
                    let r = unit * (0.004 + rng.next() * 0.009)
                    let alpha = baseAlpha * Double(0.30 + rng.next() * 0.60)
                    context.fill(Self.starPath(center: CGPoint(x: x, y: y), radius: r),
                                 with: .color(ink.opacity(alpha)))
                }
                for _ in 0..<7 {
                    let x = rng.next() * size.width
                    let y = rng.next() * size.height
                    let r = unit * (0.014 + rng.next() * 0.010)
                    context.fill(Self.starPath(center: CGPoint(x: x, y: y), radius: r),
                                 with: .color(ink.opacity(baseAlpha)))
                }

            case .daisies:
                for _ in 0..<26 {
                    let cx = rng.next() * size.width
                    let cy = rng.next() * size.height
                    let r = unit * (0.014 + rng.next() * 0.014)
                    let rotation = Double(rng.next()) * 2 * Double.pi
                    var petals = Path()
                    for i in 0..<5 {
                        let angle = rotation + Double(i) * 2 * Double.pi / 5
                        let px = cx + CGFloat(cos(angle)) * r * 0.66
                        let py = cy + CGFloat(sin(angle)) * r * 0.66
                        petals.addEllipse(in: CGRect(x: px - r * 0.5, y: py - r * 0.5,
                                                     width: r, height: r))
                    }
                    context.fill(petals, with: .color(ink.opacity(baseAlpha * 0.9)))
                    let core = CGRect(x: cx - r * 0.32, y: cy - r * 0.32,
                                      width: r * 0.64, height: r * 0.64)
                    context.fill(Path(ellipseIn: core),
                                 with: .color(Color(hex: "#F6BE60").opacity(baseAlpha)))
                }

            case .clouds:
                for i in 0..<5 {
                    let w = unit * (0.34 + rng.next() * 0.30)
                    let cx = rng.next() * size.width
                    let cy = size.height * (0.10 + CGFloat(i) * 0.20 + rng.next() * 0.06)
                    var cloud = Path()
                    let puffs: [(CGFloat, CGFloat, CGFloat)] = [
                        (-0.30, 0.10, 0.22), (-0.05, -0.02, 0.30),
                        (0.22, 0.06, 0.24), (0.02, 0.14, 0.22)
                    ]
                    for (ox, oy, rr) in puffs {
                        let r = rr * w
                        let bx = cx + ox * w
                        let by = cy + oy * w
                        cloud.addEllipse(in: CGRect(x: bx - r, y: by - r, width: 2 * r, height: 2 * r))
                    }
                    // 平底：从云肚往下填一条，云脚是齐的（圆角靠上面的圆鼓包盖住）
                    cloud.addRect(CGRect(x: cx - 0.44 * w, y: cy,
                                         width: 0.88 * w, height: 0.22 * w))
                    context.fill(cloud, with: .color(Color.white.opacity(isDark ? 0.13 : 0.80)))
                }

            case .dots:
                let step = unit * 0.13
                var y = step * 0.5
                var row = 0
                while y < size.height {
                    var x = (row % 2 == 0 ? step * 0.5 : step)
                    while x < size.width {
                        let r = unit * 0.012
                        context.fill(
                            Path(ellipseIn: CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r)),
                            with: .color(ink.opacity(baseAlpha * 0.55))
                        )
                        x += step
                    }
                    y += step
                    row += 1
                }
            }
        }
        .allowsHitTesting(false)
    }

    /// 四角星：外尖 / 内凹交替取点。
    private static func starPath(center: CGPoint, radius: CGFloat) -> Path {
        var path = Path()
        let inner = radius * 0.26
        for i in 0..<8 {
            let angle = -Double.pi / 2 + Double(i) * Double.pi / 4
            let r = i % 2 == 0 ? radius : inner
            let point = CGPoint(x: center.x + CGFloat(cos(angle) * r),
                                y: center.y + CGFloat(sin(angle) * r))
            if i == 0 { path.move(to: point) } else { path.addLine(to: point) }
        }
        path.closeSubpath()
        return path
    }
}

/// 固定种子的伪随机：图案每次重绘都一样，不会一进页面就换样子。
private struct SeededRandom {
    private var state: UInt64

    init(seed: UInt64) { state = seed == 0 ? 0x9E3779B97F4A7C15 : seed }

    mutating func next() -> CGFloat {
        state ^= state << 13
        state ^= state >> 7
        state ^= state << 17
        return CGFloat(state % 100_000) / 100_000
    }
}
