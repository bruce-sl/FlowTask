import SwiftUI
import SwiftData
import UIKit

// MARK: - 配色

enum CyclePalette {
    /// 经期主色（玫红）。深色底上够亮，又不会像大红那样刺眼。
    static let rose = Color(hex: "#F26D96")
    static let roseDeep = Color(hex: "#B23A63")
    static let gradientTop = Color(hex: "#8E2B51")
    static let gradientBottom = Color(hex: "#3A2030")
}

// MARK: - 日期圆圈

/// 月历里每天的圆圈：**日期数字画在圈里**。
///
/// 实心玫红 + 白字 = 记为经期；虚线玫红圈 = 按平均周期预测的经期；
/// 细圈 = 普通日期。「今天」在圈外再套一圈空心框，颜色**和日历页那个今日环完全同一套**
/// （见 `CalendarTodayPalette`）：换配色两边一起换，不会出现「日历是紫、经期页是粉」。
/// 和「这天是不是经期」也分得开：取消掉的日子照样有今天那一圈。
/// 经期页和「记录月经」面板共用，两边样式完全一致。
struct CycleDayCircle: View {
    enum Style {
        case logged
        case predicted
        case normal
    }

    let style: Style
    var size: CGFloat = 34
    /// 圈里的日期数字；图例那种纯样式预览传 nil。
    var number: Int?
    /// 今天：圈外加一圈空心框。
    var isToday: Bool = false

    @Environment(\.colorScheme) private var colorScheme
    /// 今日环配色：和日历页共用同一份设置，改完这边立刻跟着变。
    @AppStorage(CalendarTodayPalette.storageKey) private var todayPaletteRaw = CalendarTodayPalette.lilac.rawValue
    /// 经期日遇上今天时的单独环色（日历里「今天」那个环也用它，两边完全一致）。
    @AppStorage(CycleTodayRingStyle.enabledKey) private var separateCycleRing = true
    @AppStorage(CycleTodayRingStyle.styleKey) private var cycleRingStyleRaw = CycleTodayRingStyle.fallback.rawValue

    /// 给「今天」的外圈留的余量。
    static let todayInset: CGFloat = 8

    var body: some View {
        ZStack {
            if isToday {
                // 「今天」的外圈现在**和日历页同一个颜色**：跟随「日历设置 → 今日环配色」，
                // 用户换一套配色，这一页跟着换（1.81 前的行为是固定粉色 / 白色，两边各调一套）。
                // 今天正好是经期日时，按设置换成深粉（默认）—— 粉盘上再压一个浅粉环，
                // 两个月度标记会糊成一个，深一档才分得开。
                Circle()
                    .strokeBorder(todayRingColor, lineWidth: 1.6)
                    .frame(width: size + 6, height: size + 6)
            }

            switch style {
            case .logged:
                Circle().fill(CyclePalette.rose)
            case .predicted:
                Circle()
                    .strokeBorder(
                        CyclePalette.rose.opacity(0.75),
                        style: StrokeStyle(lineWidth: 1.3, dash: [3.2, 2.6])
                    )
            case .normal:
                Circle()
                    .strokeBorder(Color.primary.opacity(0.18), lineWidth: 1.1)
            }

            if let number {
                Text("\(number)")
                    .font(.system(
                        size: size * 0.42,
                        weight: style == .logged || isToday ? .semibold : .regular,
                        design: .rounded
                    ))
                    .monospacedDigit()
                    .foregroundStyle(numberColor)
            }
        }
        .frame(width: size + Self.todayInset, height: size + Self.todayInset)
    }

    private var numberColor: Color {
        switch style {
        case .logged: return .white
        // 今天不再固定用经期粉：环已经跟着今日环配色走了，数字再用粉就又是「两个色系」。
        // 预测 / 普通日的今天统一用今日数字色，和日历里今天那个数字一模一样。
        case .predicted: return isToday ? todayTextColor : Color.primary
        case .normal: return isToday ? todayTextColor : Color.primary
        }
    }

    private var todayPalette: CalendarTodayPalette {
        CalendarTodayPalette(rawValue: todayPaletteRaw) ?? .lilac
    }

    /// 今日数字色：比环深一档，和日历页同一个取值。
    private var todayTextColor: Color {
        todayPalette.text(for: colorScheme)
    }

    /// 「今天」外圈的颜色。
    ///
    /// 普通日子 / 非经期：跟随「日历设置 → 今日环配色」。
    /// 经期日又正好是今天：开了单独颜色就用深粉（默认）/ 白 / 浅灰，
    /// 关掉就还是跟随今日环配色 —— 和日历月历格、吸顶周条同一套判断。
    private var todayRingColor: Color {
        guard style == .logged, separateCycleRing else {
            return todayPalette.ring(for: colorScheme)
        }
        return (CycleTodayRingStyle(rawValue: cycleRingStyleRaw) ?? .fallback).color(for: colorScheme)
    }
}

// MARK: - 月历网格

enum CycleMonthGrid {
    static func monthStart(for date: Date, calendar: Calendar = .current) -> Date {
        calendar.date(from: calendar.dateComponents([.year, .month], from: date)) ?? date
    }

    /// 这个月要画的格子（补齐前后空位到整周）。
    static func dates(for month: Date, calendar: Calendar = .current) -> [Date] {
        let first = monthStart(for: month, calendar: calendar)
        guard let range = calendar.range(of: .day, in: .month, for: first) else { return [] }

        var cells: [Date] = []
        let leading = CalendarWeekStart.leadingCount(firstOfMonth: first, calendar: calendar)
        if leading > 0 {
            for offset in stride(from: leading, to: 0, by: -1) {
                if let day = calendar.date(byAdding: .day, value: -offset, to: first) {
                    cells.append(day)
                }
            }
        }
        for day in range {
            if let date = calendar.date(byAdding: .day, value: day - 1, to: first) {
                cells.append(date)
            }
        }
        while cells.count % 7 != 0,
              let last = cells.last,
              let next = calendar.date(byAdding: .day, value: 1, to: last) {
            cells.append(next)
        }
        return cells
    }
}

// MARK: - 一整月的格子（经期页 + 记录面板共用）

/// 一个月的日期网格：日期数字画在圈里，点哪天由调用方决定。
///
/// 抽出来共用是因为「经期页点一下就能记」和「记录面板点一天记一天」
/// 必须是同一套判断（经期 / 预测 / 取消 / 今天），否则两边颜色会不一致。
struct CycleMonthBoard: View {
    let month: Date
    /// 已记录的日子：`CycleMath.dayKey` → 那天的经量。
    let selected: [Int: CycleFlowLevel]
    /// 按平均周期预测的日子。
    let predicted: Set<Int>
    var cellSize: CGFloat = 36
    var rowSpacing: CGFloat = 8
    var columnSpacing: CGFloat = 2
    let onTap: (Date) -> Void

