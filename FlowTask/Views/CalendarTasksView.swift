import SwiftUI
import SwiftData
import EventKit
import UIKit

/// 日历界面展示的系统日程行（EKEvent 的轻量快照）
struct SystemEventRow: Identifiable {
    let id: String
    let title: String
    let start: Date
    let end: Date
    let isAllDay: Bool
    let calendarTitle: String
    let colorHex: String
}

/// 日历「今日」标记（空心环 + 今日数字）的配色方案。
///
/// 1.69 之前今日环直接用系统强调色（蓝），和经期的玫红放在一起冷热撞色，整页偏生硬。
/// 现在做成可选方案：默认浅紫，另有蓝 / 薄荷 / 蜜桃 / 琥珀 / 天青五套，
/// 在「日历设置」里切换，选择存在 `AppStorage`（`CalendarTodayPalette.storageKey`）。
///
/// 每套都给「浅色外观」和「深色外观」各一组值 —— 同一个色相在白底上要压深、
/// 在黑底上要提亮，否则要么看不见、要么刺眼。色值按对比度挑过：
/// 浅色环 ≥ 2.5（on 白）、浅色数字 ≥ 3.3、深色环/数字 ≥ 5（on 深底）。
enum CalendarTodayPalette: String, CaseIterable, Identifiable {
    case lilac
    case blue
    case mint
    case peach
    case amber
    case sky

    static let storageKey = "calendarTodayPalette"

    /// 兜底：存的值被改坏 / 旧版本没写过时，一律用默认的浅紫。
    static var current: CalendarTodayPalette {
        guard let raw = UserDefaults.standard.string(forKey: storageKey),
              let palette = CalendarTodayPalette(rawValue: raw) else { return .lilac }
        return palette
    }

    var id: String { rawValue }

    var title: String {
        switch self {
        case .lilac: return "浅紫"
        case .blue: return "晴蓝"
        case .mint: return "薄荷"
        case .peach: return "蜜桃"
        case .amber: return "琥珀"
        case .sky: return "天青"
        }
    }

    /// 设置页色卡上显示的那个代表色（浅色外观那一档，和今日环 / 新建按钮同一档）。
    var swatch: Color { Color(hex: lightText) }

    // MARK: 色值

    private var lightText: String {
        switch self {
        case .lilac: return "#9468F5"
        case .blue: return "#3F5CE6"
        case .mint: return "#178A66"
        case .peach: return "#C95826"
        case .amber: return "#A86A08"
        case .sky: return "#1779B5"
        }
    }

    private var darkRing: String {
        switch self {
        case .lilac: return "#C9B3FF"
        case .blue: return "#8FA3FF"
        case .mint: return "#5FE0BC"
        case .peach: return "#FFB48F"
        case .amber: return "#FFC85C"
        case .sky: return "#74CBFF"
        }
    }

    private var darkText: String {
        switch self {
        case .lilac: return "#C9B3FF"
        case .blue: return "#8FA3FF"
        case .mint: return "#5FE0BC"
        case .peach: return "#FFB48F"
        case .amber: return "#FFC85C"
        case .sky: return "#74CBFF"
        }
    }

    /// 今日环的颜色。
    ///
    /// 浅色外观下和右下角「新建任务」圆钮**同一个色值**（`lightText`）：
    /// 以前环用淡一档的 `#B08CFF`、按钮用深一档的 `#9468F5`，
    /// 圆钮是实心的所以看着更重，两个紫色摆在同一屏里明显不是一套（1.80 反馈）。
    /// 深色外观两档本来就相同，无需处理。
    func ring(for scheme: ColorScheme) -> Color {
        Color(hex: scheme == .dark ? darkRing : lightText)
    }

    /// 今日数字（以及今日那格农历）的颜色，比环深一档才读得清。
    func text(for scheme: ColorScheme) -> Color {
        Color(hex: scheme == .dark ? darkText : lightText)
    }
}

/// 日历页下半部分可以整块挪动的两个模块。
///
/// 有人把日历当「看日子」的，纪念日要顶在上面；有人当「看今天要干什么」的，
/// 任务模块要顶在上面。顺序和显隐都放进「日历设置 → 日历模块」，
/// 用两个 `AppStorage` 记住，不改数据、不影响同步。
enum CalendarModule: String, CaseIterable, Identifiable {
    case anniversaries
    case tasks

    static let orderKey = "calendarModuleOrder"
    static let showsAnniversaryKey = "calendarAnniversaryModuleVisible"
    static let showsTasksKey = "calendarTasksModuleVisible"
    static let defaultOrder = "anniversaries,tasks"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .anniversaries: return "纪念日"
        case .tasks: return "当天任务"
        }
    }

    var icon: String {
        switch self {
        case .anniversaries: return "calendar.badge.clock"
        case .tasks: return "checklist"
        }
    }

    /// 存的是 `"tasks,anniversaries"` 这样的逗号串。缺项、写坏了都按默认顺序补齐。
    static func order(from raw: String) -> [CalendarModule] {
        var result = raw
            .split(separator: ",")
            .compactMap { CalendarModule(rawValue: String($0)) }
        for module in CalendarModule.allCases where !result.contains(module) {
            result.append(module)
        }
        return result
    }

    static func raw(from order: [CalendarModule]) -> String {
        order.map(\.rawValue).joined(separator: ",")
    }
}

