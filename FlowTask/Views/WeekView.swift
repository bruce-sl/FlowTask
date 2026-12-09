import SwiftUI
import SwiftData
import UIKit

// MARK: - 拖拽改期

/// 拖拽改期走系统拖放（`.onDrag` + `.dropDestination`），不再自己接管触摸：
/// 长按卡片弹出系统菜单后，按住卡片（或菜单上的预览）继续移动，
/// 就能把它拖到任意日期格子里；菜单开着的时候拖拽同样成立。

// MARK: - 周视图入口

/// 周视图横向分页：第 100 页是「本周」，前后各 100 周。
/// 页码而不是周偏移 —— 直接交给 `scrollPosition(id:)` 定位，系统负责跟手、惯性、吸附。
private let weekPagingOrigin = 100
private let weekPagingPageCount = 201

struct WeekView: View {
    var body: some View {
        WeekGridView()
    }
}

// MARK: - 两列日期格子周视图（父）

/// 按天分组的缓存。任务没变时返回同一个字典实例，避免翻页过程中
/// SwiftUI 认为「数据变了」而把每一页的格子都重新求值。
final class WeekGroupCache {
    private var signature: Int?
    private var grouped: [String: [TaskItem]] = [:]

    /// 指纹没变就复用上一份字典；变了才重新分组。
    func cached(signature: Int, build: () -> [String: [TaskItem]]) -> [String: [TaskItem]] {
        if self.signature == signature { return grouped }
        self.signature = signature
        let fresh = build()
        grouped = fresh
        return fresh
    }
}

/// 昂贵的数据分组与外观设置留在父视图读取一次；拖拽/落点这类高频状态
/// 下沉到子容器，左右翻周时不会触发全量分组计算。
struct WeekGridView: View {
    @Query private var tasks: [TaskItem]
    @Query(sort: \Anniversary.sortOrder) private var anniversaries: [Anniversary]

    @EnvironmentObject private var taskMenu: TaskMenuCoordinator

    @AppStorage("strikethroughCompleted") private var strikethroughCompleted = true
    @AppStorage("weekStartsOnMonday") private var weekStartsOnMonday = true
    @AppStorage("weekFontSize") private var fontSize = 14.0
    @AppStorage("weekShowTime") private var showTime = true
    @AppStorage("weekShowShadow") private var showShadow = false
    /// 任务标题显示行数：1 = 单行（超长省略），2 = 两行。
    @AppStorage("weekTitleLines") private var titleLines = 2
    @AppStorage("weekPalette") private var paletteRaw = WeekPalette.classic.rawValue

    @State private var weekOffset = 0
    /// 按天分组的缓存（引用类型，换页时不会因为 body 重算而生成新字典）。
    @State private var groupCache = WeekGroupCache()
    /// 分页 ScrollView 当前停在第几页。100 = 本周，前后各 100 周足够用了。
    /// 用「页码」而不是周偏移，是为了直接交给 `scrollPosition(id:)` 定位：
    /// 翻周交给系统 UIScrollView 自己做（跟手、橡皮筋、吸附都是原生的），
    /// 不再用「一次只换一页 + move 转场」那套 —— 那套会先滑出旧页、新页后到，中间留黑边。
    @State private var pageIndex: Int? = weekPagingOrigin
    @State private var showingAnniversaryHome = false
    @State private var showingAnniversaryManager = false
    @State private var showingAppearance = false

    private var palette: WeekPalette { WeekPalette.from(raw: paletteRaw) }

    private var calendar: Calendar {
        var value = Calendar.current
        value.firstWeekday = weekStartsOnMonday ? 2 : 1
        return value
    }

    private func weekStart(for offset: Int) -> Date {
        let base = calendar.date(byAdding: .weekOfYear, value: offset, to: Date()) ?? Date()
        return calendar.dateInterval(of: .weekOfYear, for: base)?.start ?? calendar.startOfDay(for: base)
    }

    private var weekTitle: String {
        // 不要在这里 new DateFormatter：这是 body 里每帧求值的标题，
        // 翻页过程中每帧都构造一个格式化器（内部带 ICU 缓存），是滑动发涩的隐性来源。
        let start = weekStart(for: weekOffset)
        let end = calendar.date(byAdding: .day, value: 6, to: start) ?? start
        return "\(start.chineseShortMonthDay) - \(end.chineseShortMonthDay)"
    }

    /// 一次算好按天分组，避免每个格子重复遍历整个任务数组造成滚动卡顿。
    ///
    /// 这份字典会被传给所有分页：如果每次 body 重算都新建一份，SwiftUI 会认为
    /// 内容变了，于是左右滑动的每一帧都要把每页的 8 个格子重新求值一遍（掉帧来源）。
    /// 所以按「任务指纹」缓存起来 —— 手指滑动时页码变化只影响标题，字典实例保持不变。
    private var groupedTasks: [String: [TaskItem]] {
        let signature = Self.signature(of: tasks)
        return groupCache.cached(signature: signature) { buildGroups() }
    }