    private var calendar: Calendar { CalendarWeekStart.adjusted() }

    private var columns: [GridItem] {
        Array(repeating: GridItem(.flexible(), spacing: columnSpacing), count: 7)
    }

    var body: some View {
        LazyVGrid(columns: columns, spacing: rowSpacing) {
            ForEach(CycleMonthGrid.dates(for: month, calendar: calendar), id: \.self) { date in
                cell(date)
            }
        }
    }

    private func cell(_ date: Date) -> some View {
        let components = calendar.dateComponents([.year, .month], from: date)
        let monthComponents = calendar.dateComponents([.year, .month], from: month)
        let inMonth = components.year == monthComponents.year && components.month == monthComponents.month

        let key = CycleMath.dayKey(date)
        let logged = selected[key] != nil
        // 取消掉的日子按普通日期画：不填色、不画预测虚线圈。
        let canceled = !logged && CycleCancelMarks.isMarked(date)
        let isPredicted = !logged && !canceled && predicted.contains(key)
        // 「今天」和经期状态无关：取消过的今天照样有粉色空心外框。
        let isToday = calendar.isDateInToday(date)
        let style: CycleDayCircle.Style = logged ? .logged : (isPredicted ? .predicted : .normal)
        let isFuture = calendar.startOfDay(for: date) > calendar.startOfDay(for: Date())

        return Button {
            onTap(date)
        } label: {
            CycleDayCircle(
                style: style,
                size: cellSize,
                number: calendar.component(.day, from: date),
                isToday: isToday
            )
            .frame(maxWidth: .infinity)
            .frame(height: cellSize + CycleDayCircle.todayInset + 6)
            .contentShape(Rectangle())
            .opacity(inMonth ? 1 : 0.3)
        }
        .buttonStyle(.plain)
        .disabled(isFuture)
    }
}

// MARK: - 经期页面