struct CalendarTasksView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.colorScheme) private var colorScheme
    @EnvironmentObject private var notificationService: NotificationService
    @EnvironmentObject private var syncService: SyncService
    @EnvironmentObject private var taskMenu: TaskMenuCoordinator
    @Query(sort: \TaskItem.sortOrder) private var tasks: [TaskItem]
    @Query(sort: \Anniversary.sortOrder) private var anniversaries: [Anniversary]
    /// 经期记录：只用于在月历上着色与当天列表里加一行，不参与任务排序。
    @Query(sort: \CycleRecord.startDate) private var cycleRecords: [CycleRecord]

    @State private var displayedMonth = Date()
    @State private var selectedDate = Date()
    /// 上一次左右滑切月的时间：防止翻页动画没完又触发一次。
    @State private var lastMonthSwipeAt = Date.distantPast
    @State private var dayTasksExpanded = true
    /// 纪念日倒计时置顶模块：section 常驻，只收起内容行（header 上的展开按钮不会消失）。
    @AppStorage("calendarAnniversaryExpanded") private var anniversaryExpanded = true
    /// 模块顺序与显隐（日历设置里改）。
    @AppStorage(CalendarModule.orderKey) private var moduleOrderRaw = CalendarModule.defaultOrder
    @AppStorage(CalendarModule.showsAnniversaryKey) private var showsAnniversaryModule = true
    @AppStorage(CalendarModule.showsTasksKey) private var showsTasksModule = true
    /// 经期记录总开关：关掉后月历不再着色、当天不再加「经期第 N 天」这一行。
    @AppStorage(CycleSettings.enabledKey) private var cycleTrackingEnabled = true
    /// 今日环配色方案（设置页切换）：月历格与吸顶周条共用这一份。
    @AppStorage(CalendarTodayPalette.storageKey) private var todayPaletteRaw = CalendarTodayPalette.lilac.rawValue
    /// 经期日又正好是今天时，环要不要换一套单独的颜色（设置 → 日历设置里切换）。
    @AppStorage(CycleTodayRingStyle.enabledKey) private var separateCycleRing = true
    @AppStorage(CycleTodayRingStyle.styleKey) private var cycleRingStyleRaw = CycleTodayRingStyle.fallback.rawValue
    /// 系统日程与任务一起显示在任务模块里，不再单独分组。
    @State private var systemEventRows: [SystemEventRow] = []
    @State private var editingEvent: SystemEventRow?
    /// 整月的节假日名字（元旦 / 春节 / 中秋…）。
    ///
    /// 只认「节假日」类订阅日历里的全天事件：「中国大陆节假日」这类订阅日历就是全天事件，
    /// 接了它月历上才看得到节日名。生日、会议之类的全天事件不再往格子里塞文字 ——
    /// 一格只有 40 多磅宽，塞进去就是一团糊，日期本身反而看不清了。
    @State private var monthHolidays: [Int: String] = [:]
    /// 月份翻页方向（左右滑 / 箭头）：+1 看下个月，-1 看上个月。
    @State private var monthDirection = 1
    /// 换月过渡期间「上个月那 42 格」的快照。
    ///
    /// 以前这里用的是 `.id(displayedMonth)` + `.transition(.move)`：在 `List` 行里
    /// SwiftUI 不会真的把两块按自身宽度平移，而是让新旧两份**重叠**在同一位置
    /// （录屏里就是 `3 8`、`4 9`、`5 10` 这种两套日期糊在一格、农历也重影），
    /// 标题的 `numericText` 也跟着在同一个位置叠两份。
    /// 现在过渡完全自己算位移：新旧两份各占一边，滑完就把旧的丢掉。
    @State private var outgoingMonth: MonthGridSnapshot?
    /// 过渡进度 0…1。
    ///
    /// 静止态是 **0**，这很重要：`withAnimation` 的起点必须是「已经真正渲染过的那一帧」。
    /// 静止态 0 意味着屏幕上的新月位移是 `(1-0)×宽度 = 宽度`（在屏幕外），
    /// 翻月时把进度推到 1，spring 才有从 0 到 1 的区间可走。
    /// 1.68 曾为了修「整块日历不显示」把静止态改成 1 —— 结果 spring 从 1 算到 1，
    /// 动画直接消失（录屏里就是「啪一下」换月）。
    /// 真正治「不显示」的是下面的 `incomingMonthOffset`：没有旧月份快照时位移恒为 0。
    @State private var monthSlide: CGFloat = 0
    /// 网格实际可用宽度，用来算滑出的距离。
    @State private var gridWidth: CGFloat = 0
    /// 过渡中：期间不接受新的翻月，避免两套动画互相打断后停在半路。
    @State private var monthShiftInFlight = false
    /// 这次过渡是什么时候开始的：万一动画的完成回调没回来（切后台 / 被系统打断），
    /// 用它兜底放行，免得「过渡中」永远为真、再也翻不了月。
    @State private var monthShiftStartedAt = Date.distantPast
    /// 过渡序号：收尾时对一下号，旧过渡的完成回调不能影响新过渡。
    @State private var monthShiftGeneration = 0
    /// 月历滚出屏幕后，顶部那条吸顶整周条要不要显示。
    ///
    /// 只有跨过阈值时才改这个 Bool（不是一个连续的偏移量），所以整个上下滑过程
    /// 最多触发两次 SwiftUI 失效，42 个日期格不会被拖进每帧重排 —— 掉帧的坑这里踩过一次。
    @State private var showsCompactWeek = false

    /// 列表的坐标空间名 + 月历那行的 anchor id（点吸顶条左侧日期 → 滚回顶部）。
    fileprivate static let gridSpaceName = "calendarListSpace"
    fileprivate static let gridAnchorID = "calendarGridTop"

    @ScaledMetric(relativeTo: .body) private var baseCellHeight: CGFloat = 46

    /// 日期字号（设置 → 日历 → 日期字号）。默认「标准」= 18pt，比以前的 16pt 大一号。
    @AppStorage(CalendarDaySize.storageKey) private var daySizeIndex = 1

    private var dayFontSize: CGFloat { CalendarDaySize.size(for: daySizeIndex) }
    /// 日期圆直径：跟着字号走，避免大字号时数字顶到圆边。
    private var dayCircleSize: CGFloat { dayFontSize + 12 }
    /// 「今天 / 选中」的圆环直径：必须比「数字 + 农历」整块更高，才能把农历也框进去。
    /// 数字盒 = dayCircleSize（含上下留白），农历一行 11pt，再留出 5pt 上下呼吸。
    private var dayRingSize: CGFloat { dayCircleSize + 16 }

    /// 格子高度同时受「系统动态字体」和「日期字号」影响，取其中较大的那个；
    /// 还要留得下当天的圆环（否则环会被行高裁掉一半）。
    private var cellHeight: CGFloat { max(baseCellHeight, dayRingSize + 6) }

    /// 日历设置里选的「每周第一天」：改这个值，表头顺序和 1 号前面的空格数会一起变。
    @AppStorage(CalendarWeekStart.storageKey) private var mondayFirst = false
    @State private var showingCalendarSettings = false

    private var calendar: Calendar {
        var value = Calendar.current
        value.firstWeekday = mondayFirst ? 2 : 1
        return value
    }
    private var weekdaySymbols: [String] {
        mondayFirst ? ["一", "二", "三", "四", "五", "六", "日"]
                    : ["日", "一", "二", "三", "四", "五", "六"]
    }
    private let gridSpacing: CGFloat = 4

    // 月份网格按 7 天一行切成固定行（`dayModelRows`）。不要用 LazyVGrid：
    // 容器高度动画时它会重新分配 flexible 列宽 / 行高，
    // 表现为「收起展开时首行日期缩进 / 错位」。

    /// 补齐相邻月日期：首尾行用相邻月的真实日期填满（非本月淡色显示）。
    private var dayCells: [Date] {
        guard
            let range = calendar.range(of: .day, in: .month, for: displayedMonth),
            let first = calendar.date(from: calendar.dateComponents([.year, .month], from: displayedMonth))
        else { return [] }

        var cells: [Date] = []
        let leading = CalendarWeekStart.leadingCount(firstOfMonth: first, calendar: calendar)
        if leading > 0,
           let prevStart = calendar.date(byAdding: .day, value: -leading, to: first) {
            for offset in 0..<leading {
                cells.append(calendar.date(byAdding: .day, value: offset, to: prevStart) ?? first)
            }
        }
        for day in range {
            cells.append(calendar.date(byAdding: .day, value: day - 1, to: first) ?? first)
        }
        // 一律补满 6 行（42 格）：只有 5 周的月份也补上下一月的日期。
        // 这样网格高度恒定 —— 换月时下面那些任务行、纪念日行不会整块跳一格，
        // 过渡里的新旧两份也是同一个尺寸，滑起来才对得上。
        while cells.count < 42,
              let last = cells.last,
              let next = calendar.date(byAdding: .day, value: 1, to: last) {
            cells.append(next)
        }
        return cells
    }

    // MARK: 日历格模型（缓存）

    /// 已经算好的 42 格状态。`nil` 表示还没算过——首帧直接现算，
    /// 避免「先空一帧再出格子」的闪动；之后都走缓存，只在依赖变化时重算。
    @State private var cachedDayModels: [CalendarDayModel]?

    private var dayModels: [CalendarDayModel] { cachedDayModels ?? buildDayModels() }

    private var dayModelRows: [[CalendarDayModel]] {
        var rows: [[CalendarDayModel]] = []
        var row: [CalendarDayModel] = []
        for model in dayModels {
            row.append(model)
            if row.count == 7 { rows.append(row); row = [] }
        }
        if !row.isEmpty { rows.append(row) }
        return rows
    }

    private var selectedDayKey: Int {
        Int(calendar.startOfDay(for: selectedDate).timeIntervalSince1970)
    }

    /// 选中这一天的起止区间。
    ///
    /// 判断「任务是不是这天的」用 `start <= due < end` 就够 —— 纯 `Date` 比较，
    /// 每条任务零次日历运算。以前用的是 `calendar.isDate(_:inSameDayAs:)`：
    /// 那要把两个日期都拆成年月日再比，一屏几十条 × 每次重绘都要重算。
    private var selectedDayRange: (start: Date, end: Date) {
        let start = calendar.startOfDay(for: selectedDate)
        let end = calendar.date(byAdding: .day, value: 1, to: start) ?? start.addingTimeInterval(86_400)
        return (start, end)
    }

    private func rebuildDayModels() {
        cachedDayModels = buildDayModels()
    }

    /// 经期记录的「指纹」：条数不变、但某条的天数 / 开始被改了时，也要重算格子。
    private var cycleFingerprint: [Double] {
        liveCycleRecords.map {
            $0.startDate.timeIntervalSince1970 + Double($0.activeDayCount) * 100_000
        }
    }

    /// 当前选中的今日环配色（存坏了就回默认浅紫）。
    private var todayPalette: CalendarTodayPalette {
        CalendarTodayPalette(rawValue: todayPaletteRaw) ?? .lilac
    }

    /// 「今天」那个环的颜色。
    ///
    /// 普通日子跟随今日环配色；经期日又正好是今天时，看设置里有没有开单独颜色
    /// （默认深粉，见 `CycleTodayRingStyle`），没开就还是跟随配色。
    private func todayRingColor(isCycleDay: Bool) -> Color {
        if isCycleDay, separateCycleRing {
            return (CycleTodayRingStyle(rawValue: cycleRingStyleRaw) ?? .fallback).color(for: colorScheme)
        }
        return todayPalette.ring(for: colorScheme)
    }

    /// 一帧只算一次：`predictedCycleKeys`（内部要重排全部记录、算加权平均）
    /// 和农历换算都只在这里跑，格子里只读现成的值。
    private func buildDayModels() -> [CalendarDayModel] {
        let cells = dayCells
        guard !cells.isEmpty else { return [] }

        // `calendar` 是计算属性，每读一次都要重建一个 `Calendar`（还要改 firstWeekday）。
        // 这里循环 42 次，先在局部拿一份。
        let cal = calendar
        let month = cal.component(.month, from: displayedMonth)
        let year = cal.component(.year, from: displayedMonth)
        let predicted = predictedCycleKeys
        let records = liveCycleRecords
        let enabled = cycleTrackingEnabled
        let holidays = monthHolidays

        var result: [CalendarDayModel] = []
        result.reserveCapacity(cells.count)

        for date in cells {
            let dayStart = cal.startOfDay(for: date)
            let key = Int(dayStart.timeIntervalSince1970)
            let cellMonth = cal.component(.month, from: dayStart)
            let inMonth = cellMonth == month
                && cal.component(.year, from: dayStart) == year
            let holiday = holidays[key]

            // 经期日实心玫红，预测日虚线环 —— 和「纪念日 / 任务」的色条分开。
            let isCycleDay = enabled && CycleMath.isPeriodDay(date, records: records)
            // 逐日取消掉的日子：不填色、不画预测圈 —— 取消就是「这天没有经期」。
            let isCycleCanceled = enabled && !isCycleDay
                && (CycleMath.canceledRecord(date, in: records) != nil
                    || CycleCancelMarks.isMarked(date))
            let isCyclePredicted = enabled && !isCycleDay && !isCycleCanceled
                && predicted.contains(CycleMath.dayKey(date))

            let number = cal.component(.day, from: date)
            // 农历 / 节假日 / 相邻月的「M月」：有节假日就先让位给节假日。
            let caption = holiday ?? (inMonth || number != 1 ? date.lunarText : "\(cellMonth)月")

            result.append(
                CalendarDayModel(
                    dayKey: key,
                    date: date,
                    number: number,
                    caption: caption,
                    isHoliday: holiday != nil,
                    inMonth: inMonth,
                    isToday: cal.isDateInToday(date),
                    isCycleDay: isCycleDay,
                    isCycleCanceled: isCycleCanceled,
                    isCyclePredicted: isCyclePredicted
                )
            )
        }
        return result
    }

    // MARK: 经期

    private struct CycleRowState {
        let dayIndex: Int?
        let isPredicted: Bool
    }

    /// 只留还在库里的记录：`@Query` 的数组在刚删完记录的那一帧可能还压着失效对象。
    private var liveCycleRecords: [CycleRecord] { cycleRecords.filter { $0.isAlive } }

    @AppStorage(CycleSettings.manualCycleLengthKey) private var manualCycleLength = 0
    private var cycleStats: CycleStats {
        let _ = manualCycleLength
        return CycleMath.stats(records: liveCycleRecords)
    }

    private var predictedCycleKeys: Set<Int> {
        guard cycleTrackingEnabled else { return [] }
        return CycleMath.predictedDayKeys(stats: cycleStats)
    }

    /// 选中日期的经期状态：实际记录优先于预测。记录关掉时一律不显示。
    /// 被取消掉的那一天什么也不显示 —— 取消等于「这天没有经期」，不留标记。
    private var selectedCycleRow: CycleRowState? {
        guard cycleTrackingEnabled else { return nil }
        // 取消过的日子连「预测经期」那一行也不给，整页都不留痕迹。
        if CycleCancelMarks.isMarked(selectedDate) { return nil }
        if let record = CycleMath.record(covering: selectedDate, in: liveCycleRecords) {
            return CycleRowState(dayIndex: record.dayIndex(of: selectedDate), isPredicted: false)
        }
        if predictedCycleKeys.contains(CycleMath.dayKey(selectedDate)) {
            return CycleRowState(dayIndex: nil, isPredicted: true)
        }
        return nil
    }

    // MARK: 折叠几何

    private var monthRowCount: Int { max(1, dayModels.count / 7) }
    private var rowPitch: CGFloat { cellHeight + gridSpacing }
    private var fullGridHeight: CGFloat { CGFloat(monthRowCount) * rowPitch }

    private var selectedDateTasks: [TaskItem] {
        let range = selectedDayRange
        let start = range.start
        let end = range.end
        return tasks.filter { task in
            // 已删除的（同步里被镜像删掉、或刚在别处删掉）先跳过，而且**这一行不许读它的属性**：
            // SwiftData 对已失效模型取属性是 `_assertionFailure`，直接带走进程。
            guard !DeadModels.isDead(task) else { return false }
            guard let due = task.dueDate else { return false }
            return due >= start && due < end
        }
        .sorted { lhs, rhs in
            if lhs.isCompleted != rhs.isCompleted { return !lhs.isCompleted }
            return (lhs.dueDate ?? .distantFuture) < (rhs.dueDate ?? .distantFuture)
        }
    }

    /// 正在播「收起」动画、还没真正落库删除的任务。
    ///
    /// 为什么需要：`context.delete` + `@Query` 的刷新时机不受我们控制，
    /// 直接在 `withAnimation` 里删，行有时候是「啪」一下消失（@Query 的刷新落在
    /// 事务之外，SwiftUI 拿不到「这一行少了」这个差异）。现在先把它从可见列表里摘掉，
    /// 行按过渡动画滑走、下面的行补上来，0.26 秒之后才真正删库 —— 动画一定看得见。
    @State private var deletingTaskIDs: Set<UUID> = []

    private func deleteWithAnimation(_ task: TaskItem) {
        // 已经在删（或已经被同步删掉）的直接略过：这条判断必须在读任何属性之前。
        guard !DeadModels.isDead(task) else { return }
        let uuid = task.uuid
        guard !deletingTaskIDs.contains(uuid) else { return }
        CrashLog.step("日历：删除任务 \(task.title.prefix(20))")
        withAnimation(.easeInOut(duration: 0.24)) {
            _ = deletingTaskIDs.insert(uuid)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.26) {
            // 退场动画播完再动库：SwiftData 的 delete + save 是同步跑主线程的，
            // 和动画抢同一帧会把「行滑走」那一帧整帧吞掉。
            //
            // 这里**不能**再包一层 `withAnimation`：行早就从列表里摘掉了，开事务只会让
            // SwiftUI 在「模型已删、@Query 还没刷新」的那几毫秒里重算一次 body ——
            // 那正是 SIGTRAP（SwiftData `_assertionFailure`）的来源。
            TaskActions.delete(
                task,
                context: context,
                notificationService: notificationService
            )
            // `TaskActions.delete` 已经把它登记进 `DeadModels`，行不会再回来；
            // 这里摘掉 uuid 只是别让集合越攒越多。
            deletingTaskIDs.remove(uuid)
        }
    }

    var body: some View {
        // 每帧只取一次：格子有 42 个，逐格调用这两个属性就是 42 次
        // `startOfDay` + 42 次数组切分。
        let selKey = selectedDayKey
        let rows = dayModelRows
        // 「当天的任务」和「纪念日倒计时」以前在 body 里被引用三四次（`isEmpty` 一次、
        // `ForEach` 一次、表头再数一次），每一次都是全量 filter + 排序，农历纪念日还要
        // 各扫一遍日期。这里取一次快照，下面所有位置共用。
        let dayTasksAll = selectedDateTasks
        // 正在播退场动画的那几条先从列表里摘掉，行才会「滑走」而不是「消失」。
        // 判断「这一天有没有安排」仍然看完整的一份，否则删最后一条的那 0.26 秒里
        // 会先闪一下「这一天没有安排」。
        let dayTasks = dayTasksAll.filter { !deletingTaskIDs.contains($0.uuid) }
        let anniversaryEntries = upcomingAnniversaries

        return NavigationStack {
            // 整页只有**一个**滚动容器。
            //
            // 以前上半部分是「固定不动的日历 + 手写的上下拖拽」，下半部分是 `List`：
            // 两套滚动手势，切周那段每帧都要改高度、裁剪 42 个格子 ——
            // 手感就是「上半卡、下半滑，而且两块各管各的」。
            // 现在日历就是 `List` 的第一行，跟着内容一起滚：上下滑到哪儿都是同一套
            // 原生滚动手势，不参与任何手势裁决，也就没有掉帧。
            //
            // 代价是「月历滚出屏幕之后看不到今天是哪天」—— 所以补了一条**吸顶的整周条**：
            // 月历滑到导航栏底下时浮出来（见 `compactWeekStrip`），点左侧日期回顶部。
            ScrollViewReader { scroller in
            List {
                calendarGridRow(rows: rows, selKey: selKey)
                    .id(Self.gridAnchorID)

                if !anniversaries.isEmpty, showsAnniversaryModule, moduleOrder.first == .anniversaries {
                    anniversaryHeaderRow
                    if anniversaryExpanded {
                        ForEach(anniversaryEntries, id: \.item.uuid) { entry in
                            anniversaryRow(entry)
                        }
                    }
                }

                if showsTasksModule {
                dayHeaderRow(taskCount: dayTasks.count)

                if dayTasksExpanded {
                    if dayTasksAll.isEmpty && systemEventRows.isEmpty && selectedCycleRow == nil {
                        Text("这一天没有安排")
                            .foregroundStyle(.secondary)
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)
                            .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
                    } else {
                        if let cycleRow = selectedCycleRow {
                            CycleDayInlineRow(
                                dayIndex: cycleRow.dayIndex,
                                isPredicted: cycleRow.isPredicted
                            )
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)
                            .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
                        }

                        ForEach(dayTasks) { task in
                            TaskRowView(
                                task: task,
                                onToggle: {
                                    TaskActions.toggleCompletion(
                                        task,
                                        context: context,
                                        notificationService: notificationService
                                    )
                                },
                                onFlag: {
                                    TaskActions.toggleFlag(task, context: context)
                                }
                            )
                            .swipeActions(edge: .leading, allowsFullSwipe: true) {
                                Button {
                                    TaskActions.toggleCompletion(
                                        task,
                                        context: context,
                                        notificationService: notificationService
                                    )
                                } label: {
                                    Label(task.isCompleted ? "取消完成" : "完成", systemImage: "checkmark")
                                }
                                .tint(.green)

                                Button {
                                    TaskActions.toggleUrgent(
                                        task,
                                        context: context,
                                        notificationService: notificationService
                                    )
                                } label: {
                                    Label(task.isUrgent ? "取消紧急" : "紧急", systemImage: "bolt.fill")
                                }
                                .tint(.red)
                            }
                            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                Button {
                                    TaskActions.toggleFlag(task, context: context)
                                } label: {
                                    Label(task.isFlagged ? "取消标记" : "标记", systemImage: "flag.fill")
                                }
                                .tint(.orange)

                                Button(role: .destructive) {
                                    // 走带退场的删除：行先滑走、下面的行补上来，
                                    // 0.26s 之后才真正落库（见 `deleteWithAnimation`）。
                                    deleteWithAnimation(task)
                                } label: {
                                    Label("删除", systemImage: "trash")
                                }
                            }
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)
                            .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
                            // 删除时整行往左收走：`ForEach` 的数据里少了这一条，
                            // 系统会按这条过渡把它推出去，而不是直接消失。
                            .transition(
                                .asymmetric(
                                    insertion: .opacity,
                                    removal: .move(edge: .leading).combined(with: .opacity)
                                )
                            )
                        }

                        // 系统日历日程：不再单独分组，与任务一起按时间混排展示。
                        ForEach(systemEventRows) { row in
                            SystemEventInlineRow(row: row) {
                                editingEvent = row
                            }
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)
                            .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
                        }
                    }
                }
                }

                // 顺序反过来时，纪念日模块跟在任务模块后面。
                if !anniversaries.isEmpty, showsAnniversaryModule, moduleOrder.first == .tasks {
                    anniversaryHeaderRow
                    if anniversaryExpanded {
                        ForEach(anniversaryEntries, id: \.item.uuid) { entry in
                            anniversaryRow(entry)
                        }
                    }
                }
            }
            // 外层已经铺了 AppBackgroundFill，`List` 只需要把系统分组底色去掉。
            // 再调 `.appPageBackground()` 会在 `List` 里叠**第二张**底图画布，
            // 开了照片底图时滚动要多合成一层 1600px 图，也是掉帧的来源之一。
            .scrollContentBackground(.hidden)
            .listStyle(.plain)
            // 用来量「月历滚出去多少」：坐标空间挂在列表上，第一行报自己的 minY。
            .coordinateSpace(name: Self.gridSpaceName)
            .onPreferenceChange(GridTopOffsetKey.self) { top in
                // 每一帧都会进来，但状态只在跨过阈值时才改 —— 上下滑一整屏，
                // 真正触发的 SwiftUI 失效最多两次，不会把 42 个格子拖进每帧重排。
                guard top.isFinite else { return }
                let shouldShow = showsCompactWeek ? top < -26 : top < -46
                guard shouldShow != showsCompactWeek else { return }
                withAnimation(.easeOut(duration: 0.16)) { showsCompactWeek = shouldShow }
            }
            .frame(maxWidth: 760)
            // 吸顶的整周条：盖在列表顶部，只有月历滚上去之后才出现。
            .overlay(alignment: .top) {
                if showsCompactWeek {
                    compactWeekStrip {
                        withAnimation(.spring(response: 0.34, dampingFraction: 0.9)) {
                            scroller.scrollTo(Self.gridAnchorID, anchor: .top)
                        }
                    }
                    .transition(.move(edge: .top).combined(with: .opacity))
                }
            }
            .frame(maxWidth: .infinity)
            .background { AppBackgroundFill() }
            }
            .navigationTitle("")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                // 月份标题放进导航栏，和左右两个圆钮同一行：顶部原来空出一整行
                // 放大字「2026年12月」，白占 ~44pt 高度。点标题仍然是「回到今天」。
                ToolbarItem(placement: .principal) {
                    monthTitleButton
                }
                ToolbarItem(placement: .topBarLeading) {
                    if cycleTrackingEnabled {
                        NavigationLink {
                            CycleView()
                        } label: {
                            Image(systemName: "heart.text.square")
                        }
                        .accessibilityLabel("经期跟踪")
                    }
                }
                // 日历设置挪到导航栏右上角：和左上角的经期入口成对，
                // 不再和「今天 / 收起」挤在月份那一行（五个按钮排一起，最后一个几乎点不到）。
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showingCalendarSettings = true
                    } label: {
                        Image(systemName: "slider.horizontal.3")
                    }
                    .accessibilityLabel("日历设置")
                }
            }
            .overlay(alignment: .bottomTrailing) {
                // 传「这一天」而不是「这一刻」：以前直接把 `selectedDate`（= Date()）递进去，
                // 面板就默认带着 22:52 这种当前时刻，用户明明只想记在「今天」。
                // 取 startOfDay 之后时间分量为 0，面板和任务都按「只有日期、没有时间点」处理。
                QuickTaskLauncher(initialDate: calendar.startOfDay(for: selectedDate))
            }
            .onAppear {
                // 首帧是现算的（`cachedDayModels == nil`），这里只是把它存下来；
                // 节假日由 `reloadMonthEvents` 的 `defer` 再算一次。
                reloadSystemEvents()
                reloadMonthEvents()
            }
            .onChange(of: selectedDate) { _ in reloadSystemEvents() }
            .onChange(of: cycleFingerprint) { _ in rebuildDayModels() }
            .onChange(of: cycleTrackingEnabled) { _ in rebuildDayModels() }
            .onChange(of: mondayFirst) { _ in rebuildDayModels() }
            .onChange(of: displayedMonth) { _ in
                reloadSystemEvents()
                reloadMonthEvents()
            }
            .onReceive(NotificationCenter.default.publisher(for: .EKEventStoreChanged)) { _ in
                // 自己刚写进去的事件也会走这里。那种情况下面的 `updateSystemEvent`
                // 已经主动刷过一次，再全量重载两遍只是白烧 CPU（还会让日历一闪）。
                guard !syncService.isSelfTriggeredChange else { return }
                reloadSystemEvents()
                reloadMonthEvents()
            }
            .sheet(item: $editingEvent) { row in
                SystemEventEditorView(row: row) { title, start, end in
                    if syncService.updateSystemEvent(id: row.id, title: title, start: start, end: end) {
                        reloadSystemEvents()
                    }
                }
            }
            .sheet(isPresented: $showingCalendarSettings) {
                NavigationStack {
                    CalendarSettingsView()
                        .toolbar {
                            ToolbarItem(placement: .topBarTrailing) {
                                Button("完成") { showingCalendarSettings = false }
                            }
                        }
                }
            }
        }
    }

    // MARK: - 顶部（年 + 月，点标题回今天）

    /// 导航栏正中的月份标题。
    ///
    /// 原来它在导航栏下面单独占一行、字号 26pt，顶上那 44pt 除了一个标题什么都没有。
    /// 现在直接放进 `principal`，和左右两个圆钮同高，字号收到 17pt（导航栏标准）。
    /// 点标题仍然是「回到今天」，不在当前月时标题右侧给一个很小的回箭头提示。
    private var monthTitleButton: some View {
        Button {
            withAnimation(.spring(response: 0.36, dampingFraction: 0.88)) {
                selectedDate = Date()
            }
            // 走同一套过渡：从 2027 年 1 月点回今天时，也是横向滑回去。
            shiftMonth(
                to: Date(),
                direction: Date() > displayedMonth ? 1 : -1
            )
        } label: {
            // 标题固定居中：右边那个「↺今天」用 overlay 贴在旁边，
            // 不参与布局 —— 否则它一出现、一消失，标题就会横向抖一下。
            Text(headerTitle)
                .font(.system(size: 17, weight: .semibold, design: .rounded))
                .lineLimit(1)
                .minimumScaleFactor(0.72)
                .foregroundStyle(.primary)
                .overlay(alignment: .trailing) {
                    if !isViewingCurrentPeriod {
                        HStack(spacing: 2) {
                            Image(systemName: "arrow.uturn.backward")
                                .font(.system(size: 9, weight: .bold))
                            Text("今天")
                                .font(.system(size: 10, weight: .semibold))
                        }
                        .foregroundStyle(todayPalette.text(for: colorScheme))
                        .fixedSize()
                        .offset(x: 42)
                        .transition(.opacity)
                        .allowsHitTesting(false)
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isViewingCurrentPeriod ? headerTitle : "\(headerTitle)，轻点回到今天")
        .accessibilityAddTraits(.isButton)
    }

    /// 当前显示的是不是「今天所在的月」：不是才显示「回今天」的提示。
    private var isViewingCurrentPeriod: Bool {
        calendar.isDate(displayedMonth, equalTo: Date(), toGranularity: .month)
    }

    /// 标题：「2026年12月」。
    ///
    /// 这里**不能**现建 `DateFormatter`：它在每一帧 body 里都会被读一次，
    /// 构造一个 formatter 比格式化本身贵得多，也是掉帧的常见来源。
    private var headerTitle: String {
        displayedMonth.chineseYearMonth
    }

    // MARK: - 选日期

    /// 点格子：只动选中态；点了相邻月的日期才顺带翻月。
    private func selectDay(_ model: CalendarDayModel) {
        withAnimation(.easeInOut(duration: 0.18)) {
            selectedDate = model.date
        }
        guard !model.inMonth else { return }
        // 相邻月的日期被点中：用同一套横向推移翻过去，不要瞬间换内容。
        shiftMonth(to: model.date, direction: model.date > displayedMonth ? 1 : -1)
    }

    // MARK: - 纪念日倒计时置顶模块

    /// 选中日期视角的纪念日列表：剩余天数按「选中的那一天」算。
    ///
    /// 以前这里用 `item.daysUntil`，它永远以「今天」为基准。
    /// 于是用户点开 12 月 20 日，看到的还是「相对今天还有几天」，
    /// 和自己正在看的日子完全对不上。
    private var upcomingAnniversaries: [(item: Anniversary, date: Date, days: Int)] {
        let anchor = calendar.startOfDay(for: selectedDate)
        return anniversaries
            .map { item -> (item: Anniversary, date: Date, days: Int) in
                let next = item.nextOccurrence(from: anchor)
                let days = calendar.dateComponents(
                    [.day],
                    from: anchor,
                    to: calendar.startOfDay(for: next)
                ).day ?? 0
                return (item, next, days)
            }
            .sorted { $0.date < $1.date }
    }

    private func countdownText(_ entry: (item: Anniversary, date: Date, days: Int)) -> String {
        // 文案规则和模型里的 `countdownText(from:)` 一致（那边是唯一真值来源），
        // 但天数直接用本行已经算好的 `days`：模型那个方法内部会再走一遍
        // `nextOccurrence` —— 农历纪念日一次要扫好几百天，一行一次就是整屏卡顿。
        if entry.item.isElapsedCounting(from: selectedDate) {
            let elapsed = max(0, -entry.days)
            return elapsed == 0 ? "今天" : "已经 \(elapsed) 天"
        }
        return entry.days == 0 ? "今天" : "还有 \(entry.days) 天"
    }
    // MARK: - 日历网格（List 的第一行）

    /// 一个月 42 格的网格本体。
    ///
    /// 抽成函数是因为换月过渡期间屏幕上同时有「旧月 + 新月」两份，
    /// 两份必须用完全一样的布局参数，才不会一边宽一边窄。
    private func monthGrid(rows: [[CalendarDayModel]], selKey: Int) -> some View {
        VStack(spacing: gridSpacing) {
            ForEach(rows.indices, id: \.self) { index in
                HStack(spacing: gridSpacing) {
                    ForEach(rows[index]) { model in
                        CalendarDayCell(
                            model: model,
                            selectedKey: selKey,
                            fontSize: dayFontSize,
                            circleSize: dayCircleSize,
                            ringSize: dayRingSize,
                            cellHeight: cellHeight
                        ) {
                            selectDay(model)
                        }
                        .frame(maxWidth: .infinity)
                        .frame(height: cellHeight)
                    }
                }
                .frame(height: cellHeight)
            }
        }
        .frame(height: fullGridHeight, alignment: .top)
    }

    /// 新月份的横向位移。
    ///
    /// 「静止 = 0」直接写进公式里：没有旧月份快照就是静止态，位移恒为 0；
    /// 只有过渡中（`outgoingMonth != nil`）才按进度从 ±整块宽度收到 0。
    /// 1.67 的「日历整块不显示」就是这条公式忽略了静止态 ——
    /// 静止时 `monthSlide == 0`，`(1-0)×宽度` 把 42 格全推到屏幕外。
    private var incomingMonthOffset: CGFloat {
        guard outgoingMonth != nil else { return 0 }
        return (1 - monthSlide) * CGFloat(monthDirection) * gridWidth
    }

    /// 月历网格：作为 `List` 的第一行，跟着整页一起滚。
    ///
    /// 这里只留「左右滑切月」一个手势；上下滑交给系统的滚动视图，
    /// 不再自己写拖拽去改高度 —— 那才是「上半卡、下半滑」的根因。
    private func calendarGridRow(rows: [[CalendarDayModel]], selKey: Int) -> some View {
        VStack(spacing: 4) {
            HStack(spacing: gridSpacing) {
                ForEach(weekdaySymbols, id: \.self) { symbol in
                    Text(symbol)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                        .frame(height: 16)
                }
            }

            ZStack(alignment: .top) {
                // 旧月份：占比 0 → 1 时整块往左（-1 方向往右）滑出去。
                // 不看它是否能点：过渡里只有新月份接手势，点旧月那半截会翻回去。
                if let outgoing = outgoingMonth {
                    monthGrid(rows: outgoing.rows, selKey: selKey)
                        .offset(x: -monthSlide * CGFloat(monthDirection) * gridWidth)
                        .allowsHitTesting(false)
                }
                // 新月份：从另一侧滑进来。静止态位移必须是 0（见 `incomingMonthOffset`）。
                monthGrid(rows: rows, selKey: selKey)
                    .offset(x: incomingMonthOffset)
            }
            .frame(height: fullGridHeight, alignment: .top)
            // 换月滑动的距离就是这个宽度（量在 `clipped` 之前，才是整块的真实宽度）。
            .background {
                GeometryReader { geo in
                    Color.clear
                        .onAppear { gridWidth = geo.size.width }
                        .onChange(of: geo.size.width) { _, width in gridWidth = width }
                }
            }
            // 换月是整块横向滑入滑出，必须裁掉越界的部分，
            // 否则滑动中途能在行两端看到溢出的日期格。
            .clipped()
        }
        .padding(.horizontal, 6)
        .padding(.top, 2)
        .padding(.bottom, 4)
        // 把「这一行滚到哪了」报给页面：吸顶整周条靠它决定出不出场。
        // 放在 `background` 里测，绝不影响这一行自己的布局。
        .background {
            GeometryReader { geo in
                Color.clear.preference(
                    key: GridTopOffsetKey.self,
                    value: geo.frame(in: .named(Self.gridSpaceName)).minY
                )
            }
        }
        .contentShape(Rectangle())
        .simultaneousGesture(monthSwipeGesture)
        .listRowInsets(EdgeInsets())
        .listRowSeparator(.hidden)
        .listRowBackground(Color.clear)
    }

    // MARK: - 纪念日

    /// 存坏的顺序串、或只有一半的旧值都在 `CalendarModule.order(from:)` 里补齐，这里直接用。
    private var moduleOrder: [CalendarModule] {
        CalendarModule.order(from: moduleOrderRaw)
    }

    private var anniversaryHeaderRow: some View {
        Button {
            withAnimation(.easeInOut(duration: 0.2)) { anniversaryExpanded.toggle() }
        } label: {
            HStack(spacing: 9) {
                Image(systemName: anniversaryExpanded ? "chevron.down" : "chevron.right")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.secondary)
                // RW 标和标题放进同一个 HStack 再统一着色。
                // 以前 RWMarkIcon 是模板图，继承的是外层那个 `.primary`，
                // 只有「纪念日」三个字是橙的，于是左边白、右边橙 —— 看着像两种颜色拼在一起。
                HStack(spacing: 7) {
                    RWMarkIcon(size: 23)
                    Text("纪念日")
                        .font(.system(size: 16, weight: .semibold))
                }
                .foregroundStyle(.orange)

                Spacer(minLength: 4)

                // 不是今天时说明一句：右边那些天数是按「选中的那天」算的。
                // （原来这里还有一个「N 项」，和日期标题栏的「N 项」重复，用户要求去掉。）
                if !isSelectedToday {
                    Text("按 \(selectedDate.chineseShortMonthDay)")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(.primary)
        .padding(.top, 14)
        .padding(.bottom, 2)
        .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
        .listRowSeparator(.hidden)
        .listRowBackground(Color.clear)
    }

    private func anniversaryRow(_ entry: (item: Anniversary, date: Date, days: Int)) -> some View {
        Button {
            withAnimation(.easeInOut(duration: 0.18)) {
                selectedDate = entry.date
            }
            shiftMonth(to: entry.date, direction: entry.date > displayedMonth ? 1 : -1)
        } label: {
            HStack(spacing: 10) {
                Circle()
                    .fill(Color(hex: entry.item.colorHex))
                    .frame(width: 9, height: 9)
                VStack(alignment: .leading, spacing: 2) {
                    Text(entry.item.title)
                        .font(.subheadline)
                        .foregroundStyle(.primary)
                    Text("\(entry.item.typeLabel) · \(entry.date.chineseYearMonthDay)")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Text(countdownText(entry))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color(hex: entry.item.colorHex))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
        .listRowInsets(EdgeInsets(top: 3, leading: 16, bottom: 3, trailing: 16))
    }

    // MARK: - 吸顶整周条

    /// 一周七天的紧凑状态。
    ///
    /// 不复用 `CalendarDayModel`：那一份是按「整月 42 格」算的，还要农历 / 节假日，
    /// 吸顶条只要数字和几个标记，没必要为 7 个格子再算一遍农历。
    private struct WeekStripDay: Identifiable {
        let id: Int
        let date: Date
        let number: Int
        let isToday: Bool
        let isSelected: Bool
        let isCycleDay: Bool
        let isCyclePredicted: Bool
    }

    private var weekStripDays: [WeekStripDay] {
        let cal = calendar
        guard let start = cal.dateInterval(of: .weekOfYear, for: selectedDate)?.start else { return [] }
        let records = liveCycleRecords
        let predicted = predictedCycleKeys
        let enabled = cycleTrackingEnabled
        let selKey = selectedDayKey

        return (0..<7).compactMap { offset -> WeekStripDay? in
            guard let day = cal.date(byAdding: .day, value: offset, to: start) else { return nil }
            let dayStart = cal.startOfDay(for: day)
            let key = Int(dayStart.timeIntervalSince1970)
            let isCycleDay = enabled && CycleMath.isPeriodDay(day, records: records)
            return WeekStripDay(
                id: key,
                date: dayStart,
                number: cal.component(.day, from: dayStart),
                isToday: cal.isDateInToday(dayStart),
                isSelected: key == selKey,
                isCycleDay: isCycleDay,
                isCyclePredicted: enabled && !isCycleDay && predicted.contains(CycleMath.dayKey(dayStart))
            )
        }
    }

    /// 月历滚出去之后浮在顶部的整周条。
    ///
    /// 这就是「上滑折叠成一周」那个需求的平替：不做高度动画（那套是 1.3x 卡顿的根因），
    /// 只在月历整块滚出屏幕时把「本周 + 选中日」贴到导航栏下面，
    /// 下滑看任务时始终知道自己在哪一天，也能直接点别的日子换天。
    private func compactWeekStrip(onCollapse: @escaping () -> Void) -> some View {
        HStack(spacing: 2) {
            Button(action: onCollapse) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(selectedDate.chineseShortMonthDay)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.primary)
                    HStack(spacing: 3) {
                        Text(Self.weekdayName(for: selectedDate))
                        Image(systemName: "chevron.up")
                            .font(.system(size: 7, weight: .bold))
                    }
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                }
                .frame(width: 66, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(selectedDate.chineseShortMonthDay) \(Self.weekdayName(for: selectedDate))，轻点回到月历")

            ForEach(weekStripDays) { day in
                stripDayButton(day)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
        .frame(maxWidth: .infinity)
        // 磨砂底：下面就是任务行，不铺一层的话日期数字会跟任务标题叠在一起。
        .background(.ultraThinMaterial)
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(Color.primary.opacity(0.10))
                .frame(height: 0.7)
        }
    }

    private func stripDayButton(_ day: WeekStripDay) -> some View {
        Button {
            // 直接改选中日期，按钮自己的高亮跟着动；
            // 跨月时顺带翻月（和点月历里的相邻月日期同一套逻辑）。
            withAnimation(.spring(response: 0.34, dampingFraction: 0.9)) {
                selectedDate = day.date
            }
            if !calendar.isDate(day.date, equalTo: displayedMonth, toGranularity: .month) {
                shiftMonth(to: day.date, direction: day.date > displayedMonth ? 1 : -1)
            }
        } label: {
            ZStack {
                // 经期日优先：实心玫红盘（和月历格、经期跟踪页同一个粉）。
                // 选中的实心底让位 —— 否则两个实心圆叠在一起只剩最上面那个。
                if day.isCycleDay {
                    Circle()
                        .fill(CyclePalette.rose)
                        .frame(width: 26, height: 26)
                } else if day.isSelected {
                    // 选中：今日配色的实心底（原来固定系统蓝）。
                    // 底上压反色字：浅色外观是白字（对比度 3.8~5.4），
                    // 深色外观底本身很亮，`systemBackground` 会给黑字（8.9~13.7）。
                    Circle()
                        .fill(todayPalette.text(for: colorScheme).opacity(day.isToday ? 0.0 : 1.0))
                        .frame(width: 26, height: 26)
                } else if day.isCyclePredicted && !day.isToday {
                    Circle()
                        .strokeBorder(
                            CyclePalette.rose.opacity(0.8),
                            style: StrokeStyle(lineWidth: 1, dash: [2.2, 2])
                        )
                        .frame(width: 26, height: 26)
                }
                if day.isToday {
                    Circle()
                        .strokeBorder(
                            // 经期日又正好是今天：默认深粉环（和经期粉同色系但更深一档，
                            // 黑环压在粉盘上很脏，纯白又和浅粉分不开）。设置里可以改回白色 /
                            // 浅灰，或者关掉单独颜色、跟随今日环配色 —— 见 `CycleTodayRingStyle`。
                            todayRingColor(isCycleDay: day.isCycleDay),
                            lineWidth: 1.3
                        )
                        .frame(width: 26, height: 26)
                }

                Text("\(day.number)")
                    .font(.system(
                        size: 12,
                        weight: day.isToday || day.isSelected || day.isCycleDay ? .bold : .regular,
                        design: .rounded
                    ))
                    // 经期实心粉 / 选中实心底上用反色字；今天用今日色（跟着配色方案走）。
                    .foregroundStyle(
                        day.isCycleDay
                            ? Color.white
                            : (day.isSelected && !day.isToday
                                ? Color(uiColor: .systemBackground)
                                : (day.isToday ? todayPalette.text(for: colorScheme) : Color.primary))
                    )
                    .frame(width: 26, height: 26)
            }
            .frame(width: 30, height: 30)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(day.number) 日")
    }

    private static func weekdayName(for date: Date) -> String {
        let names = ["周日", "周一", "周二", "周三", "周四", "周五", "周六"]
        let index = Calendar.current.component(.weekday, from: date) - 1
        return (0..<7).contains(index) ? names[index] : ""
    }

    // MARK: - 这一天的任务

    private func dayHeaderRow(taskCount: Int) -> some View {
        Button {
            withAnimation(.easeInOut(duration: 0.2)) { dayTasksExpanded.toggle() }
        } label: {
            HStack(spacing: 7) {
                Image(systemName: dayTasksExpanded ? "chevron.down" : "chevron.right")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.secondary)
                Text(selectedDateTitle)
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text("\(taskCount + systemEventRows.count + (selectedCycleRow == nil ? 0 : 1)) 项")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(.primary)
        .padding(.top, 14)
        .padding(.bottom, 2)
        .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
        .listRowSeparator(.hidden)
        .listRowBackground(Color.clear)
    }

    /// 选中的是不是今天。纪念日的天数默认按今天算，选别的日期时要标出来。
    private var isSelectedToday: Bool {
        calendar.isDate(selectedDate, inSameDayAs: Date())
    }

    private func reloadSystemEvents() {
        // `excludingDead()`：读 `calendarEventIdentifier` 之前先把已删的摘掉，
        // 详见 `DeadModels`（对已失效模型取属性会直接 trap）。
        let mirrored = Set(tasks.excludingDead().compactMap { $0.calendarEventIdentifier })
        let start = Perf.begin()
        systemEventRows = syncService.systemEvents(on: selectedDate)
            .filter { !mirrored.contains($0.eventIdentifier) }
            .map { event in
                SystemEventRow(
                    id: event.eventIdentifier,
                    title: event.title,
                    start: event.startDate,
                    end: event.endDate,
                    isAllDay: event.isAllDay,
                    calendarTitle: event.calendar?.title ?? "",
                    colorHex: event.calendar?.safeColorHex ?? "#4F8DF7"
                )
            }
        Perf.end("日历：读取当天系统日程", since: start)
    }

    /// 把整个月的系统日程读出来：月历格子上的色条 + 节假日名字。
    ///
    /// 只读「已授权」的日历；「中国大陆节假日」这类订阅日历是普通 EKCalendar，
    /// 只要用户在系统日历里订阅了、并且授权时勾上了，就会一起读进来。
    private func reloadMonthEvents() {
        // 节假日本身就是格子上的第二行字，读完必须重算模型，否则节假日出不来。
        defer { rebuildDayModels() }

        guard syncService.calendarGranted,
              let firstCell = dayCells.first,
              let lastCell = dayCells.last,
              let end = calendar.date(byAdding: .day, value: 1, to: lastCell) else {
            monthHolidays = [:]
            return
        }

        let start = Perf.begin()
        let events = syncService.systemEvents(
            from: calendar.startOfDay(for: firstCell),
            to: end
        )
        Perf.end("日历：读取整月系统日程（\(events.count) 条）", since: start, threshold: 0.1)

        var holidays: [Int: String] = [:]
        for event in events {
            guard event.isAllDay, Self.isHolidayCalendar(event) else { continue }
            let title = Self.shortHolidayName(event.title)
            // 一格只放得下三个字左右，更长的（「XX 纪念日」之类）直接不显示。
            guard !title.isEmpty, title.count <= 6 else { continue }
            let start = calendar.startOfDay(for: event.startDate)
            // 全天事件可能横跨多天（假期连休就是这样），逐天铺开。
            let rawEnd = event.endDate.addingTimeInterval(-1)
            let last = calendar.startOfDay(for: max(rawEnd, event.startDate))
            var day = start
            var guardCount = 0
            while day <= last && guardCount < 60 {
                if holidays[dayKey(day)] == nil { holidays[dayKey(day)] = title }
                guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { break }
                day = next
                guardCount += 1
            }
        }

        monthHolidays = holidays
    }

    /// 「春节（休）」→「春节」：格子只有三个字的宽度，括号里的休 / 班标记挤不下，
    /// 又正好把名字顶到被截断（录屏里就是「春节 (休」少了后半个括号）。
    /// 去掉后缀，只留节日名，既看得全也少一层杂讯。
    private static func shortHolidayName(_ raw: String) -> String {
        var name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        for suffix in ["（休）", "（班）", "(休)", "(班)", "（休", "（班", "(休", "(班"] {
            if name.hasSuffix(suffix) {
                name = String(name.dropLast(suffix.count))
                break
            }
        }
        return name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 只看「节假日」类订阅日历：名字里带「节假」或 holiday / festival 的。
    /// 这样生日、纪念日、会议这些全天事件不会把日期格子写满。
    private static func isHolidayCalendar(_ event: EKEvent) -> Bool {
        let title = event.calendar?.title ?? ""
        let lowered = title.lowercased()
        return title.contains("节假")
            || lowered.contains("holiday")
            || lowered.contains("festival")
    }

    private func dayKey(_ date: Date) -> Int {
        Int(calendar.startOfDay(for: date).timeIntervalSince1970)
    }

    // MARK: - 月份切换

    /// 换月快照：过渡期间要和新月份并排显示的上个月那 42 格。
    private struct MonthGridSnapshot: Equatable {
        let month: Date
        let rows: [[CalendarDayModel]]
    }

    /// 换到某个月，并做「旧月滑出、新月滑入」的过渡。
    ///
    /// 位移全部由 `monthSlide` 自己算，不依赖 `.transition`：
    /// `List` 行里的 `.move` 过渡不会真的按自身宽度平移，新旧两份会叠在同一个位置
    /// （这就是录屏里两套日期糊在一格的原因）。
    private func shiftMonth(to newMonth: Date, direction: Int) {
        // 已经在过渡里就不接第二次：两套动画互相打断会停在半路。
        // 超过 1 秒说明完成回调丢了，先把状态清干净再放行（不然会卡在「过渡中」翻不动月）。
        if monthShiftInFlight {
            guard Date().timeIntervalSince(monthShiftStartedAt) >= 1.0 else { return }
            var reset = Transaction()
            reset.disablesAnimations = true
            withTransaction(reset) {
                outgoingMonth = nil
                monthSlide = 0
            }
            monthShiftInFlight = false
        }
        // 同一个月（点的是本月里的日子）只需要换选中态，不用滑动。
        guard !calendar.isDate(newMonth, equalTo: displayedMonth, toGranularity: .month) else { return }

        // 首帧还没量到宽度：直接换，别把状态卡在「过渡中」。
        guard gridWidth > 1 else {
            var instant = Transaction()
            instant.disablesAnimations = true
            withTransaction(instant) {
                displayedMonth = newMonth
                rebuildDayModels()
            }
            return
        }

        monthShiftInFlight = true
        monthShiftStartedAt = Date()
        monthShiftGeneration &+= 1
        let generation = monthShiftGeneration
        monthDirection = direction
        // 旧月份的行数据先定格一份：接下来 `displayedMonth` 就换成新月了。
        outgoingMonth = MonthGridSnapshot(month: displayedMonth, rows: dayModelRows)

        // 换内容这一步必须无动画：新月先被摆到屏幕外那一侧，
        // 否则会看到它从中间「跳」过去。
        var swap = Transaction()
        swap.disablesAnimations = true
        withTransaction(swap) {
            displayedMonth = newMonth
            rebuildDayModels()
            monthSlide = 0
        }

        // 关键：这一步必须**等这一帧真正渲染完**再开始动画。
        //
        // 上面把「新月在屏幕外、旧月还在原位」写进了同一个更新周期，如果紧接着就
        // `withAnimation`，SwiftUI 会把两次状态变更合到同一次提交里：它只拿
        // 「上一次已经画到屏幕上的位移」当起点（也就是静止态的 0），而这次的目标
        // 恰好也是 0 —— spring 从 0 算到 0，动画直接消失，表现就是「啪一下」换月。
        // 让出一次 runloop，等新月被摆到 ±宽度那一帧提交上去，再从那里滑回来。
        // 那一帧的画面和切换前完全一样（旧月正好在原位），所以看不出多了一帧。
        // 用 `asyncAfter` 而不是 `async`：增加的时间只有一个显示帧（60Hz 16.7ms），
        // 但能确定「新月在屏幕外」这一帧已经提交上屏、下一帧的起点就是它，
        // 不会再被合进同一次提交（`async` 排在同一轮 runloop 里，仍有被合并的余地）。
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0 / 60.0) {
            guard generation == self.monthShiftGeneration else { return }
            self.startMonthSlide()
        }
    }

    /// 开始（或补完）一次换月滑动：进度 0 → 1，旧月滑出、新月滑入。
    private func startMonthSlide() {
        let generation = monthShiftGeneration
        var done = Transaction()
        done.disablesAnimations = true

        withAnimation(.spring(response: 0.28, dampingFraction: 0.92)) {
            monthSlide = 1
        } completion: {
            // 只收自己这一次的尾：新过渡已经开了就别把它的状态清掉。
            guard generation == self.monthShiftGeneration else { return }
            withTransaction(done) {
                self.outgoingMonth = nil
                self.monthSlide = 0
            }
            self.monthShiftInFlight = false
        }
    }

    /// 按月份差翻页（左右滑、点相邻月的日期都走这里）。
    private func shift(_ delta: Int) {
        guard let newMonth = calendar.date(byAdding: .month, value: delta, to: displayedMonth) else { return }
        shiftMonth(to: newMonth, direction: delta > 0 ? 1 : -1)
    }

    /// 左右滑切月：挂在日历网格那一行上（整行是 `List` 的第一行）。
    ///
    /// 竖直方向的滑动直接放行给系统滚动视图 —— 只有判定成「横向为主」才切月，
    /// 所以上下滑不会误翻页，滚动手感也不受影响。
    private var monthSwipeGesture: some Gesture {
        DragGesture(minimumDistance: 26)
            .onEnded { value in
                let dx = value.translation.width
                let dy = value.translation.height
                guard abs(dx) > abs(dy) * 1.2, abs(dx) > 55 else { return }
                guard Date().timeIntervalSince(lastMonthSwipeAt) > 0.2 else { return }
                lastMonthSwipeAt = Date()
                shift(dx < 0 ? 1 : -1)
            }
    }

    private var selectedDateTitle: String {
        // 带上星期几：只写「12月9日」时，滑到下面看任务还得心算这是周几。
        // 用 `chineseMonthDayOnly`（M月d日）而不是 `chineseMonthDay`（含「星期二」），
        // 否则拼出来是「12月8日 星期二 周二」，星期显示两遍。
        "\(selectedDate.chineseMonthDayOnly) \(Self.weekdayName(for: selectedDate))"
    }
}

// MARK: - 日历格子（预计算模型）

/// 月历那一行在列表坐标系里的顶部偏移：往上滚是负数。
/// 吸顶整周条靠它判断「月历是不是已经滚出去了」。
private struct GridTopOffsetKey: PreferenceKey {
    static var defaultValue: CGFloat { 0 }
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = min(value, nextValue())
    }
}

/// 一个日期格要显示的全部状态。
///
/// 以前这些东西是在 `dayCell(_:)` 里现算的：每格都要跑 `date.lunarText`（农历换算）、
/// `CycleMath.isPeriodDay`、`predictedCycleKeys`。而 `predictedCycleKeys` 每访问一次
/// 就把全部经期记录重新排序、算一遍加权平均——42 个格子一帧就是 42 遍全量统计。
/// 上下滑动掉帧的元凶就是这个。现在一帧只算一次，算完存成数组。
private struct CalendarDayModel: Identifiable, Equatable {
    let dayKey: Int
    let date: Date
    let number: Int
    /// 农历 / 节假日 / 相邻月的「M月」，已经选好，不用再判断。
    let caption: String
    let isHoliday: Bool
    let inMonth: Bool
    let isToday: Bool
    let isCycleDay: Bool
    let isCycleCanceled: Bool
    let isCyclePredicted: Bool

    var id: Int { dayKey }
}

/// 单个日期格。做成独立 struct 是为了让父视图（列表滚动、折叠进度变化）重算时，
/// SwiftUI 只需要 diff 这些值，不会连带重跑日历 / 经期的计算。
private struct CalendarDayCell: View {
    @Environment(\.colorScheme) private var colorScheme
    /// 今日环配色：设置页切换后，这里跟着 `@AppStorage` 一起变，不用重建格子。
    @AppStorage(CalendarTodayPalette.storageKey) private var todayPaletteRaw = CalendarTodayPalette.lilac.rawValue
    /// 经期日遇上今天时的单独环色（见 `CycleTodayRingStyle`）。
    @AppStorage(CycleTodayRingStyle.enabledKey) private var separateCycleRing = true
    @AppStorage(CycleTodayRingStyle.styleKey) private var cycleRingStyleRaw = CycleTodayRingStyle.fallback.rawValue
    let model: CalendarDayModel
    /// 选中日期的时间戳，父视图算一次传进来，避免每格再跑 `calendar.isDate`。
    let selectedKey: Int
    let fontSize: CGFloat
    /// 数字所在的圆直径（经期实心圆用它）。
    let circleSize: CGFloat
    /// 「今天 / 选中」的那个大圆直径，比 `circleSize` 大一圈，能把农历一起框住。
    let ringSize: CGFloat
    let cellHeight: CGFloat
    let onTap: () -> Void

    private var isSelected: Bool { model.inMonth && model.dayKey == selectedKey }

    /// 农历一行的固定高度。写死高度，才能精确算出「数字 + 农历」整块的垂直中心。
    private var captionHeight: CGFloat { 11 }

    private var todayPalette: CalendarTodayPalette {
        CalendarTodayPalette(rawValue: todayPaletteRaw) ?? .lilac
    }

    /// 今日环的颜色（按当前外观取对应那一档）。
    private var todayRingColor: Color {
        todayPalette.ring(for: colorScheme)
    }

    /// 「今天」那个环最终用的颜色。
    ///
    /// 经期日又正好是今天时，默认换成深粉（和经期粉同色系、更深一档，才分得开「盘」和「环」）；
    /// 设置里可以改成白色 / 浅灰，或者干脆关掉、跟随今日环配色。
    private var todayRingColorWithCycle: Color {
        guard model.isCycleDay, separateCycleRing else { return todayRingColor }
        return (CycleTodayRingStyle(rawValue: cycleRingStyleRaw) ?? .fallback).color(for: colorScheme)
    }

    /// 今日数字的颜色：比环深一档，13pt 的小字才读得清。
    private var todayTextColor: Color {
        todayPalette.text(for: colorScheme)
    }

    private var numberColor: Color {
        // 经期日：实心玫红圆盘（见下面的 ②），上面必须压白字才读得清。
        if model.isCycleDay { return .white }
        // 今天不再「填满一个圆」，而是外面套一个环，数字用今日色：
        // 圆盘 = 经期，描边环 = 今天，形状不同，一眼就能分开。
        if model.isToday { return todayTextColor }
        return model.inMonth ? .primary : Color.secondary.opacity(0.6)
    }

    private var captionColor: Color {
        // 经期日的农历压白字：实心玫红上只有白色够亮（配合加粗字重，见 ④）。
        // 节假日也走这一条 —— 彩色字压在玫红上几乎看不见。
        if model.isCycleDay { return Color.white }
        // 节假日跟着今日配色走（原来固定系统蓝，和整页配色不搭）。
        if model.isHoliday { return todayTextColor }
        if model.isCycleCanceled {
            return model.inMonth ? Color.secondary.opacity(0.8) : Color.secondary.opacity(0.5)
        }
        guard model.inMonth else { return Color.secondary.opacity(0.5) }
        return isSelected || model.isToday ? todayTextColor : Color.secondary.opacity(0.75)
    }

    var body: some View {
        Button(action: onTap) {
            ZStack {
                // ① 选中：和今日环同样大小的圆（不再是圆角方块，两套标记尺寸统一）。
                //    底色跟着今日配色走，浅色外观下是一圈很淡的同色系底，
                //    和今日环叠在一起时是「同色深浅」而不是「蓝底配紫环」。
                if isSelected {
                    Circle()
                        .fill(todayRingColor.opacity(model.isToday ? 0.0 : 0.16))
                        .frame(width: ringSize, height: ringSize)
                }

                // ② 经期：和今日环**同心同径**的实心玫红圆盘（经期跟踪页那个粉色）。
                //
                //    以前这里是一个和数字同心、直径只有 `circleSize` 的小圆：
                //    今日环框的是「数字 + 农历」，小圆只框数字，两个圆心差半行农历，
                //    叠在同一天时就是一个环里套了个偏上去的圆，观感很差（录屏截图）。
                //    圆盘和今日环同圆心、直径只差 2pt（留一点缝看得到外环）。
                //    1.69 之前是 0.3 透明度的淡粉，浅色底上发灰、看着「脏」，
                //    现在改成实心 `CyclePalette.rose`，和经期跟踪页的圈完全一个色；
                //    数字与农历同步改成白字（见 `numberColor` / `captionColor`），
                //    实心底上只有白色够亮，农历照样读得清。
                if model.isCycleDay {
                    Circle()
                        .fill(CyclePalette.rose)
                        .frame(width: ringSize - 2, height: ringSize - 2)
                }

                // ③ 预测经期：虚线圈，同样和今日环同径（不再缩小到数字大小）。
                //    实心盘变深之后，虚线也跟着加重一档，否则两者主次差太多。
                if model.isCyclePredicted && !model.isToday {
                    Circle()
                        .strokeBorder(
                            CyclePalette.rose.opacity(0.8),
                            style: StrokeStyle(lineWidth: 1.3, dash: [2.6, 2.4])
                        )
                        .frame(width: ringSize - 2, height: ringSize - 2)
                }

                // ④ 数字 + 农历（整块在环里居中）
                VStack(spacing: 0) {
                    Text("\(model.number)")
                        .font(.system(
                            size: fontSize,
                            weight: model.isToday || model.isCycleDay ? .bold : .regular,
                            design: .rounded
                        ))
                        .foregroundStyle(numberColor)
                        .frame(width: circleSize, height: circleSize)

                    Text(model.caption)
                        // 经期日的农历加粗一档：白字压实心玫红的对比度只有 2.84，
                        // 9pt 的细字会发虚，靠字重把可读性补回来。
                        .font(.system(size: 9, weight: model.isCycleDay ? .semibold : .regular))
                        .foregroundStyle(captionColor)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .frame(height: captionHeight)
                }

                // ⑤ 今天：和经期圆盘同一圆心的环，把数字和农历一起框住。
                //    普通日子跟着「日历设置 → 今日环配色」走，浅色 / 深色外观各取对应那一档。
                //    经期日又正好是今天时，环换成**深粉**（默认，可在设置里改）：
                //    以前用纯白，浅粉盘上白环太淡，「今天」和「经期」糊成一团；
                //    深粉和粉盘同色系、明显更深，两个信息一眼分开。
                if model.isToday {
                    Circle()
                        .strokeBorder(todayRingColorWithCycle, lineWidth: 1.6)
                        .frame(width: ringSize, height: ringSize)
                }
            }
            .frame(width: ringSize, height: ringSize)
            .frame(maxWidth: .infinity, minHeight: cellHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - 系统日程行（与任务混排）

/// 系统日历日程不再单独分组，直接作为任务模块里的一行展示，
/// 用左侧色条 + 「日历」小标记区分，点按可编辑并写回系统日历。
private struct SystemEventInlineRow: View {
    let row: SystemEventRow
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            HStack(alignment: .center, spacing: 12) {
                // 左侧空心圆：颜色就是系统日历的颜色，和「日历」App 的观感一致。
                Circle()
                    .strokeBorder(Color(hex: row.colorHex).opacity(0.85), lineWidth: 1.8)
                    .frame(width: 15, height: 15)

                VStack(alignment: .leading, spacing: 2) {
                    Text(row.title.isEmpty ? "（无标题）" : row.title)
                        .font(.body)
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                    HStack(spacing: 5) {
                        Circle()
                            .fill(Color(hex: row.colorHex))
                            .frame(width: 5, height: 5)
                        Text(row.calendarTitle.isEmpty ? "系统日历" : row.calendarTitle)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 8)

                Text(row.isAllDay ? "全天" : row.start.shortTime)
                    .font(.footnote.monospacedDigit())
                    .foregroundStyle(.secondary)

                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
        .listRowInsets(EdgeInsets(top: 2, leading: 16, bottom: 2, trailing: 16))
    }
}

// MARK: - 系统日程编辑

/// 查看并修改系统日历日程（标题 / 起止时间），保存写回系统日历。
struct SystemEventEditorView: View {
    @Environment(\.dismiss) private var dismiss

    let row: SystemEventRow
    let onSave: (String, Date, Date) -> Void

    @State private var title = ""
    @State private var start = Date()
    @State private var end = Date()

    var body: some View {
        NavigationStack {
            Form {
                Section("日程") {
                    TextField("标题", text: $title)
                    DatePicker("开始", selection: $start)
                    DatePicker("结束", selection: $end, in: start...)
                }
                Section {
                    LabeledContent("所属日历", value: row.calendarTitle)
                }
            }
            .appPageBackground()
            .navigationTitle("编辑系统日程")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        onSave(title, start, max(end, start.addingTimeInterval(60)))
                        dismiss()
                    }
                    .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .onAppear {
                title = row.title
                start = row.start
                end = row.end
            }
        }
    }
}
