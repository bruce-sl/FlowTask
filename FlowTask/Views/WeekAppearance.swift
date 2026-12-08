import SwiftUI
import SwiftData

// MARK: - 马卡龙配色

/// 周视图任务卡配色方案。classic 沿用系统提醒事项清单色，
/// 其余为马卡龙色系：低饱和、高明度的柔和糖果色。
enum WeekPalette: String, CaseIterable, Identifiable {
    case classic
    case macaron
    case sakura
    case mint
    case ocean
    case lavender

    var id: String { rawValue }

    var title: String {
        switch self {
        case .classic: return "清单原色"
        case .macaron: return "缤纷马卡龙"
        case .sakura: return "樱花草莓"
        case .mint: return "抹茶薄荷"
        case .ocean: return "海盐苏打"
        case .lavender: return "薰衣草奶盖"
        }
    }

    /// 预览与任务卡取色用的色板
    var swatches: [Color] {
        switch self {
        case .classic:
            return [Color(hex: "#4F8DF7"), Color(hex: "#FF9F0A"),
                    Color(hex: "#30D158"), Color(hex: "#BF5AF2")]
        case .macaron:
            return ["#FFB3BA", "#BAFFC9", "#BAE1FF", "#FFFFBA", "#E6B3FF", "#FFDFBA"]
                .map { Color(hex: $0) }
        case .sakura:
            return ["#FFD1DC", "#FFB7C5", "#F8A5B8", "#F4C2C2", "#FFC8DD", "#F7A8B8"]
                .map { Color(hex: $0) }
        case .mint:
            return ["#B5EAD7", "#C7F0DB", "#A8E6CF", "#D4F5E4", "#9DE0C8", "#CFF3E2"]
                .map { Color(hex: $0) }
        case .ocean:
            return ["#A2D2FF", "#BDE0FE", "#9BB8F0", "#C5E4FF", "#8EC5FF", "#D3E9FF"]
                .map { Color(hex: $0) }
        case .lavender:
            return ["#CDB4DB", "#E2C2F0", "#D8B4E2", "#EADCF8", "#BFA2DB", "#F0D9FF"]
                .map { Color(hex: $0) }
        }
    }

    /// 今日高亮 / 「+」按钮 / 主题强调色（比色板略深一点，保证文字可读）
    var accent: Color {
        switch self {
        case .classic: return .accentColor
        case .macaron: return Color(hex: "#F49AA9")
        case .sakura: return Color(hex: "#E58FA3")
        case .mint: return Color(hex: "#5FBF9C")
        case .ocean: return Color(hex: "#5B9BE0")
        case .lavender: return Color(hex: "#A981CF")
        }
    }

    /// 同一清单 / 同一任务稳定映射到同一颜色，避免每次渲染跳色。
    func color(for task: TaskItem) -> Color? {
        guard self != .classic else { return nil }
        let seed = task.sourceListName ?? task.uuid.uuidString
        var hash: UInt64 = 0
        for scalar in seed.unicodeScalars { hash = hash &* 31 &+ UInt64(scalar.value) }
        return swatches[Int(hash % UInt64(swatches.count))]
    }

    static func from(raw: String) -> WeekPalette {
        WeekPalette(rawValue: raw) ?? .classic
    }
}

// MARK: - 设置面板（只在周视图工具栏的 Aa 里）

struct WeekAppearanceControls: View {
    @AppStorage("weekFontSize") private var fontSize = 14.0
    @AppStorage("weekShowTime") private var showTime = true
    @AppStorage("weekShowShadow") private var showShadow = false
    /// 任务标题显示行数：1 = 单行省略，2 = 最多两行。默认两行（和以前一致）。
    @AppStorage("weekTitleLines") private var titleLines = 2
    @AppStorage("weekPalette") private var paletteRaw = WeekPalette.classic.rawValue

    private var palette: WeekPalette { WeekPalette.from(raw: paletteRaw) }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            // 字号：标题与数值同一行，滑块紧跟，示例卡作为即时预览。
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("任务字体大小")
                    Spacer()
                    Text(String(format: "%.1f pt", fontSize))
                        .font(.footnote.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                // 无级调节：不设 step，拖动连续变化。
                Slider(value: $fontSize, in: 11...22)

                HStack(spacing: 8) {
                    Text("示例任务 · 明天 09:00")
                        .font(.system(size: fontSize, weight: .medium))
                        .lineLimit(max(1, min(2, titleLines)))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(
                            palette.swatches.first?.opacity(0.28) ?? Color.accentColor.opacity(0.18),
                            in: RoundedRectangle(cornerRadius: 7)
                        )
                    Spacer(minLength: 0)
                }

                Text("仅作用于周视图的任务标题，日期标题不跟着变。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("任务标题行数")
                    Spacer()
                    Text(titleLines == 1 ? "一行" : "两行")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Picker("任务标题行数", selection: $titleLines) {
                    Text("一行").tag(1)
                    Text("两行").tag(2)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }

            VStack(alignment: .leading, spacing: 12) {
                Toggle("显示任务时间", isOn: $showTime)
                Toggle("显示任务阴影", isOn: $showShadow)
            }

            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("配色方案")
                    Spacer()
                    Picker("配色", selection: $paletteRaw) {
                        ForEach(WeekPalette.allCases) { item in
                            Text(item.title).tag(item.rawValue)
                        }
                    }
                    .pickerStyle(.menu)
                    .labelsHidden()
                }

                HStack(spacing: 7) {
                    let colors = palette.swatches
                    ForEach(0..<min(6, colors.count), id: \.self) { index in
                        Circle()
                            .fill(colors[index])
                            .frame(width: 22, height: 22)
                            .overlay {
                                Circle().stroke(Color.primary.opacity(0.10), lineWidth: 0.5)
                            }
                    }
                    Spacer()
                }
            }
            .animation(.easeOut(duration: 0.2), value: paletteRaw)
        }
    }
}

/// 周视图工具栏里的快捷外观面板（外观设置只在这里，设置页不再重复）
struct WeekAppearanceSheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    WeekAppearanceControls()
                } footer: {
                    Text("这些设置只作用于周视图，不影响任务页与日历。")
                }
            }
            .appPageBackground()
            .navigationTitle("周视图外观")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}