    private func buildGroups() -> [String: [TaskItem]] {
        var result: [String: [TaskItem]] = [:]
        // 已删除的（刚勾完回收了「下一次」、同步镜像删除）不能读 `dueDate`，
        // 详见 `DeadModels`；正常情况这本账是空的，走快路径零开销。
        for task in tasks.excludingDead() {
            guard let due = task.dueDate else { continue }
            result[dayKey(due), default: []].append(task)
        }
        for key in Array(result.keys) {
            if var list = result[key] {
                // 这里只按时间排。**完成态不参与**：勾选一条任务不该让整周的
                // 分组缓存（以及后面 201 个分页）全部重建 —— 那是「勾一下卡半秒」的来源。
                // 已完成沉到底部这件事放到格子内部做（见 dayCell）。
                list.sort { ($0.dueDate ?? .distantPast) < ($1.dueDate ?? .distantPast) }
                result[key] = list
            }
        }
        return result
    }

    /// 任务集合的轻量指纹：只算「分组真正依赖的东西」—— 有哪些任务、各自落在哪天。
    ///
    /// 以前把标题、完成状态、优先级、清单色都算了进来，于是勾一下、改个字都要
    /// 重算整个字典并让所有分页失效；而且这份指纹是每帧求值的，任务多时本身就是开销。
    private static func signature(of all: [TaskItem]) -> Int {
        let tasks = all.excludingDead()
        var hasher = Hasher()
        hasher.combine(tasks.count)
        for task in tasks {
            hasher.combine(task.uuid)
            hasher.combine(task.dueDate)
        }
        return hasher.finalize()
    }

    private func dayKey(_ date: Date) -> String {
        String(Int(calendar.startOfDay(for: date).timeIntervalSince1970))
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 8) {
                weekToolbar

                WeekPagingContainer(
                    pageIndex: $pageIndex,
                    pagingOrigin: weekPagingOrigin,
                    pageCount: weekPagingPageCount,
                    weekStartsOnMonday: weekStartsOnMonday,
                    strikethroughCompleted: strikethroughCompleted,
                    fontSize: fontSize,
                    showTime: showTime,
                    showShadow: showShadow,
                    titleLines: titleLines,
                    palette: palette,
                    grouped: groupedTasks,
                    anniversaries: anniversaries,
                    onAnniversaryHome: { showingAnniversaryHome = true },
                    onAnniversaryManager: { showingAnniversaryManager = true }
                )
            }
            .background { AppBackgroundFill() }
            .ignoresSafeArea(.keyboard)
            .toolbar(.hidden, for: .navigationBar)
            .overlay(alignment: .bottomTrailing) {
                QuickTaskLauncher(initialDate: nil)
            }
            .sheet(isPresented: $showingAppearance) { WeekAppearanceSheet() }
            .sheet(isPresented: $showingAnniversaryHome) { AnniversaryHomeView() }
            .sheet(isPresented: $showingAnniversaryManager) { AnniversaryManagementView() }
        }
        // 翻周成功只震动一次：页面停稳 / 页码变化时各触发一次，数值变化才震。
        .sensoryFeedback(.impact(weight: .light), trigger: weekOffset)
        .onChange(of: pageIndex) { newValue in
            // pageIndex 在飞页途中可能短暂为 nil（更新到一半），这里只在拿到确定页码时才改标题，
            // 否则标题会先跳回「本周」再跳回来。
            guard let newValue else { return }
            let offset = newValue - weekPagingOrigin
            if offset != weekOffset { weekOffset = offset }
        }
        .onAppear {
            // 第一次进入时把页码对齐到「本周」，避免从最后一页的旧状态启动。
            if pageIndex == nil { pageIndex = weekPagingOrigin }
        }
    }

    /// 顶部左右箭头：让 ScrollView 自己滚一页（有原生回弹），不再重建整页。
    /// 用 `weekOffset` 而不是 `pageIndex` 做基准 —— 连点时不会因为页码绑定还没回写而丢失次数。
    private func flipPage(_ delta: Int) {
        let target = min(max(weekOffset + delta, -weekPagingOrigin), weekPagingPageCount - 1 - weekPagingOrigin)
        guard target != weekOffset else { return }
        weekOffset = target
        withAnimation(.snappy(duration: 0.32)) { pageIndex = target + weekPagingOrigin }
    }

    /// 左上角只显示「月份 + 年份」，例如 12月 2026。
    private var monthYearTitle: String {
        weekStart(for: weekOffset).chineseMonthYear
    }

    private var weekToolbar: some View {
        HStack(spacing: 10) {
            Button { flipPage(-1) } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 15, weight: .semibold))
            }
            Text(monthYearTitle)
                .font(.system(size: 20, weight: .semibold))
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
            Button { flipPage(1) } label: {
                Image(systemName: "chevron.right")
                    .font(.system(size: 15, weight: .semibold))
            }
            Spacer(minLength: 6)
            Button {
                showingAppearance = true
            } label: {
                Image(systemName: "textformat.size")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(palette.accent)
            }
            .accessibilityLabel("周视图外观")
            Button("今天") {
                let distance = abs(weekOffset)
                guard distance != 0 else { return }
                weekOffset = 0
                // 只有一两周时才做滚动动画；离得远直接定位，否则会「唰」地划过一大片。
                if distance <= 2 {
                    withAnimation(.snappy(duration: 0.32)) { pageIndex = weekPagingOrigin }
                } else {
                    pageIndex = weekPagingOrigin
                }
            }
            .font(.system(size: 15, weight: .bold))
            .foregroundStyle(.white)
            .padding(.horizontal, 13)
            .padding(.vertical, 5)
            .background(palette.accent, in: Capsule())
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
    }
}

