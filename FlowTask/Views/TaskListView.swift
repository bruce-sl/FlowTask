import SwiftUI
import SwiftData

struct TaskListView: View {
    @Environment(\.modelContext) private var context
    @EnvironmentObject private var notificationService: NotificationService
    @EnvironmentObject private var taskMenu: TaskMenuCoordinator
    /// 多选时让 RootView 收起底部模块栏，批量操作栏接管它的位置。
    @EnvironmentObject private var batchSelection: BatchSelectionCoordinator
    @Query(sort: \TaskItem.sortOrder) private var tasks: [TaskItem]
    @Query(sort: \TaskList.sortOrder) private var lists: [TaskList]

    let filter: TaskFilter

    @State private var overdueExpanded = true
    @State private var normalExpanded = true

    // MARK: 双指下拉多选

    @State private var isSelecting = false
    @State private var selectedIDs: Set<UUID> = []
    /// 每一行在全局坐标里的 frame，手势用它判断手指压在哪一行。
    ///
    /// 存在一个普通 class 里而不是 @State：这份数据只在双指按下的瞬间被读一次，
    /// 写它不需要让 SwiftUI 重算任何东西。用 @State 的话，滚动时每帧一次状态更新，
    /// 整张列表都会重新求值（这正是「滑起来一顿一顿」的来源）。
    private final class RowFrames {
        var frames: [UUID: CGRect] = [:]
    }
    @State private var rowFrames = RowFrames()
    /// 手势起点所在的行索引；手指上下移动时以它为锚点扩选 / 缩选。
    @State private var pullAnchor: Int?
    /// 手势开始前已经选中的任务：手势只做「加选」，不会把之前的选择清掉。
    @State private var pullBase: Set<UUID> = []
    @State private var pullStartPoint: CGPoint?
    /// 开始双指下拉那一刻的行顺序快照。
    ///
    /// 拖动过程中手指每移动一次都要把区间内的行算成选中，如果每次都重新分组排序，
    /// 拖一秒就是几十次全量 O(n log n) —— 多选手势因此一顿一顿的。
    /// 行顺序在整个手势期间不会变，按下时取一次就够。
    @State private var pullRows: [TaskItem] = []
    @State private var pullIsHorizontal = false
    @State private var isOnScreen = false

    // MARK: 批量操作面板

    @State private var showingDateSheet = false
    @State private var showingListSheet = false
    @State private var showingTagSheet = false
    @State private var showingDeleteConfirm = false

    /// 一屏数据只算一次。
    ///
    /// 以前 `visibleTasks` / `overdueTasks` / `normalTasks` / `visibleRows` 全是计算属性，
    /// 而 `body` 里它们被引用七八次（`isEmpty` 一次、`ForEach` 一次、`count` 再一次…），
    /// 每一次都是「全量 filter + sort」。任务一多，随便一次重绘（勾选、切筛选、滚动时
    /// 状态抖动）就要在主线程上跑七八遍 O(n log n) —— 整页因此发涩、点击像慢半拍。
    /// 现在一次遍历分出两组、只排一次序，`body` 拿到的是一份现成快照。
    private struct RowData {
        let visible: [TaskItem]
        let overdue: [TaskItem]
        let normal: [TaskItem]
        /// 和 List 的渲染顺序完全一致：手势算出来的区间才能和眼睛看到的一致。
        let rows: [TaskItem]
    }

    private var rowData: RowData {
        let visible = filter.apply(to: tasks)
        var overdue: [TaskItem] = []
        var normal: [TaskItem] = []
        overdue.reserveCapacity(8)
        normal.reserveCapacity(visible.count)
        for task in visible {
            if task.isOverdue { overdue.append(task) } else { normal.append(task) }
        }
        overdue.sort { ($0.dueDate ?? .distantPast) < ($1.dueDate ?? .distantPast) }
        var rows: [TaskItem] = []
        rows.reserveCapacity(overdue.count + normal.count)
        if overdueExpanded { rows += overdue }
        if normalExpanded { rows += normal }
        return RowData(visible: visible, overdue: overdue, normal: normal, rows: rows)
    }