/// 经期跟踪页。
///
/// 记录方式跟「记录月经」面板走：打开一整屏可滚动的月历，点哪天就是哪天，
/// 连续勾选的日子落成一次经期。页面本身只负责概览、当月速览、健康连接和历史。
struct CycleView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.colorScheme) private var colorScheme
    @EnvironmentObject private var health: CycleHealthService
    @Query(sort: \CycleRecord.startDate, order: .reverse) private var records: [CycleRecord]

    @AppStorage(AppBackground.storageKey) private var backgroundRaw = ""
    /// 经期记录总开关：关掉后这一页只剩「已关闭」说明，不再读写「健康」。
    @AppStorage(CycleSettings.enabledKey) private var trackingEnabled = true

    @State private var displayedMonth = Date()
    @State private var showingLog = false
    @State private var logMonth = Date()
    @State private var pendingDelete: CycleRecord?
    @State private var isRequestingHealth = false
    @State private var showingStaleCleanup = false
    /// 刚点完那一天时的「整份日历快照」。
    ///
    /// 录屏里点一下日期，顶部卡片当场就变了，可日历上那天的粉圈要 1.2~1.4 秒后才出现 ——
    /// 因为卡片读的是同一份 `@Query`，网格却要靠 SwiftData 回灌之后才重算，
    /// 中间那段空白就是用户说的「卡顿」。这里点完立刻把目标状态按住，
    /// 网格先照着画，等 `@Query` 追上（`records` 变化）再把控制权交回去。
    @State private var flashFlows: [Int: CycleFlowLevel]?
    /// 每次点击换一个令牌：迟到的清空任务不许把后一次点击的快照抹掉。
    @State private var flashToken = UUID()

    @AppStorage(CalendarWeekStart.storageKey) private var mondayFirst = false
    private var calendar: Calendar {
        var value = Calendar.current
        value.firstWeekday = mondayFirst ? 2 : 1
        return value
    }
    private var weekdaySymbols: [String] {
        mondayFirst ? ["一", "二", "三", "四", "五", "六", "日"]
                    : ["日", "一", "二", "三", "四", "五", "六"]
    }

    /// 「预测口径」改了之后这一页要立刻重算：读一下这个 @AppStorage 就够了
    /// （真正的取值由 `CycleMath.stats` 读同一个键）。
    @AppStorage(CycleSettings.manualCycleLengthKey) private var manualCycleLength = 0
    private var stats: CycleStats {
        let _ = manualCycleLength
        return CycleMath.stats(records: liveRecords)
    }
    private var predictedKeys: Set<Int> { CycleMath.predictedDayKeys(stats: stats) }
    private var activeRecordCount: Int { liveRecords.filter { $0.activeDayCount > 0 }.count }

    /// 记录集合的指纹：条数 + 各条的天数 + 取消标记数。
    ///
    /// 记一天、取消一天、健康回灌一版，都会让它变。只用来判断「@Query 是否追上了」，
    /// 所以刻意只读已存字段，不碰 `dayRange` 那类要现算日期的派生属性 ——
    /// 这个方法每次重绘都会被调一次，不能有开销。
    private var recordSignature: Int {
        let live = liveRecords
        return live.reduce(live.count) {
            $0 &+ $1.dayCount &+ $1.canceledDayKeys.count
        }
    }

    /// 只留还在库里的记录。
    ///
    /// `@Query` 的数组在「刚删完记录」的那一帧可能还压着失效对象，
    /// 读它的任何属性都可能让 App 直接退出，所以遍历前统一过一道。
    private var liveRecords: [CycleRecord] { records.filter { $0.isAlive } }
    private var background: AppBackground { AppBackground.resolved(raw: backgroundRaw, scheme: colorScheme) }
    private var cardColor: Color {
        colorScheme == .dark ? background.elevated : Color(uiColor: .secondarySystemGroupedBackground)
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                if trackingEnabled {
                    summaryCard
                    recordButton
                    monthCard
                    healthCard
                    historyCard
                } else {
                    disabledCard
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 10)
            .padding(.bottom, 32)
        }
        .background { AppBackgroundFill() }
        .navigationTitle("经期跟踪")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: recordSignature) { _ in
            // 库追上来了才交还控制权：只有「库里画出来和快照完全一致」才撤掉快照，
            // 否则连点两天时会闪一下（第二次点击的快照刚盖上，第一次的查询结果才回来）。
            guard let flash = flashFlows else { return }
            if CycleLogCommit.flowMap(from: liveRecords) == flash { flashFlows = nil }
        }
        .refreshable {
            guard trackingEnabled else { return }
            await health.sync(context: context, requestIfNeeded: true, manual: true)
        }
        .task {
            guard trackingEnabled else {
                health.trackingDidDisable()
                return
            }
            // 用户可能刚在系统设置 / 健康 App 里改过权限，进来先刷新一次状态，
            // 否则「只读」会被当成「没授权」直接跳过读取。
            health.refreshAuthorizationStatus()
            // 等推入转场动画跑完再同步。
            //
            // 同步要读一整段 HealthKit、逐段比对、写库，还会触发整页重算。
            // 以前它紧跟着 viewDidAppear 起跑，正好压在 push 动画上 ——
            // 从日历点「经期跟踪」时那种「点了没反应、过半秒才滑进来」就是这么来的。
            try? await Task.sleep(nanoseconds: 450_000_000)
            guard !Task.isCancelled else { return }
            await health.sync(context: context)
        }
        .onChange(of: trackingEnabled) { enabled in
            if enabled {
                Task { await health.trackingDidEnable(context: context) }
            } else {
                health.trackingDidDisable()
            }
        }
        .fullScreenCover(isPresented: $showingLog) {
            CycleLogSheet(initialMonth: logMonth)
        }
        .alert("取消这次经期记录？", isPresented: Binding(
            get: { pendingDelete != nil },
            set: { if !$0 { pendingDelete = nil } }
        )) {
            Button("保留", role: .cancel) { pendingDelete = nil }
            Button("取消记录", role: .destructive) {
                guard let record = pendingDelete else { return }
                pendingDelete = nil
                Task { await health.delete(record, context: context) }
            }
        } message: {
            Text("整次记录会从 App 里删掉，并撤回 FlowTask 写进「健康」的那几天；如果你是在健康 App 里亲手记的，健康里的数据不会被动。只记错了某一天的话，直接在月历上把那一天再点一下就能取消。")
        }
    }

    // MARK: - 关闭状态

    /// 记录开关关着时的页面：只说明现状、给一个重新打开的入口。
    private var disabledCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Image(systemName: "heart.slash.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(CyclePalette.rose)
                Text("经期记录已关闭")
                    .font(.subheadline.weight(.semibold))
                Spacer(minLength: 0)
            }

            Text("关闭期间不会读取、也不会写入「健康」，日历上不再标记经期，这一页也不能记新的。本机已有的 \(liveRecords.count) 条记录都保留着，重新打开就回来。")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Toggle(isOn: $trackingEnabled) {
                Text("记录经期")
                    .font(.subheadline.weight(.medium))
            }
            .tint(CyclePalette.rose)

            Text("想验证任务功能、或不想让经期出现在日历上时关掉即可；「健康」里的原始数据不会被改动。")
                .font(.caption2)
                .foregroundStyle(.tertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .background(cardColor, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    // MARK: - 概览

    private var summaryCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 7) {
                Image(systemName: "heart.text.square.fill")
                    .font(.system(size: 13, weight: .semibold))
                Text("经期跟踪")
                    .font(.system(size: 13, weight: .semibold))
                Spacer(minLength: 0)
                if health.lastSyncDate != nil {
                    Label("已连接健康", systemImage: "checkmark.seal.fill")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.75))
                        .labelStyle(.titleAndIcon)
                }
            }
            .foregroundStyle(.white.opacity(0.85))

            VStack(alignment: .leading, spacing: 5) {
                Text(headlineText)
                    .font(.system(size: 27, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                    .contentTransition(.numericText())
                Text(subtitleText)
                    .font(.footnote)
                    .foregroundStyle(.white.opacity(0.72))
                    .fixedSize(horizontal: false, vertical: true)
            }

            Divider().overlay(Color.white.opacity(0.16))

            HStack(spacing: 0) {
                statItem(title: "平均周期", value: "\(stats.averageCycleLength)", unit: "天")
                statDivider
                statItem(title: "平均经期", value: "\(stats.averagePeriodLength)", unit: "天")
                statDivider
                statItem(title: "已记录", value: "\(activeRecordCount)", unit: "次")
            }
        }
        .padding(18)
        .background {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [CyclePalette.gradientTop, CyclePalette.gradientBottom],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
                .overlay {
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.10), lineWidth: 0.8)
                }
        }
    }

    private var headlineText: String {
        if let index = stats.currentDayIndex {
            return "经期第 \(index) 天"
        }
        if let days = stats.daysUntilNext {
            if days > 0 { return "距下次经期 \(days) 天" }
            if days == 0 { return "预计今天开始" }
            return "预计已推迟 \(-days) 天"
        }
        return "还没有经期记录"
    }

    private var subtitleText: String {
        guard stats.recordedCount > 0 else {
            return "在下面的月历上点日期就能记：点一下记为经期，再点一下取消；连上「健康」后历史记录会自动同步过来。"
        }
        // 把「凭什么算出这天」一并写出来：苹果健康不开放它的预测，两边口径不同时
        // 差个一两天是正常的，用户看到依据才知道要不要去「预测口径」里钉死周期长度。
        let basis: String
        if stats.isLengthManual {
            basis = "按你固定的 \(stats.averageCycleLength) 天"
        } else if stats.cycleSampleCount >= 2, let last = stats.lastStart {
            basis = "上次 \(CycleFormat.monthDay(last)) · 最近 \(stats.cycleSampleCount) 个周期加权平均 \(stats.averageCycleLength) 天"
        } else if stats.cycleSampleCount == 1 {
            basis = "只有 1 个周期间隔，先按 \(stats.averageCycleLength) 天"
        } else {
            basis = "记录还不够，先按默认 \(stats.averageCycleLength) 天"
        }
        if let next = stats.nextStart {
            return "预计 \(CycleFormat.monthDay(next)) 开始（\(basis)），持续约 \(stats.averagePeriodLength) 天。"
        }
        return ""
    }

    private func statItem(title: String, value: String, unit: String) -> some View {
        VStack(spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(value)
                    .font(.system(size: 20, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white)
                Text(unit)
                    .font(.system(size: 10))
                    .foregroundStyle(.white.opacity(0.6))
            }
            Text(title)
                .font(.system(size: 10))
                .foregroundStyle(.white.opacity(0.62))
        }
        .frame(maxWidth: .infinity)
    }

    private var statDivider: some View {
        Rectangle()
            .fill(Color.white.opacity(0.14))
            .frame(width: 0.8, height: 26)
    }

    // MARK: - 记录入口

    private var recordButton: some View {
        Button {
            openLog(at: displayedMonth)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "drop.fill")
                    .font(.system(size: 14, weight: .semibold))
                Text("多选记录")
                    .font(.subheadline.weight(.semibold))
                Spacer(minLength: 0)
                Text("整屏月历，补记更早的月份")
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.72))
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.72))
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
            .background {
                LinearGradient(
                    colors: [CyclePalette.rose, CyclePalette.roseDeep],
                    startPoint: .leading,
                    endPoint: .trailing
                )
            }
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private func openLog(at date: Date) {
        logMonth = CycleMonthGrid.monthStart(for: date, calendar: calendar)
        showingLog = true
    }

    // MARK: - 当月速览

    private var monthCard: some View {
        VStack(spacing: 10) {
            HStack {
                Button { shiftMonth(-1) } label: {
                    Image(systemName: "chevron.left")
                        .font(.footnote.weight(.semibold))
                        .frame(width: 30, height: 26)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)

                Spacer()
                Text(CycleFormat.yearMonth(displayedMonth))
                    .font(.subheadline.weight(.semibold))
                    .contentTransition(.numericText())
                Spacer()

                Button { shiftMonth(1) } label: {
                    Image(systemName: "chevron.right")
                        .font(.footnote.weight(.semibold))
                        .frame(width: 30, height: 26)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
            }

            HStack(spacing: 2) {
                ForEach(weekdaySymbols, id: \.self) { symbol in
                    Text(symbol)
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                }
            }

            CycleMonthBoard(
                month: displayedMonth,
                selected: loggedFlows,
                predicted: predictedKeys,
                cellSize: 36,
                rowSpacing: 8,
                onTap: handleTap
            )

            HStack(spacing: 14) {
                legend(style: .logged, text: "经期")
                legend(style: .predicted, text: "预测")
                Spacer()
            }
            .padding(.top, 2)

            Text("点日期直接记录，再点一下取消；虚线是按你的记录推算的（「健康」不提供预测日，两边可能差一两天，可在设置 → Apple 健康 → 预测口径里固定周期长度）。")
                .font(.system(size: 10))
                .foregroundStyle(.tertiary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(14)
        .background(cardColor, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func legend(style: CycleDayCircle.Style, text: String) -> some View {
        HStack(spacing: 5) {
            CycleDayCircle(style: style, size: 9)
            Text(text)
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - 直接在月历上记录

    /// 现在已经记着的每一天（`CycleMath.dayKey` → 那天的经量）。
    ///
    /// 点完的那一瞬间先用手里的快照，等 `@Query` 追上来再换回库里的真值
    /// （见 `flashFlows` 的注释）。
    private var loggedFlows: [Int: CycleFlowLevel] {
        if let flashFlows { return flashFlows }
        return CycleLogCommit.flowMap(from: liveRecords)
    }

    /// 点月历上的某一天：本月内直接记 / 取消，上个月 / 下个月的格子用来翻月。
    private func handleTap(_ date: Date) {
        let month = calendar.component(.month, from: date)
        guard month == calendar.component(.month, from: displayedMonth),
              calendar.component(.year, from: date) == calendar.component(.year, from: displayedMonth) else {
            shiftMonth(date < displayedMonth ? -1 : 1)
            return
        }
        togglePeriod(on: date)
    }

    /// 点一下记为经期，再点一下取消 —— 只动这一天，其余日子原样保留。
    private func togglePeriod(on date: Date) {
        guard trackingEnabled else { return }
        let day = calendar.startOfDay(for: date)
        guard day <= calendar.startOfDay(for: Date()) else { return }

        CrashLog.step("点击日期：\(CycleMath.dayKey(day))")
        let all = CycleLogCommit.allRecords(in: context, fallback: liveRecords)
        var map = CycleLogCommit.flowMap(from: all)
        let key = CycleMath.dayKey(day)
        let removing = map.removeValue(forKey: key) != nil
        if !removing {
            map[key] = flowForNewDay(day, in: map, records: all)
        }

        // 不套 withAnimation：落库 + save 是同步跑主线程的，
        // 塞进动画事务里会在同一帧里既改模型又改视图，容易踩到 SwiftData 的失效对象。
        // 月历本来就是按数据重算的，圆圈的显隐照样看得出来。
        //
        // 先把「点完之后应该是怎样」按住给网格用：这一帧粉圈就会出现，
        // 不用等 SwiftData 把 @Query 回灌进来（录屏里那段空白就是 1 秒多的假死）。
        flashFlows = map
        flashToken = UUID()
        let token = flashToken
        // 震动放在落库之前：手感必须跟着手指，不能等写库跑完才震。
        SoundLibrary.impact(removing ? .soft : .light)

        CycleLogCommit.apply(selected: map, records: all, context: context, health: health)
        CrashLog.step("点击日期：apply 返回")

        // 兜底：2 秒内 @Query 还没动静（写库失败 / 磁盘满），把快照撤掉，
        // 免得日历上一直画着一个库里并不存在的圈。正常情况下 onChange 会先把它清掉。
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
            guard flashToken == token else { return }
            flashFlows = nil
        }

        CrashLog.step("点击日期：处理结束")
    }

    /// 新记的一天沿用隔壁那天的经量，其次用这一天所在记录的整体经量。
    private func flowForNewDay(_ day: Date, in map: [Int: CycleFlowLevel], records: [CycleRecord]) -> CycleFlowLevel {
        if let previous = calendar.date(byAdding: .day, value: -1, to: day),
           let flow = map[CycleMath.dayKey(previous)] {
            return flow
        }
        if let next = calendar.date(byAdding: .day, value: 1, to: day),
           let flow = map[CycleMath.dayKey(next)] {
            return flow
        }
        return records.first(where: { $0.contains(day) })?.flow ?? .medium
    }

    private func shiftMonth(_ delta: Int) {
        guard let next = calendar.date(byAdding: .month, value: delta, to: displayedMonth) else { return }
        withAnimation(.easeOut(duration: 0.18)) { displayedMonth = next }
    }

    // MARK: - 健康

    private var healthCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "heart.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(CyclePalette.rose)
                Text("Apple 健康")
                    .font(.subheadline.weight(.semibold))
                Spacer(minLength: 0)
                Text(health.statusMessage)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Text("连上「健康」后，你在系统「经期跟踪」里新增、改日期、删掉一次经期，这一页都会跟着更新；在这里记的每一天也会逐日写回「健康」，并带上周期开始标记。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if health.autoSyncPaused {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(Color.orange)
                    Text("自动同步暂停中")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.orange)
                    Spacer(minLength: 0)
                    Button("恢复") {
                        health.resumeAutoSync()
                        Task { await health.sync(context: context, manual: true) }
                    }
                    .font(.caption.weight(.semibold))
                    .buttonStyle(.plain)
                    .foregroundStyle(CyclePalette.rose)
                }
            }

            if let problem = health.problemMessage {
                Text(problem)
                    .font(.caption)
                    .foregroundStyle(Color.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if health.staleCopyCount > 0 {
                Button {
                    showingStaleCleanup = true
                } label: {
                    Label("清掉 \(health.staleCopyCount) 条健康里已不存在的记录", systemImage: "trash")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.orange)
                }
                .buttonStyle(.plain)
            }

            if health.lastSyncDate != nil {
                Text("上一轮：从「健康」读到 \(health.pulledPeriodCount) 段，写回 \(health.pushedDayCount) 天。")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 10) {
                Button {
                    Task {
                        isRequestingHealth = true
                        // 只给了「读取」时 canWrite 一直是 false，
                        // 按「有没有同步过」判断，避免每点一次都弹一次授权。
                        if health.lastSyncDate == nil { _ = await health.requestAuthorization() }
                        await health.sync(context: context, manual: true)
                        isRequestingHealth = false
                    }
                } label: {
                    HStack(spacing: 6) {
                        if isRequestingHealth || health.isSyncing {
                            ProgressView().controlSize(.mini).tint(.white)
                        }
                        Text(health.lastSyncDate == nil ? "连接「健康」" : "立即同步")
                            .font(.footnote.weight(.semibold))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(CyclePalette.roseDeep, in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(isRequestingHealth || health.isSyncing)

                if let last = health.lastSyncDate {
                    Text("上次同步 \(last.shortTime)")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }
        }
        .padding(14)
        .background(cardColor, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .alert("清掉本机副本？", isPresented: $showingStaleCleanup) {
            Button("取消", role: .cancel) {}
            Button("清掉", role: .destructive) {
                health.removeStaleCopies(context: context)
            }
        } message: {
            Text("这一轮没从「健康」读到任何经期数据。如果「读取」权限被关掉了，请先在系统里打开；确认健康里确实已经删掉这些记录，再清掉本机副本。")
        }
    }

    // MARK: - 历史记录

    private var historyCard: some View {
        let visible = liveRecords.filter { $0.activeDayCount > 0 }
        return VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("历史记录")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                if !visible.isEmpty {
                    Text("\(visible.count) 次")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, 14)
            .padding(.bottom, 8)

            if visible.isEmpty {
                Text("还没有记录。在下面的月历上点几天就能记，或在「健康」里记过之后回来同步。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 14)
                    .padding(.bottom, 16)
            } else {
                ForEach(visible) { record in
                    Button {
                        openLog(at: record.startDate)
                    } label: {
                        HStack(spacing: 10) {
                            RoundedRectangle(cornerRadius: 2)
                                .fill(CyclePalette.rose)
                                .frame(width: 3, height: 30)

                            VStack(alignment: .leading, spacing: 3) {
                                Text(record.rangeLabel)
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(.primary)
                                Text(record.detailLabel)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }

                            Spacer(minLength: 0)

                            if record.origin == .health {
                                Text("健康")
                                    .font(.system(size: 9, weight: .semibold))
                                    .foregroundStyle(CyclePalette.rose)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(CyclePalette.rose.opacity(0.14), in: Capsule())
                            }

                            Image(systemName: "chevron.right")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 9)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        Button(role: .destructive) {
                            pendingDelete = record
                        } label: {
                            Label("取消这次记录", systemImage: "trash")
                        }
                    }

                    if record.uuid != visible.last?.uuid {
                        Divider()
                            .overlay(colorScheme == .dark ? background.hairline : Color(uiColor: .separator).opacity(0.4))
                            .padding(.leading, 31)
                    }
                }

                Text("点一条记录可以翻到那几天的月历上改；要整次删掉就长按它。")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 14)
                    .padding(.top, 10)
                    .padding(.bottom, 12)
            }
        }
        .background(cardColor, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

// MARK: - 记录月经（一整屏月历，月份横向翻页）

/// 面板能往前补记多少个月。
private let cycleBackfillMonths = 12
/// 面板能往后看到多少个月的预测。
private let cycleForwardMonths = 3

/// 点一天记为经期，再点一下取消；底部「保存」一次写回。
///
/// 只画**一个月**，左右滑动 / 点箭头翻月（往前 12 个月补记，往后 3 个月看预测）。
/// 之前是「一整条可滚动的 16 个月」，`scrollTo` + 懒加载 + 吸顶星期栏
/// 三者叠在一起，打开面板和点日期时会把滚动位置顶歪（日期看着「跳」了一下），
/// 所以改成翻页：一屏一个月，布局固定，点哪儿就是哪儿。
struct CycleLogSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Environment(\.colorScheme) private var colorScheme
    @EnvironmentObject private var health: CycleHealthService
    @Query(sort: \CycleRecord.startDate, order: .reverse) private var records: [CycleRecord]

    let initialMonth: Date

    @AppStorage(AppBackground.storageKey) private var backgroundRaw = ""

    /// `CycleMath.dayKey` → 那天的经量。字典里有 = 这天记为经期。
    @State private var selected: [Int: CycleFlowLevel] = [:]
    @State private var original: [Int: CycleFlowLevel] = [:]
    /// 最后点的那一天：底部用它切经量。
    @State private var focusKey: Int?
    /// 当前翻到第几个月（`months` 的下标）。
    @State private var page = cycleBackfillMonths
    @State private var didLoad = false

    @AppStorage(CalendarWeekStart.storageKey) private var mondayFirst = false
    private var calendar: Calendar {
        var value = Calendar.current
        value.firstWeekday = mondayFirst ? 2 : 1
        return value
    }
    private var weekdaySymbols: [String] {
        mondayFirst ? ["一", "二", "三", "四", "五", "六", "日"]
                    : ["日", "一", "二", "三", "四", "五", "六"]
    }

    private var background: AppBackground { AppBackground.resolved(raw: backgroundRaw, scheme: colorScheme) }
    private var pageColor: Color {
        colorScheme == .dark ? background.base : Color(uiColor: .systemGroupedBackground)
    }
    /// 「预测口径」改了之后这一页要立刻重算：读一下这个 @AppStorage 就够了
    /// （真正的取值由 `CycleMath.stats` 读同一个键）。
    @AppStorage(CycleSettings.manualCycleLengthKey) private var manualCycleLength = 0
    private var stats: CycleStats {
        let _ = manualCycleLength
        return CycleMath.stats(records: liveRecords)
    }
    private var predictedKeys: Set<Int> { CycleMath.predictedDayKeys(stats: stats) }
    private var liveRecords: [CycleRecord] { records.filter { $0.isAlive } }
    private var todayStart: Date { calendar.startOfDay(for: Date()) }
    private var hasChanges: Bool { selected != original }

    /// 面板里的月份：`initialMonth` 前后各若干个月，按时间顺序排。
    private var months: [Date] {
        let base = CycleMonthGrid.monthStart(for: initialMonth, calendar: calendar)
        return (-cycleBackfillMonths...cycleForwardMonths).compactMap {
            calendar.date(byAdding: .month, value: $0, to: base)
        }
    }

    private var currentMonth: Date {
        months.indices.contains(page) ? months[page] : initialMonth
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            divider
            monthNav
            weekdayHeader
            pager
            bottomBar
        }
        .background { pageColor.ignoresSafeArea() }
        .onAppear { loadIfNeeded() }
        // 「健康」同步刚好在面板打开后落地时，把新读回来的日子补进来；
        // 用户已经开始改了就不动，免得把他刚点的东西抹掉。
        .onChange(of: records.count) { _ in
            guard didLoad, !hasChanges else { return }
            let map = CycleLogCommit.flowMap(from: records)
            selected = map
            original = map
        }
    }

    // MARK: 顶部 / 底部

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text("记录月经")
                    .font(.headline)
                Text("点一天记为经期，再点一下取消；虚线是预测。")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            // 原来这里显示的是「所有记录一共多少天」，翻到别的月份也还是那个数，
            // 看着像个不明所以的「179 天」。改成当前这一页的月份已经记了几天。
            Text("本月已记 \(daysInCurrentMonth) 天")
                .font(.caption.weight(.semibold))
                .foregroundStyle(CyclePalette.rose)
                .contentTransition(.numericText())
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    /// 当前翻到的这个月里，已经记为经期的天数。
    private var daysInCurrentMonth: Int {
        let month = currentMonth
        let components = calendar.dateComponents([.year, .month], from: month)
        return selected.keys.reduce(into: 0) { total, key in
            let date = Date(timeIntervalSince1970: TimeInterval(key))
            let other = calendar.dateComponents([.year, .month], from: date)
            if other.year == components.year, other.month == components.month { total += 1 }
        }
    }

    private var divider: some View {
        Divider()
            .overlay(colorScheme == .dark ? background.hairline : Color(uiColor: .separator).opacity(0.35))
    }

    private var monthNav: some View {
        HStack(spacing: 10) {
            Button { step(-1) } label: {
                Image(systemName: "chevron.left")
                    .font(.footnote.weight(.semibold))
                    .frame(width: 34, height: 28)
            }
            .buttonStyle(.plain)
            .foregroundStyle(page > 0 ? Color.secondary : Color.secondary.opacity(0.3))
            .disabled(page <= 0)

            Spacer(minLength: 0)
            Text(CycleFormat.yearMonth(currentMonth))
                .font(.subheadline.weight(.semibold))
                .contentTransition(.numericText())
            Spacer(minLength: 0)

            Button { step(1) } label: {
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .frame(width: 34, height: 28)
            }
            .buttonStyle(.plain)
            .foregroundStyle(page < months.count - 1 ? Color.secondary : Color.secondary.opacity(0.3))
            .disabled(page >= months.count - 1)
        }
        .padding(.horizontal, 12)
        .padding(.top, 6)
    }

    private var weekdayHeader: some View {
        HStack(spacing: 0) {
            ForEach(weekdaySymbols, id: \.self) { symbol in
                Text(symbol)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
            }
        }
        .padding(.vertical, 6)
        .padding(.horizontal, 16)
    }

    /// 一屏一个月，左右滑动翻月 —— 没有纵向滚动，也就没有「滚动位置被顶歪」。
    private var pager: some View {
        TabView(selection: $page) {
            ForEach(Array(months.enumerated()), id: \.offset) { item in
                ScrollView {
                    VStack(spacing: 10) {
                        CycleMonthBoard(
                            month: item.element,
                            selected: selected,
                            predicted: predictedKeys,
                            cellSize: 38,
                            rowSpacing: 10,
                            onTap: { date in tap(date, in: item.element) }
                        )
                        legend
                            .padding(.top, 2)
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 10)
                }
                .scrollBounceBehavior(.basedOnSize)
                .tag(item.offset)
            }
        }
        .tabViewStyle(.page(indexDisplayMode: .never))
    }

    private var legend: some View {
        HStack(spacing: 16) {
            HStack(spacing: 5) {
                CycleDayCircle(style: .logged, size: 10)
                Text("经期")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            }
            HStack(spacing: 5) {
                CycleDayCircle(style: .predicted, size: 10)
                Text("预测")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
    }

    private var bottomBar: some View {
        VStack(spacing: 10) {
            // 高度固定：经量那一行出现 / 消失时整块不跳动。
            Group {
                if let key = focusKey, let flow = selected[key] {
                    flowPicker(key: key, flow: flow)
                } else {
                    Text(hasChanges ? "保存后这几天会写进「健康」，日历上也会跟着标出来。" : "还没有改动。")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .frame(height: 28, alignment: .leading)

            HStack {
                Button("取消") { dismiss() }
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .buttonStyle(.plain)

                Spacer()

                Button {
                    save()
                } label: {
                    Text("保存")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 24)
                        .padding(.vertical, 9)
                        .background(
                            hasChanges ? AnyShapeStyle(CyclePalette.roseDeep) : AnyShapeStyle(Color.secondary.opacity(0.35)),
                            in: Capsule()
                        )
                }
                .buttonStyle(.plain)
                .disabled(!hasChanges)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 10)
        .padding(.bottom, 6)
        .background(.regularMaterial)
    }

    private func flowPicker(key: Int, flow: CycleFlowLevel) -> some View {
        HStack(spacing: 8) {
            Text("经量")
                .font(.caption)
                .foregroundStyle(.secondary)
            ForEach(CycleFlowLevel.allCases) { level in
                Button {
                    selected[key] = level
                } label: {
                    Text(level.label)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(flow == level ? Color.white : Color.primary)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(
                            flow == level ? AnyShapeStyle(CyclePalette.rose) : AnyShapeStyle(Color.primary.opacity(0.08)),
                            in: Capsule()
                        )
                }
                .buttonStyle(.plain)
            }
            Spacer(minLength: 0)
        }
    }

    // MARK: 数据

    private func loadIfNeeded() {
        guard !didLoad else { return }
        didLoad = true

        let map = CycleLogCommit.flowMap(from: liveRecords)
        selected = map
        original = map
        page = cycleBackfillMonths
    }

    private func step(_ delta: Int) {
        let target = min(max(page + delta, 0), months.count - 1)
        guard target != page else { return }
        withAnimation(.easeInOut(duration: 0.22)) { page = target }
    }

    /// 只有本月内的日子能点：翻出来的上个月 / 下个月格子只作参照。
    private func tap(_ date: Date, in month: Date) {
        let components = calendar.dateComponents([.year, .month], from: date)
        let monthComponents = calendar.dateComponents([.year, .month], from: month)
        guard components.year == monthComponents.year,
              components.month == monthComponents.month else { return }
        toggle(date)
    }

    private func toggle(_ date: Date) {
        let day = calendar.startOfDay(for: date)
        guard day <= todayStart else { return }
        let key = CycleMath.dayKey(day)

        if selected[key] != nil {
            selected.removeValue(forKey: key)
            if focusKey == key { focusKey = nil }
            SoundLibrary.impact(.soft)
            return
        }

        // 新勾的一天：优先沿用隔壁那天的经量，其次用这次记录的整体经量。
        let previous = calendar.date(byAdding: .day, value: -1, to: day).map(CycleMath.dayKey)
        let next = calendar.date(byAdding: .day, value: 1, to: day).map(CycleMath.dayKey)
        let inherited = previous.flatMap { selected[$0] }
            ?? next.flatMap { selected[$0] }
            ?? liveRecords.first(where: { $0.contains(day) })?.flow
            ?? .medium

        selected[key] = inherited
        focusKey = key
        SoundLibrary.impact(.light)
    }

    private func save() {
        guard hasChanges else { dismiss(); return }
        CycleLogCommit.apply(selected: selected, records: liveRecords, context: context, health: health)
        dismiss()
    }
}

// MARK: - 把「勾了哪些天」落回记录

/// 月历上勾的日子 → `CycleRecord`。
///
/// 数据模型还是「开始日 + 天数（可逐日取消）」，所以一段连续的勾选就是一次经期：
/// - 新勾的日子如果紧挨着某条现成记录，就把它接上去（前后各留 1 天）；
/// - 接不上就新建一条；
/// - 没勾的日子从原记录里逐日取消，一天不剩的记录直接收掉。
enum CycleLogReconciler {
    struct Result {
        var changed: [CycleRecord] = []
        var deleted: [CycleRecord] = []
    }

    @discardableResult
    static func apply(
        selected: [Int: CycleFlowLevel],
        records: [CycleRecord],
        context: ModelContext,
        calendar: Calendar = .current
    ) -> Result {
        var result = Result()
        var seen = Set<ObjectIdentifier>()
        var all = records

        func touch(_ record: CycleRecord) {
            if seen.insert(ObjectIdentifier(record)).inserted {
                result.changed.append(record)
            }
        }

        // 改之前就记着的日子：只改经量时不必给每天都写一条显式经量 ——
        // 健康读回来的记录中间可能有本来就没记的空档，写了就等于凭空补一条出血记录。
        var wasLogged = Set<Int>()
        for record in all {
            for day in record.dayRange where !record.isCanceled(day) {
                wasLogged.insert(CycleMath.dayKey(day))
            }
        }

        // 1. 记着、这次没勾的日子 → 逐日取消。
        for record in all {
            for day in record.dayRange where !record.isCanceled(day) && selected[CycleMath.dayKey(day)] == nil {
                record.setCanceled(true, on: day)
                CycleCancelMarks.add(day)
                touch(record)
            }
        }

        // 2. 新勾的日子：按连续段落成记录（落在某条记录范围内的是「恢复」，第 3 步处理）。
        var covered = Set<Int>()
        for record in all {
            for day in record.dayRange { covered.insert(CycleMath.dayKey(day)) }
        }
        let addedDays = selected.keys
            .filter { !covered.contains($0) }
            .sorted()
            .map { calendar.startOfDay(for: Date(timeIntervalSince1970: TimeInterval($0))) }

        var runs: [[Date]] = []
        for day in addedDays {
            if let last = runs.last?.last,
               calendar.dateComponents([.day], from: last, to: day).day == 1 {
                runs[runs.count - 1].append(day)
            } else {
                runs.append([day])
            }
        }

        // 一次经期最多 15 天：勾选超过 15 天时按 15 天切段。
        // 不切的话，`extend` 会被模型上限截断，多出来的那几天永远记不进去，
        // 下一次点击又会为它们新建一条记录 —— 记录会越攒越多。
        for run in runs.flatMap({ $0.chunked(into: CycleMath.maxPeriodDays) }) {
            guard let first = run.first, let last = run.last else { continue }
            if let host = neighbor(
                of: first,
                last: last,
                in: all,
                calendar: calendar,
                maxSpan: CycleMath.maxPeriodDays
            ) {
                extend(host, toStart: first, end: last, calendar: calendar)
                for day in run { clearCancelMark(day) }
                touch(host)
            } else {
                let record = CycleRecord(
                    startDate: first,
                    dayCount: run.count,
                    flow: selected[CycleMath.dayKey(first)] ?? .medium
                )
                for day in run { clearCancelMark(day) }
                context.insert(record)
                all.append(record)
                touch(record)
            }
        }

        // 3. 逐日经量；之前取消过、这次又勾上的日子顺手恢复。
        for record in all {
            var didChange = false
            for (offset, day) in record.dayRange.enumerated() {
                let key = CycleMath.dayKey(day)
                guard let flow = selected[key] else { continue }
                if record.isCanceled(day) {
                    record.setCanceled(false, on: day)
                    clearCancelMark(day)
                    didChange = true
                }
                // 新勾上的那天一定要显式写经量，否则从「健康」读回来的记录
                // 会把这一天当成「中间空档」跳过，样本根本不会写进去。
                let isNew = !wasLogged.contains(key)
                if isNew || record.flow(atDayIndex: offset + 1) != flow {
                    record.setExplicitFlow(flow, atDayIndex: offset + 1)
                    didChange = true
                }
            }
            record.trimCanceledDays()
            if didChange { touch(record) }
        }

        // 4. 一天都不剩的记录：收掉（删除时会撤回写进「健康」的样本）。
        for record in all where record.isFullyCanceled {
            result.deleted.append(record)
        }
        result.changed.removeAll { record in result.deleted.contains { $0 === record } }
        return result
    }

    /// 重新记为经期时，把「取消痕迹」和「删过这一天」的名单一起清掉，
    /// 免得以后从「健康」再拉数据时被这两份名单挡住。
    private static func clearCancelMark(_ day: Date) {
        CycleCancelMarks.remove(day)
        CycleDeletedPeriods.remove(CycleMath.dayKey(day))
    }

    /// 紧挨着这段日子的记录：前一天 / 后一天正好是它的第一天 / 最后一天，且接上去不会压到别的记录。
    private static func neighbor(
        of first: Date,
        last: Date,
        in records: [CycleRecord],
        calendar: Calendar,
        maxSpan: Int
    ) -> CycleRecord? {
        for record in records where !record.isFullyCanceled {
            guard record.isAlive,
                  let activeFirst = record.firstActiveDay,
                  let activeLast = record.lastActiveDay else { continue }

            let rightAfter = calendar.dateComponents([.day], from: activeLast, to: first).day == 1
            let rightBefore = calendar.dateComponents([.day], from: last, to: activeFirst).day == 1
            guard rightAfter || rightBefore else { continue }

            let newStart = min(calendar.startOfDay(for: record.startDate), first)
            let newEnd = max(calendar.startOfDay(for: record.endDate), last)
            // 接上去会超过 15 天：这条记录已经到上限了，另起一条。
            let span = (calendar.dateComponents([.day], from: newStart, to: newEnd).day ?? 0) + 1
            guard span <= maxSpan else { continue }

            let overlaps = records.contains { other in
                guard other !== record, other.isAlive, !other.isFullyCanceled,
                      let start = other.firstActiveDay,
                      let end = other.lastActiveDay else { return false }
                return start <= newEnd && newStart <= end
            }
            if !overlaps { return record }
        }
        return nil
    }

    /// 把记录拉长到新的首尾。开始日一变，逐日经量的下标会跟着平移，所以按「绝对日期」重新摊一遍。
    private static func extend(_ record: CycleRecord, toStart start: Date, end: Date, calendar: Calendar) {
        var flows: [Int: Int] = [:]
        for (offset, day) in record.dayRange.enumerated() {
            if let raw = record.explicitFlow(atDayIndex: offset + 1)?.rawValue {
                flows[CycleMath.dayKey(day)] = raw
            }
        }

        let newStart = min(calendar.startOfDay(for: record.startDate), calendar.startOfDay(for: start))
        let newEnd = max(calendar.startOfDay(for: record.endDate), calendar.startOfDay(for: end))
        let span = (calendar.dateComponents([.day], from: newStart, to: newEnd).day ?? 0) + 1

        record.startDate = newStart
        record.dayCount = max(1, min(15, span))
        record.dayFlowRaws = record.dayRange.map { flows[CycleMath.dayKey($0)] ?? 0 }
    }
}

// MARK: - 落库 + 写回「健康」

/// 「勾了哪些天」→ 存库 → 按需写回「健康」。
///
/// 经期页直接点日期、记录面板点完保存，走的都是这一条，
/// 免得两处各写一遍、哪天只有一边补了逻辑。
/// 落库本身在主线程完成（视图手势就在主线程），后台只拿纯值。
///
/// 以前 `apply` 里那句 `Task { ... }` 没有 actor 标注，会落到**后台线程**上，
/// 而后面的 `record.isAlive` / `health.recordDidChange(record:)` 都要碰 SwiftData 模型。
/// SwiftData 的模型不是线程安全的，跨线程读一个陌生上下文里的对象，进程会被直接带走 ——
/// 表现就是「点一下记经期就闪退」。现在这个 Task 明确跑在 `@MainActor` 上。
enum CycleLogCommit {
    /// 现在的库里到底记着哪些天（`CycleMath.dayKey` → 经量）。
    ///
    /// 直接从 `context` 取而不是用视图手里的 `@Query` 快照：连点两天时，
    /// 第二次点击必须看到第一次刚存进去的记录，否则会把前一天当成「没勾」取消掉。
    static func flowMap(from records: [CycleRecord]) -> [Int: CycleFlowLevel] {
        var map: [Int: CycleFlowLevel] = [:]
        for record in records where record.isAlive {
            for (offset, day) in record.dayRange.enumerated() where !record.isCanceled(day) {
                map[CycleMath.dayKey(day)] = record.flow(atDayIndex: offset + 1)
            }
        }
        return map
    }

    static func allRecords(in context: ModelContext, fallback: [CycleRecord]) -> [CycleRecord] {
        ((try? context.fetch(FetchDescriptor<CycleRecord>())) ?? fallback).filter { $0.isAlive }
    }

    static func apply(
        selected: [Int: CycleFlowLevel],
        records: [CycleRecord],
        context: ModelContext,
        health: CycleHealthService
    ) {
        let all = allRecords(in: context, fallback: records)
        CrashLog.step("落库：reconciler 开始（现有 \(all.count) 条，勾选 \(selected.count) 天）")
        let result = CycleLogReconciler.apply(selected: selected, records: all, context: context)
        CrashLog.step("落库：reconciler 结束（changed \(result.changed.count) / deleted \(result.deleted.count)）")

        // 一天都不剩的记录**就地收掉**：删除和 save 必须在这一次同步调用里做完。
        //
        // 以前把删除丢给后台 Task：删完那一帧视图手里还捧着旧的 @Query 快照，
        // 再去读它的 dayRange / activeDayCount，就是访问一个已经失效的模型，
        // SwiftData 会把进程直接带走（「记录一次经期就闪退」就是这么来的）。
        // 现在只把纯值（开始日 + 日期列表）交给后台去清「健康」。
        var forgotten: [ForgottenPeriod] = []
        for record in result.deleted {
            forgotten.append(ForgottenPeriod(start: record.startDate, days: record.dayRange))
            context.delete(record)
        }

        StartupGuard.phase("记录经期-落库")
        CrashLog.step("落库：context.save 开始")
        try? context.save()
        CrashLog.step("落库：context.save 返回")

        let changed = result.changed.filter { $0.isAlive }
        guard !forgotten.isEmpty || !changed.isEmpty else { return }

        // 明确钉在主线程：`health` 是 `@MainActor`，模型也只能在主线程上读。
        Task { @MainActor in
            StartupGuard.phase("记录经期-清理健康")
            CrashLog.step("异步：开始清理健康（forgotten \(forgotten.count) / changed \(changed.count)）")
            for item in forgotten {
                await health.forgetPeriod(startDate: item.start, days: item.days)
            }
            CrashLog.step("异步：清理健康完成")
            for record in changed where record.isAlive {
                CrashLog.step("异步：recordDidChange 开始")
                await health.recordDidChange(record, context: context)
                CrashLog.step("异步：recordDidChange 完成")
            }
            StartupGuard.phase("记录经期-完成")
            CrashLog.step("异步：全部完成")
        }
    }

    /// 已经被删掉的经期：后台只拿这些**纯值**去清「健康」，不再碰模型对象。
    private struct ForgottenPeriod {
        let start: Date
        let days: [Date]
    }
}

// MARK: - 日历页里的经期行

/// 日历页当天列表里的一行「经期第 N 天 / 预计经期」。
struct CycleDayInlineRow: View {
    let dayIndex: Int?
    let isPredicted: Bool

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: isPredicted ? "drop" : "drop.fill")
                .font(.system(size: 19, weight: .light))
                .foregroundStyle(CyclePalette.rose)
                .frame(width: 23)
                .padding(.top, 1)

            VStack(alignment: .leading, spacing: 3) {
                Text(isPredicted ? "预计经期" : "经期第 \(dayIndex ?? 1) 天")
                    .font(.body.weight(.medium))
                    .foregroundStyle(.primary)
                Text(isPredicted ? "按平均周期推算，不是实际记录" : "来自经期跟踪")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 0)
        }
        .padding(.vertical, 8)
        .contentShape(Rectangle())
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
        .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
    }
}