// MARK: - 分页容器（原生横向分页）

/// 横向分页交给系统 `ScrollView`：
/// - **跟手**：手指拖着走多少就是多少，相邻两周从两边一起进来（旧实现是「旧页先滑走、新页后滑入」，
///   中途会露出空白 / 黑边，看起来像卡了一下）；
/// - **吸附与惯性**：`.scrollTargetBehavior(.paging)` 用的是 UIScrollView 自己的分页曲线，
///   高速甩动、慢速拖拽、橡皮筋回弹都是系统手感；
/// - **不重建**：翻页只是一次平移，`WeekGridPage` 的 8 个格子（含格内 ScrollView）
///   只在数据变化时才重新求值，拖动过程中不会每帧重建整棵视图树 —— 这是之前掉帧的主因。
/// - 用 `LazyHStack` 放 201 页，只有可视区附近的两三页会真正构建。
private struct WeekPagingContainer: View {
    @EnvironmentObject private var taskMenu: TaskMenuCoordinator

    @Binding var pageIndex: Int?
    let pagingOrigin: Int
    let pageCount: Int
    let weekStartsOnMonday: Bool
    let strikethroughCompleted: Bool
    let fontSize: CGFloat
    let showTime: Bool
    let showShadow: Bool
    let titleLines: Int
    let palette: WeekPalette
    let grouped: [String: [TaskItem]]
    let anniversaries: [Anniversary]
    let onAnniversaryHome: () -> Void
    let onAnniversaryManager: () -> Void

    /// 快捷菜单开着时不要跟着手指跑（菜单里的操作还在进行）。
    private var swipeDisabled: Bool { taskMenu.menuTask != nil }

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let height = proxy.size.height
            // 4 行严格等分可用高度。
            //
            // 这里刻意不再夹 `min(190, ...)`：夹了之后 4×190 = 760 可能大于容器实际高度，
            // 而分页里的页面是按「分页容器给出的高度」算的，两者一旦不一致，
            // 页面内容就会在分页容器里被垂直居中 —— 表现就是最上面一行（含「周一 / 周二」
            // 日期头）被顶出可视区、被裁掉半截。等分之后行高总和恒等于容器高度，不会溢出。
            let cell = height / 4
            ScrollViewReader { scrollProxy in
                ScrollView(.horizontal) {
                    LazyHStack(spacing: 0) {
                        ForEach(0..<pageCount, id: \.self) { index in
                            WeekGridPage(
                                weekOffset: index - pagingOrigin,
                                weekStartsOnMonday: weekStartsOnMonday,
                                strikethroughCompleted: strikethroughCompleted,
                                fontSize: fontSize,
                                showTime: showTime,
                                showShadow: showShadow,
                                titleLines: titleLines,
                                palette: palette,
                                cellHeight: cell,
                                grouped: grouped,
                                anniversaries: anniversaries,
                                onAnniversaryHome: onAnniversaryHome,
                                onAnniversaryManager: onAnniversaryManager
                            )
                            // 页面尺寸直接用外层 GeometryReader 量到的可视区，
                            // 不再用 `.containerRelativeFrame(.vertical)`：横向分页里它的
                            // 纵向容器高度和 ScrollView 实际可视高度并不总是相等，
                            // 页面比视口高一截时内容会被居中，顶部那行就被裁掉了。
                            .frame(width: width, height: height, alignment: .topLeading)
                            // 显式 id：`ScrollViewReader.scrollTo` 与 `scrollPosition` 都按它定位。
                            .id(index)
                        }
                    }
                    .scrollTargetLayout()
                }
                .scrollIndicators(.hidden)
                .scrollTargetBehavior(.paging)
                // 停稳后把页码写回绑定；顶部标题、震动都由它驱动。
                .scrollPosition(id: $pageIndex, anchor: .center)
                .scrollDisabled(swipeDisabled)
                .onAppear {
                    // 兜底定位：万一首帧没按 scrollPosition 的初值落位，
                    // 这里无动画补一次（已经在对的位置时等于什么都不做）。
                    if let index = pageIndex {
                        scrollProxy.scrollTo(index, anchor: .center)
                    }
                }
            }
        }
        .clipped()
    }
}