    private var selectedTasks: [TaskItem] {
        let ids = selectedIDs
        return rowData.rows.filter { ids.contains($0.uuid) }
    }

    var body: some View {
        // 每帧只分组一次：下面这些修饰符任意一个变化都会让 body 重算，
        // 若每次都重新 group + sort，勾选一条任务的代价就是整页重排。
        let data = rowData

        return Group {
            if data.visible.isEmpty {
                ContentUnavailableView {
                    Label("暂无任务", systemImage: filter.systemImage)
                } description: {
                    Text("点击右下角的加号添加一条任务")
                }
            } else {
                taskList(data)
            }
        }
        .navigationTitle(isSelecting ? "已选择 \(selectedIDs.count) 项" : filter.title)
        .navigationBarTitleDisplayMode(isSelecting ? .inline : .large)
        // 多选时左边已经有「退出多选」的 X；系统返回箭头再留着会挤成两个圆钮，
        // 录屏里就是「两个按钮叠在一起」。多选期间把返回箭头藏掉。
        .navigationBarBackButtonHidden(isSelecting)
        // 多选时收起系统底部模块栏：批量操作栏会顶上它的位置，
        // 不会再出现「模块栏 + 操作栏」上下叠两层的情况。
        .toolbar(isSelecting ? .hidden : .visible, for: .tabBar)
        .toolbar {
            if isSelecting {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        exitSelection()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 15, weight: .semibold))
                    }
                    .accessibilityLabel("退出多选")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        exitSelection()
                    } label: {
                        Image(systemName: "checkmark")
                            .font(.system(size: 16, weight: .semibold))
                    }
                    .tint(.accentColor)
                    .accessibilityLabel("完成")
                }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if isSelecting {
                batchBar
            }
        }
        .overlay {
            deleteConfirmLayer
        }
        // 手势识别器挂在 window 上，这一层只是为了拿到 window，本身不接收触摸。
        .background {
            TwoFingerPullReader(
                isActive: isOnScreen
                    && !showingDateSheet && !showingListSheet
                    && !showingTagSheet && !showingDeleteConfirm,
                onBegan: beginPull,
                onChanged: changePull,
                onEnded: endPull
            )
            .allowsHitTesting(false)
        }
        .sheet(isPresented: $showingDateSheet) {
            BatchTaskDateSheet(count: selectedIDs.count) { date in
                batchSetDate(date)
            }
        }
        .sheet(isPresented: $showingListSheet) {
            BatchTaskListSheet(count: selectedIDs.count) { name, hex, identifier in
                batchMove(to: name, colorHex: hex, identifier: identifier)
            }
        }
        .sheet(isPresented: $showingTagSheet) {
            BatchTaskTagSheet(count: selectedIDs.count) { tag in
                batchAddTag(tag)
            }
        }
        .onChange(of: isSelecting) { active in
            batchSelection.setActive(active)
        }
        .onAppear {
            isOnScreen = true
        }
        .onDisappear {
            // 切到别的页面时不要留下「已选择 N 项」的状态，也别让手势继续挂在 window 上。
            isOnScreen = false
            batchSelection.setActive(false)
            if isSelecting { exitSelection() }
        }
    }

    // MARK: - 列表

    private func taskList(_ data: RowData) -> some View {
        List {
            if !data.overdue.isEmpty {
                Section {
                    if overdueExpanded {
                        ForEach(data.overdue) { task in taskRow(task) }
                    }
                } header: {
                    sectionHeader(
                        title: "已逾期",
                        count: data.overdue.count,
                        icon: "clock.badge.exclamationmark",
                        tint: .red,
                        expanded: overdueExpanded,
                        highlight: true
                    ) {
                        withAnimation(.easeInOut(duration: 0.2)) { overdueExpanded.toggle() }
                    }
                }
            }

            Section {
                if normalExpanded {
                    ForEach(data.normal) { task in taskRow(task) }
                }
            } header: {
                sectionHeader(
                    title: "任务",
                    count: data.normal.count,
                    icon: "checklist",
                    tint: .secondary,
                    expanded: normalExpanded
                ) {
                    withAnimation(.easeInOut(duration: 0.2)) { normalExpanded.toggle() }
                }
            }
        }
        .appPageBackground()
        // 参考滴答清单：无卡片、无多余分隔线的纯列表行。
        .listStyle(.plain)
        // 双指下滑选中一行时轻震一下，和选区变化同步。
        .sensoryFeedback(.selection, trigger: selectedIDs.count) { _, _ in
            isSelecting && SoundLibrary.shared.hapticsEnabled
        }
    }

    private func sectionHeader(
        title: String,
        count: Int,
        icon: String,
        tint: Color,
        expanded: Bool,
        highlight: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 7) {
                Image(systemName: icon)
                    .font(.caption)
                    .foregroundStyle(tint)
                Image(systemName: expanded ? "chevron.down" : "chevron.right")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.secondary)
                Text("\(title) · \(count)")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(highlight ? Color.red : Color.primary)
                Spacer()
                Text(expanded ? "收起" : "展开")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .textCase(nil)
        .padding(.vertical, 2)
    }

    @ViewBuilder
    private func taskRow(_ task: TaskItem) -> some View {
        let isPicked = selectedIDs.contains(task.uuid)

        TaskRowView(
            task: task,
            onToggle: {
                withAnimation {
                    TaskActions.toggleCompletion(
                        task,
                        context: context,
                        notificationService: notificationService
                    )
                }
            },
            onFlag: {
                TaskActions.toggleFlag(task, context: context)
            },
            selectMode: isSelecting,
            isSelected: isPicked,
            onSelectToggle: { toggleSelection(task) }
        )
        .background {
            // 行的位置只写进一个普通对象（`RowFrames`），**不进 SwiftUI 状态**。
            //
            // 以前这里是 `preference` + `onPreferenceChange` 写 @State：滚动过程中每行
            // 每帧都会冒一次 preference，列表根部随即失效重算，再导致每行重新量位置 ——
            // 一整张列表被反复重排，滑起来就是发涩、掉帧。多选又只需要「按下的那一刻」
            // 的行位置，完全没必要让整个界面参与进来。
            GeometryReader { proxy in
                let frame = proxy.frame(in: .global)
                Color.clear
                    .onAppear { rowFrames.frames[task.uuid] = frame }
                    .onChange(of: frame) { rowFrames.frames[task.uuid] = $0 }
            }
        }
        .listRowBackground(
            isSelecting && isPicked
                ? Color.accentColor.opacity(0.10)
                : Color.clear
        )
        .listRowSeparator(.hidden)
        .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
        .swipeActions(edge: .leading, allowsFullSwipe: true) {
            Button {
                withAnimation {
                    TaskActions.toggleCompletion(
                        task,
                        context: context,
                        notificationService: notificationService
                    )
                }
            } label: {
                Label(
                    task.isCompleted ? "取消完成" : "完成",
                    systemImage: "checkmark"
                )
            }
            .tint(.green)

            Button {
                TaskActions.toggleUrgent(
                    task,
                    context: context,
                    notificationService: notificationService
                )
            } label: {
                Label(
                    task.isUrgent ? "取消紧急" : "紧急",
                    systemImage: "bolt.fill"
                )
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
                // 以前这里直接删，任务页成了唯一「一划就没」的地方。
                // 统一交给顶层确认框：和快捷菜单里的删除走同一条路径，误触不会丢数据。
                taskMenu.requestDelete(task)
            } label: {
                Label("删除", systemImage: "trash")
            }
        }
    }

    // MARK: - 手势

    private func beginPull(at point: CGPoint) {
        pullStartPoint = point
        pullIsHorizontal = false
        pullBase = selectedIDs
        pullRows = rowData.rows
        pullAnchor = rowIndex(at: point)
        withAnimation(.easeOut(duration: 0.15)) { isSelecting = true }
        if let anchor = pullAnchor {
            applyPull(anchor: anchor, current: anchor)
        }
    }

    private func changePull(to point: CGPoint) {
        // 双指横着划不算多选：多半是想横向切换页面或误触，直接放弃这次选择。
        if !pullIsHorizontal, let start = pullStartPoint {
            let dx = abs(point.x - start.x)
            let dy = abs(point.y - start.y)
            if dx > 24 && dx > dy * 1.6 {
                pullIsHorizontal = true
                exitSelection()
                return
            }
        }
        guard !pullIsHorizontal else { return }
        guard let anchor = pullAnchor, let current = rowIndex(at: point) else { return }
        applyPull(anchor: anchor, current: current)
    }

    private func endPull() {
        pullAnchor = nil
        pullBase = []
        pullStartPoint = nil
        pullIsHorizontal = false
        pullRows = []
        if selectedIDs.isEmpty {
            withAnimation(.easeOut(duration: 0.18)) { isSelecting = false }
        }
    }

    /// 起点到当前点之间的所有可见行都算选中；反向滑回去会同步取消。
    private func applyPull(anchor: Int, current: Int) {
        let lower = min(anchor, current)
        let upper = max(anchor, current)
        let rows = pullRows
        var result = pullBase
        for index in lower...upper where rows.indices.contains(index) {
            result.insert(rows[index].uuid)
        }
        if result != selectedIDs {
            selectedIDs = result
        }
    }

    /// 手指位置 → 可见行索引。落在行间空隙或分组标题上时取竖直距离最近的一行。
    private func rowIndex(at point: CGPoint) -> Int? {
        let rows = pullRows
        guard !rows.isEmpty else { return nil }

        let frames = rowFrames.frames
        var entries: [(index: Int, frame: CGRect)] = []
        entries.reserveCapacity(rows.count)
        for (index, task) in rows.enumerated() {
            if let frame = frames[task.uuid] {
                entries.append((index, frame))
            }
        }
        guard !entries.isEmpty else { return nil }

        if let hit = entries.first(where: { $0.frame.contains(point) }) {
            return hit.index
        }
        return entries.min {
            verticalDistance($0.frame, point) < verticalDistance($1.frame, point)
        }?.index
    }

    private func verticalDistance(_ rect: CGRect, _ point: CGPoint) -> CGFloat {
        if point.y < rect.minY { return rect.minY - point.y }
        if point.y > rect.maxY { return point.y - rect.maxY }
        return 0
    }

    private func toggleSelection(_ task: TaskItem) {
        if selectedIDs.contains(task.uuid) {
            selectedIDs.remove(task.uuid)
        } else {
            selectedIDs.insert(task.uuid)
        }
    }

    private func exitSelection() {
        withAnimation(.easeInOut(duration: 0.2)) {
            isSelecting = false
            selectedIDs = []
            pullAnchor = nil
            pullBase = []
            pullStartPoint = nil
            pullIsHorizontal = false
            pullRows = []
        }
    }

    // MARK: - 底部操作栏

    /// 和 App 自己的 5 个模块底栏同一套观感：悬浮圆角液态玻璃（iOS 26 `glassEffect`，
    /// 旧系统自动降级为薄材质）、四等分条目、图标在上文字在下。
    /// 多选时它顶替模块栏的位置，看起来就是同一条栏。
    private var batchBar: some View {
        HStack(spacing: 0) {
            barButton(icon: "calendar", title: "日期") { showingDateSheet = true }
            barButton(icon: "list.bullet", title: "清单") { showingListSheet = true }
            barButton(icon: "trash", title: "删除", tint: .red) { showingDeleteConfirm = true }
            moreButton
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 6)
        .flowGlass(in: RoundedRectangle(cornerRadius: 27, style: .continuous))
        .shadow(color: Color.black.opacity(0.18), radius: 14, y: 6)
        .padding(.horizontal, 10)
        .padding(.bottom, 6)
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }

    private func barButton(
        icon: String,
        title: String,
        tint: Color = .primary,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            barItemLabel(icon: icon, title: title, tint: tint)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
    }

    private var moreButton: some View {
        Menu {
            Button {
                batchToggleComplete()
            } label: {
                Label("标记为完成", systemImage: "checkmark.circle")
            }
            Button {
                showingTagSheet = true
            } label: {
                Label("添加标签", systemImage: "number")
            }
            Button {
                batchToggleFlag()
            } label: {
                Label("旗标", systemImage: "flag")
            }
            Button {
                batchToggleUrgent()
            } label: {
                Label("标记为紧急", systemImage: "bolt")
            }
        } label: {
            barItemLabel(icon: "ellipsis", title: "更多", tint: .primary)
        }
        .accessibilityLabel("更多操作")
    }

    /// 图标在上、文字在下的竖排样式，和系统标签栏的条目一致。
    private func barItemLabel(icon: String, title: String, tint: Color) -> some View {
        VStack(spacing: 3) {
            Image(systemName: icon)
                .font(.system(size: 20, weight: .regular))
                .frame(height: 23)
            Text(title)
                .font(.system(size: 10, weight: .medium))
        }
        .foregroundStyle(tint)
        .frame(maxWidth: .infinity)
        .frame(height: 48)
        .contentShape(Rectangle())
    }

    // MARK: - 删除确认

    /// 批量删除的确认：用同一套常驻浮层（不做 `if` 增删子树，进出场只有 opacity）。
    private var deleteConfirmLayer: some View {
        ConfirmDeleteLayer(
            title: "你确定要删除这 \(selectedIDs.count) 个任务吗？",
            isPresented: showingDeleteConfirm,
            onCancel: { showingDeleteConfirm = false },
            onDelete: {
                showingDeleteConfirm = false
                batchDelete()
            }
        )
    }

    // MARK: - 批量操作

    private func batchToggleComplete() {
        let items = selectedTasks
        let allDone = !items.isEmpty && items.allSatisfy { $0.isCompleted }
        withAnimation {
            for task in items {
                if allDone {
                    TaskActions.toggleCompletion(
                        task,
                        context: context,
                        notificationService: notificationService
                    )
                } else if !task.isCompleted {
                    TaskActions.complete(
                        task,
                        context: context,
                        notificationService: notificationService
                    )
                }
            }
        }
        exitSelection()
    }

    private func batchToggleFlag() {
        let items = selectedTasks
        let allFlagged = !items.isEmpty && items.allSatisfy { $0.isFlagged }
        withAnimation {
            for task in items where task.isFlagged == allFlagged {
                TaskActions.toggleFlag(task, context: context)
            }
        }
        exitSelection()
    }

    private func batchToggleUrgent() {
        let items = selectedTasks
        let allUrgent = !items.isEmpty && items.allSatisfy { $0.isUrgent }
        withAnimation {
            for task in items where task.isUrgent == allUrgent {
                TaskActions.toggleUrgent(
                    task,
                    context: context,
                    notificationService: notificationService
                )
            }
        }
        exitSelection()
    }

    private func batchDelete() {
        let items = selectedTasks
        withAnimation(.easeInOut(duration: 0.2)) {
            for task in items {
                TaskActions.delete(
                    task,
                    context: context,
                    notificationService: notificationService
                )
            }
        }
        exitSelection()
    }

    private func batchSetDate(_ date: Date?) {
        let items = selectedTasks
        withAnimation {
            for task in items {
                if let date {
                    TaskActions.move(
                        task,
                        to: date,
                        context: context,
                        notificationService: notificationService
                    )
                } else {
                    TaskActions.clearDueDate(
                        task,
                        context: context,
                        notificationService: notificationService
                    )
                }
            }
        }
        exitSelection()
    }

    private func batchMove(to listName: String, colorHex: String, identifier: String?) {
        let items = selectedTasks
        withAnimation {
            for task in items {
                TaskActions.assign(
                    listName: listName,
                    colorHex: colorHex,
                    sourceIdentifier: identifier,
                    to: task,
                    context: context,
                    existingLists: lists
                )
            }
        }
        exitSelection()
    }

    private func batchAddTag(_ tag: Tag) {
        let items = selectedTasks
        for task in items where !task.tags.contains(where: { $0.uuid == tag.uuid }) {
            task.tags.append(tag)
            task.needsExternalSync = true
        }
        try? context.save()
        NotificationCenter.default.post(name: .flowTaskDataDidChange, object: nil)
        exitSelection()
    }
}