// MARK: - 单周格子页

struct WeekGridPage: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.modelContext) private var context
    @EnvironmentObject private var notificationService: NotificationService
    @EnvironmentObject private var taskMenu: TaskMenuCoordinator

    let weekOffset: Int
    let weekStartsOnMonday: Bool
    let strikethroughCompleted: Bool
    let fontSize: CGFloat
    let showTime: Bool
    let showShadow: Bool
    let titleLines: Int
    let palette: WeekPalette
    let cellHeight: CGFloat
    let grouped: [String: [TaskItem]]
    let anniversaries: [Anniversary]
    let onAnniversaryHome: () -> Void
    let onAnniversaryManager: () -> Void

    /// 系统拖放时被手指悬停的落点格子（高亮用）。放下 / 离开后清空。
    @State private var dropTargetKey: String?
    /// 上一次触发过震动的格子。初始值是任务原来的日期：拖回原格子不震，
    /// 一次拖动里每个格子只在「刚进入」时震一下，来回划过也不会连续重震。
    @State private var hapticKey: String?
    /// 跨格子的触感触发器：计数器一变，`.sensoryFeedback` 就响一下。
    /// 交给系统管理 Taptic Engine，不要自己持有 generator ——
    /// 手动 prepare 的 generator 会抢占引擎，把落手那一下的震动挤掉。
    @State private var dropHapticTick = 0
    /// 松手改期成功的触感触发器（比跨格子重一档，用来区分「进格子」和「改好了」）。
    @State private var dropCommitTick = 0
    /// 页面底色：格子铺 base，纪念日格稍微抬一档，和参考图的层次一致。
    @AppStorage(AppBackground.storageKey) private var backgroundRaw = ""

    private var bg: AppBackground { AppBackground.resolved(raw: backgroundRaw, scheme: colorScheme) }

    private var calendar: Calendar {
        var value = Calendar.current
        value.firstWeekday = weekStartsOnMonday ? 2 : 1
        return value
    }

    private var weekStart: Date {
        let base = calendar.date(byAdding: .weekOfYear, value: weekOffset, to: Date()) ?? Date()
        return calendar.dateInterval(of: .weekOfYear, for: base)?.start ?? calendar.startOfDay(for: base)
    }

    private var weekEnd: Date {
        calendar.date(byAdding: .day, value: 6, to: weekStart) ?? weekStart
    }

    private var days: [Date] {
        (0..<7).compactMap { calendar.date(byAdding: .day, value: $0, to: weekStart) }
    }

    private func dayKey(_ date: Date) -> String {
        String(Int(calendar.startOfDay(for: date).timeIntervalSince1970))
    }

    private struct AnniversaryEntry: Identifiable {
        let item: Anniversary
        let date: Date
        var id: UUID { item.uuid }
    }

    private var anniversaryEntries: [AnniversaryEntry] {
        let range = weekStart...weekEnd
        // 永远显示**全部**纪念日，落在这一周的那几条排最前面。
        //
        // 以前是「本周只要有一条命中，就只显示这一条」：滑到某周刚好撞上一条生日，
        // 另外两条立刻消失，看起来就是「这一周少了两个纪念日」（录屏里 3 条变 1 条）。
        // 现在本周命中的排在前面，其余按「相对这一周的下一次发生」接着排，条数恒定。
        var inWeek: [AnniversaryEntry] = []
        var others: [AnniversaryEntry] = []
        for item in anniversaries {
            if let date = item.occurrence(in: range) {
                inWeek.append(AnniversaryEntry(item: item, date: date))
            } else {
                others.append(AnniversaryEntry(item: item, date: item.nextOccurrence(from: weekStart)))
            }
        }
        inWeek.sort { $0.date < $1.date }
        others.sort { $0.date < $1.date }
        return inWeek + others
    }

    /// 和模型里的 `countdownText(from:)` 是同一套文案，但直接吃这里已经算好的发生日，
    /// 不再为每一行重新跑一遍 `nextOccurrence`（农历纪念日一次要扫一整年）。
    private func countdownText(for entry: AnniversaryEntry, anchor: Date) -> String {
        let cal = Calendar.current
        let days = cal.dateComponents(
            [.day],
            from: cal.startOfDay(for: anchor),
            to: cal.startOfDay(for: entry.date)
        ).day ?? 0
        if entry.item.isElapsedCounting(from: anchor) {
            let elapsed = max(0, -days)
            return elapsed == 0 ? "今天" : "已经 \(elapsed) 天"
        }
        return days == 0 ? "今天" : "还有 \(days) 天"
    }

    var body: some View {
        // 不再往页面里塞 `.ignoresSafeArea(.keyboard)`：页面已经是固定尺寸，
        // 内部再忽略安全区会把内容撑出框、被分页容器居中，顶部一天就露不全。
        // 键盘避让由 RootView / 外层几何布局统一处理。
        gridContent
    }

    /// 4 行 × 2 列固定高度卡片，卡片之间留 6pt 间距（参考图的深灰圆角卡片布局）。
    private var gridContent: some View {
        VStack(spacing: 0) {
            // 首行上方不画线：周一格与「本周纪念日」格顶部保持干净。
            gridRow(cellHeight, topLine: false, cell(at: -1), cell(at: 0))
            gridRow(cellHeight, topLine: true, cell(at: 1), cell(at: 2))
            gridRow(cellHeight, topLine: true, cell(at: 3), cell(at: 4))
            gridRow(cellHeight, topLine: true, cell(at: 5), cell(at: 6))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        // 切周时只让整页做水平位移：格子内部任务行不参与这个隐式动画，
        // 否则新页的 LazyVStack 会把任务从下方滑入，看起来像「任务向上刷新」。
        .animation(nil, value: weekOffset)
        // 拖放触感：和格子底色高亮同一帧发生。两条独立通道 —— 进入新格子是清晰的轻震，
        // 松手改期成功再重一档。都由系统驱动，跟随「触感反馈」总开关。
        .sensoryFeedback(.impact(weight: .light), trigger: dropHapticTick) { _, _ in
            SoundLibrary.shared.hapticsEnabled
        }
        .sensoryFeedback(.impact(weight: .medium), trigger: dropCommitTick) { _, _ in
            SoundLibrary.shared.hapticsEnabled
        }
    }

    /// 深灰色但更淡：低对比细线，不抢任务内容。
    /// 深色下直接用主题的分割线色（参考图是 #333），比「深灰叠透明度」更干净。
    private var hairlineColor: Color {
        colorScheme == .dark ? bg.hairline : Color(uiColor: .darkGray).opacity(0.22)
    }

    private func gridRow<L: View, R: View>(
        _ height: CGFloat, topLine: Bool, _ left: L, _ right: R
    ) -> some View {
        HStack(spacing: 0) {
            left
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                // 左列格子左侧贴屏幕边缘，不需要竖线。
                .gridCellHairlines(top: topLine, leading: false, color: hairlineColor)
            right
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .gridCellHairlines(top: topLine, leading: true, color: hairlineColor)
        }
        .frame(height: height)
    }

    @ViewBuilder
    private func cell(at index: Int) -> some View {
        if index < 0 {
            anniversarySummaryCell(height: cellHeight)
        } else if days.indices.contains(index) {
            dayCell(days[index], height: cellHeight, items: grouped[dayKey(days[index])] ?? [])
        } else {
            Color.clear.frame(height: cellHeight)
        }
    }

    // MARK: - 拖放改期

    /// 拖拽载荷是任务 UUID 字符串：拖拽期间不持有 SwiftData 对象，跨页面也安全。
    private func draggedTask(withUUIDString raw: String) -> TaskItem? {
        guard let uuid = UUID(uuidString: raw) else { return nil }
        for list in grouped.values {
            if let match = list.first(where: { $0.uuid == uuid }) { return match }
        }
        return nil
    }

    /// 松手落到某一天：只改 dueDate。grouped 由 dueDate 派生，
    /// 所以写日期就等于把任务从原格子移除、插进目标格子。
    private func dropTasks(_ ids: [String], on day: Date) -> Bool {
        defer {
            dropTargetKey = nil
            hapticKey = nil
        }
        guard let raw = ids.first, let task = draggedTask(withUUIDString: raw) else { return false }
        // 落在原来的日子：什么都不用改。
        if let due = task.dueDate, calendar.isDate(due, inSameDayAs: day) { return true }
        TaskActions.move(
            task, to: day,
            context: context,
            notificationService: notificationService,
            calendar: calendar
        )
        // 改期成功：走和跨格子同一条系统触感通道，避免两个 generator 抢 Taptic Engine。
        dropCommitTick &+= 1
        return true
    }

    // MARK: - 格子

    private func anniversarySummaryCell(height: CGFloat) -> some View {
        // 一次算好：`anniversaryEntries` 要给每个纪念日算「这一周里的下次发生」，
        // 农历的还要逐日扫一整年。它在格子里被引用三处（判空、取前五条、文案），
        // 每引用一次就重算一遍 —— 翻一周就是三倍的农历换算，正是切周发涩的来源。
        let entries = anniversaryEntries
        let now = Date()

        return Button {
            onAnniversaryHome()
        } label: {
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Label {
                        Text("本周纪念日")
                    } icon: {
                        RWMarkIcon(size: 15)
                    }
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.orange)
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                VStack(alignment: .leading, spacing: 0) {
                    VStack(alignment: .leading, spacing: 6) {
                        if entries.isEmpty {
                            Text("暂无安排")
                                .font(.system(size: 13))
                                .foregroundStyle(.secondary)
                            Text("轻点进入纪念日页面添加")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        } else {
                            ForEach(Array(entries.prefix(5))) { entry in
                                HStack(spacing: 6) {
                                    Circle()
                                        .fill(Color(hex: entry.item.colorHex))
                                        .frame(width: 6, height: 6)
                                    Text(entry.item.title)
                                        .font(.system(size: 13))
                                        .lineLimit(1)
                                    Spacer(minLength: 0)
                                    Text(countdownText(for: entry, anchor: now))
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(Color(hex: entry.item.colorHex))
                                }
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Spacer(minLength: 0)
                }
                .clipped()
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .frame(height: height)
            // 这里刻意不铺底色：以前铺的是不透明的 `bg.base`，把页面底图（自定义照片 /
            // 内置图案）整块盖住了 —— 看起来就是「周视图里底图失效」。
            // 页面底色由外层 AppBackgroundFill 统一提供，格子保持透明即可。
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button {
                onAnniversaryHome()
            } label: {
                Label("打开纪念日页面", image: "RWMark")
            }
            Button {
                onAnniversaryManager()
            } label: {
                Label("管理纪念日", systemImage: "slider.horizontal.3")
            }
        }
    }

    private func dayCell(_ day: Date, height: CGFloat, items: [TaskItem]) -> some View {
        let isToday = calendar.isDateInToday(day)
        let weekday = calendar.component(.weekday, from: day)
        let key = dayKey(day)
        let isDropTarget = dropTargetKey == key
        let rows = ordered(items)

        // 参考图是细线表格：格子本身不再铺底色，直接透出页面底色 / 底图。
        // （以前这里铺的是不透明 `bg.base`，把底图整块盖住，浅色外观下还留下一片深色块。）
        return VStack(alignment: .leading, spacing: 3) {
            // 固定标题区：高度写死，格内滚动永远不会把标题顶走。
            HStack(spacing: 4) {
                // 参考图：今日标题是白底深字的小胶囊，其它日期是普通文字。
                // 日期标题固定字号，不随「任务字体大小」设置变化。
                Text("\(weekdaySymbol(weekday)) \(calendar.component(.day, from: day))")
                    .font(.system(size: 16, weight: .bold))
                    // 胶囊底用的是 `.label`（深色下白、浅色下黑），字色必须取反：
                    // 固定用 bg.base 的话，浅色外观下会变成「深灰字压黑底」，完全看不见。
                    .foregroundStyle(isToday ? Color(uiColor: .systemBackground) : .primary)
                    .lineLimit(1)
                    .padding(.horizontal, isToday ? 8 : 0)
                    .padding(.vertical, isToday ? 2 : 0)
                    .background(
                        isToday ? Color(uiColor: .label) : Color.clear,
                        in: Capsule()
                    )
                Spacer(minLength: 0)
            }
            .frame(height: 26)

            // 任务区：用 GeometryReader 把 ScrollView 的高度严格锁成「卡片高度 - 标题 - 内边距」。
            // 内容再多也只在这个矩形里滚，绝不会把卡片无限撑高或推动相邻格子。
            GeometryReader { area in
                ScrollView(.vertical, showsIndicators: false) {
                    LazyVStack(alignment: .leading, spacing: 3) {
                        ForEach(rows) { task in
                            taskChip(task)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                    .padding(.bottom, 3)
                }
                .scrollContentBackground(.hidden)
                .frame(width: area.size.width, height: max(0, area.size.height))
                .clipped()
                // 切周瞬间任务行直接就位，不做插入动画（否则看起来是向上刷新）。
                .animation(nil, value: weekOffset)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .frame(height: height)
        // 不再铺 `cardBackground`：格子保持透明，底图 / 底色才能透上来。
        .overlay {
            if isDropTarget {
                Rectangle().fill(palette.accent.opacity(0.14))
            }
        }
        .clipped()
        // 系统拖放落点：手指悬停即高亮整格，松手把任务改到这一天。
        .dropDestination(for: String.self) { ids, _ in
            dropTasks(ids, on: day)
        } isTargeted: { targeted in
            if targeted {
                if dropTargetKey != key {
                    dropTargetKey = key
                    // 与格子底色高亮同一时刻触发：只在「进入了一个新格子」时震一下，
                    // 拖回任务原来的日子不震（那等于没改期）。
                    if hapticKey != key {
                        hapticKey = key
                        dropHapticTick &+= 1
                    }
                }
            } else if dropTargetKey == key {
                dropTargetKey = nil
            }
        }
    }

    /// 格子内部的顺序：未完成按时间排在前，已完成沉到底部。
    ///
    /// 放在格子内（而不是分组缓存里）是刻意的：勾选一条任务时只有这一个格子需要重排，
    /// 整周的分组字典与 201 页分页的缓存都原样保留 —— 这是这次卡顿优化的关键。
    private func ordered(_ items: [TaskItem]) -> [TaskItem] {
        items.sorted { lhs, rhs in
            if lhs.isCompleted != rhs.isCompleted { return !lhs.isCompleted }
            return (lhs.dueDate ?? .distantPast) < (rhs.dueDate ?? .distantPast)
        }
    }

    private func taskChip(_ task: TaskItem) -> some View {
        WeekTaskChip(
            task: task,
            color: palette.color(for: task) ?? taskColor(task),
            fontSize: fontSize,
            showTime: showTime,
            showShadow: showShadow,
            strikethroughCompleted: strikethroughCompleted,
            titleLines: titleLines,
            onTap: { point in
                // 左侧圆圈是完成开关，其余区域进详情。
                if point.x <= 26 {
                    // 带动画：完成后卡片会滑到格子底部。
                    // 用较短的 spring：完成态重排只涉及这一个格子的几行，
                    // 收得越快，动画期间需要重绘的帧数越少。
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.9)) {
                        TaskActions.toggleCompletion(
                            task,
                            context: context,
                            notificationService: notificationService
                        )
                    }
                } else {
                    taskMenu.edit(task)
                }
            },
            onEdit: {
                taskMenu.edit(task)
            },
            onDragBegin: {
                beginDrag(of: task)
            }
        )
    }

    /// 拖拽开始：把任务原来的日子当作「上次震过的格子」基准，
    /// 这样手指抬起一进入其它格子就能立刻收到第一次触感，拖回原格则不震。
    private func beginDrag(of task: TaskItem) {
        // 只记「任务原来的日子」，落点高亮仍交给系统回调管理，
        // 这里不要清 dropTargetKey，否则源格子会闪一下。
        hapticKey = task.dueDate.map { dayKey($0) }
    }

    private func taskColor(_ task: TaskItem) -> Color {
        if let hex = task.sourceColorHex, !hex.isEmpty { return Color(hex: hex) }
        if let list = task.list { return Color(hex: list.colorHex) }
        return task.priority == .high ? .red : palette.accent
    }

    private func weekdaySymbol(_ weekday: Int) -> String {
        let symbols = ["周日", "周一", "周二", "周三", "周四", "周五", "周六"]
        let index = weekday - 1
        return (0..<7).contains(index) ? symbols[index] : ""
    }
}

// MARK: - 任务卡片（点按进详情 / 长按弹菜单 / 拖到别的日期格改期）

/// 全部交给系统手势，不再自己写 UIKit 触摸桥接：
/// - 轻点：左侧圆圈切完成，其余进详情；
/// - 长按：系统原生 `.contextMenu`；
/// - 拖拽：`.onDrag` + 格子的 `.dropDestination`。菜单弹出后按住卡片（或菜单上的预览）
///   继续移动就能直接拖到别的日期格 —— 长按、拖拽、滚动三者互不抢触摸。
private struct WeekTaskChip: View {
    let task: TaskItem
    let color: Color
    let fontSize: CGFloat
    let showTime: Bool
    let showShadow: Bool
    let strikethroughCompleted: Bool
    /// 任务标题最多显示几行（1 / 2，由「周视图外观」里的开关控制）。
    let titleLines: Int
    /// 轻点位置（卡片本地坐标）：左侧是完成开关，其余进详情。
    let onTap: (CGPoint) -> Void
    let onEdit: () -> Void
    /// 拖拽会话开始（长按抬起被系统升级成拖拽时）会回调一次。
    let onDragBegin: () -> Void

    var body: some View {
        chipBody
            .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .onTapGesture(coordinateSpace: .local) { location in
                onTap(location)
            }
            // 拖拽源：载荷只用 uuid 字符串。长按抬起卡片后按住不放继续移动，
            // 系统会把这次长按直接升级成拖拽，松手落到哪个格子就改到哪一天。
            .onDrag {
                onDragBegin()
                return NSItemProvider(object: task.uuid.uuidString as NSString)
            }
            // 长按菜单：系统原生样式与动画。放在 .onDrag 之后，
            // 长按优先弹菜单，菜单上的预览依然可以继续拖出去。
            .contextMenu {
                TaskSystemMenuItems(task: task, onEdit: onEdit)
            }
    }

    private var chipBody: some View {
        HStack(alignment: .firstTextBaseline, spacing: 2) {
            statusIcon
                .frame(width: 20)

            titleArea
        }
        .padding(.horizontal, 5)
        .padding(.vertical, 2)
        .background(color.opacity(task.isCompleted ? 0.08 : 0.20), in: RoundedRectangle(cornerRadius: 6))
        // 阴影现在明显可见：开关打开时颜色更深、半径更大。
        .shadow(
            color: showShadow ? Color.black.opacity(0.34) : Color.clear,
            radius: showShadow ? 7 : 0,
            y: showShadow ? 2 : 0
        )
    }

    /// 左侧状态圈：未完成是清单色的空心圆，完成后换成「同一个颜色压暗一档」的实心圆。
    ///
    /// 以前完成态固定用系统绿：一屏里有两三个清单时，勾完就分不清哪个任务属于哪个清单了，
    /// 而且纯绿在深色底上亮得很跳。现在把清单色压到 62% 亮度，色相不变 ——
    /// 既保留了「这是哪个清单」的信息，视觉权重又自动降一档，和已完成该有的存在感一致。
    @ViewBuilder
    private var statusIcon: some View {
        if task.isCompleted {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 13))
                // 调色板模式：勾是对勾色，圆是清单色 —— 这样对勾能保住对比度，
                // 圆又能单独压暗，不用整块一起变灰。
                .symbolRenderingMode(.palette)
                .foregroundStyle(
                    Color.white.opacity(0.92),
                    color.dimmed(brightness: 0.62)
                )
        } else {
            Image(systemName: "circle")
                .font(.system(size: 13))
                .foregroundStyle(color)
        }
    }


    private var titleArea: some View {
        // 时间与标题紧贴在同一基线上：时间加粗放大一号后，间距收到 2pt 才不会显松。
        HStack(alignment: .firstTextBaseline, spacing: 2) {
            // 重复任务打一个循环符号：周视图里不加标记的话，
            // 「每天 9:00」和「就今天 9:00」长得一模一样，一眼分不出哪条会一直在。
            // 用 `Text(Image:)` 而不是 `Image`：它像文字一样参与基线对齐，不会把行高撑歪。
            if task.recurrence != nil {
                Text(Image(systemName: "repeat"))
                    .font(.system(size: 8.5, weight: .semibold))
                    .foregroundStyle(task.isCompleted ? Color.secondary.opacity(0.5) : Color.secondary)
                    .fixedSize()
                    .accessibilityLabel("重复")
            }
            if showTime, let due = task.dueDate {
                Text(due.timeLabel)
                    .font(.system(size: 12, weight: .bold).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .fixedSize()
            }
            Text(task.title)
                .font(.system(size: fontSize, weight: .medium))
                .lineLimit(max(1, min(2, titleLines)))
                // 两行模式在录屏里第二行只露出上半截：标题被兄弟视图（时间、状态圈）
                // 按第一行基线挤掉了下半行的高度。给它「竖向取理想高度」，
                // 卡片就按真实行数长高，两行完整显示。
                .fixedSize(horizontal: false, vertical: true)
                .strikethrough(task.isCompleted && strikethroughCompleted, color: .secondary)
                .foregroundStyle(task.isCompleted ? .secondary : .primary)
                .layoutPriority(1)
            Spacer(minLength: 0)
            if task.isUrgent {
                Image(systemName: "bolt.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(.red)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

}

// MARK: - 细分割线

private extension View {
    /// 1pt 灰色分割线；首行可去掉上方横线，左列可去掉左侧竖线。
    func gridCellHairlines(top: Bool, leading: Bool, color: Color) -> some View {
        self
            .overlay(alignment: .top) {
                if top {
                    Rectangle()
                        .fill(color)
                        .frame(height: 1)
                }
            }
            .overlay(alignment: .leading) {
                if leading {
                    Rectangle()
                        .fill(color)
                        .frame(width: 1)
                }
            }
    }
}

