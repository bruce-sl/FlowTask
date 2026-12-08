import SwiftUI
import SwiftData

// MARK: - 全局统一菜单浮层（挂在 RootView 顶层）

/// 所有页面（任务列表 / 日历 / 周视图 / 搜索结果）长按任务标题都走这里，
/// 样式与交互完全一致；放在 TabView 之上，不会被周视图分页容器的
/// `.clipped()` 裁切，也不会与各页面的手势 / 键盘打架。
struct TaskActionMenuOverlay: View {
    @EnvironmentObject private var taskMenu: TaskMenuCoordinator

    var body: some View {
        ZStack {
            if let task = taskMenu.menuTask {
                // 遮罩单独一层，保证覆盖全屏（含安全区）
                Color.black.opacity(0.32)
                    .ignoresSafeArea()
                    .contentShape(Rectangle())
                    .onTapGesture { taskMenu.close() }
                    .transition(.opacity)

                TaskActionMenu(
                    task: task,
                    onClose: { taskMenu.close() },
                    onEdit: { taskMenu.edit($0) }
                )
                .id(task.uuid)
                .transition(.asymmetric(
                    insertion: .scale(scale: 0.90, anchor: .center).combined(with: .opacity),
                    removal: .scale(scale: 0.94, anchor: .center).combined(with: .opacity)
                ))
            }
        }
        // 没有菜单时整层不参与命中测试，避免盖住 TabView 的触摸。
        // 详情 sheet 挂在 RootView 上，而不是这里：菜单关闭时本层会
        // allowsHitTesting(false)，若 sheet 挂在这里会影响详情弹窗。
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .allowsHitTesting(taskMenu.menuTask != nil)
        .animation(.spring(response: 0.34, dampingFraction: 0.84), value: taskMenu.menuTask?.uuid)
    }
}

// MARK: - 液态玻璃快捷菜单

/// 编辑 / 删除 / 完成 / 旗标 / 紧急 / 优先级 / 快速移动 / 清单 / 跳过 / 复制。
/// 尺寸按屏幕自适应，避免小屏被截断；背景在通透玻璃之下垫一层实底保证文字可读。
struct TaskActionMenu: View {
    @Environment(\.modelContext) private var context
    @EnvironmentObject private var notificationService: NotificationService
    @EnvironmentObject private var syncService: SyncService
    @EnvironmentObject private var taskMenu: TaskMenuCoordinator

    @Query(sort: \TaskList.sortOrder) private var localLists: [TaskList]

    let task: TaskItem
    let onClose: () -> Void
    let onEdit: (TaskItem) -> Void

    @State private var expanded: MenuPage? = nil

    private enum MenuPage: String, Identifiable {
        case priority, move, list
        var id: String { rawValue }
    }

    private var calendar: Calendar { Calendar.current }

    var body: some View {
        GeometryReader { proxy in
            let menuWidth = min(300, proxy.size.width - 44)
            let maxHeight = min(500, proxy.size.height - 150)
            VStack(spacing: 0) {
                header
                glassDivider

                ScrollView(showsIndicators: false) {
                    VStack(spacing: 0) {
                        actionRow("编辑", icon: "square.and.pencil") {
                            onEdit(task)
                            onClose()
                        }
                        actionRow("删除", icon: "trash", tint: Color.red) {
                            onClose()
                            taskMenu.requestDelete(task)
                        }

                        sectionDivider

                        actionRow(
                            task.isCompleted ? "取消完成" : "完成",
                            icon: task.isCompleted ? "circle" : "checkmark.circle"
                        ) {
                            TaskActions.toggleCompletion(
                                task, context: context,
                                notificationService: notificationService
                            )
                            onClose()
                        }
                        actionRow(
                            task.isFlagged ? "取消旗标" : "旗标",
                            icon: task.isFlagged ? "flag.slash" : "flag.fill",
                            tint: task.isFlagged ? Color.orange : nil
                        ) {
                            TaskActions.toggleFlag(task, context: context)
                            onClose()
                        }
                        actionRow(
                            task.isUrgent ? "取消紧急" : "紧急（全屏闹钟）",
                            icon: "bolt.fill",
                            tint: task.isUrgent ? Color.red : nil
                        ) {
                            TaskActions.toggleUrgent(
                                task, context: context,
                                notificationService: notificationService
                            )
                            onClose()
                        }

                        sectionDivider

                        expandableRow("优先级", icon: "exclamationmark.3", page: .priority,
                                     value: task.priority.label)
                        if expanded == .priority { priorityRows }

                        expandableRow("快速移动", icon: "arrow.right.circle", page: .move)
                        if expanded == .move { moveRows }

                        expandableRow("提醒事项列表", icon: "list.bullet", page: .list,
                                     value: task.sourceListName)
                        if expanded == .list { listRows }

                        sectionDivider

                        actionRow("跳过（顺延一天）", icon: "forward.fill") {
                            TaskActions.skipOneDay(
                                task, context: context,
                                notificationService: notificationService
                            )
                            onClose()
                        }
                        actionRow("复制", icon: "doc.on.doc") {
                            TaskActions.duplicate(
                                task, context: context,
                                notificationService: notificationService
                            )
                            onClose()
                        }
                    }
                    .padding(.vertical, 6)
                }
                .frame(maxHeight: maxHeight)
                .fixedSize(horizontal: false, vertical: false)
            }
            .frame(width: menuWidth)
            .background { glassBackground }
            .overlay { glassStroke }
            .overlay(alignment: .top) { glassHighlight }
            .shadow(color: Color.black.opacity(0.28), radius: 30, y: 12)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
        }
        .ignoresSafeArea(.keyboard)
    }

    // MARK: - 液态玻璃外观

    /// 薄材质 + 半透明实底 + 斜向镜面高光 + 折射描边：
    /// 通透但不会让文字与背后的任务列表糊在一起。
    private var glassBackground: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .fill(.ultraThinMaterial)
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .fill(Color(.systemBackground).opacity(0.72))
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .fill(
                    LinearGradient(
                        stops: [
                            .init(color: Color.white.opacity(0.30), location: 0.0),
                            .init(color: Color.white.opacity(0.05), location: 0.38),
                            .init(color: Color.accentColor.opacity(0.10), location: 0.72),
                            .init(color: Color.white.opacity(0.12), location: 1.0)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [Color.white.opacity(0.26), Color.clear],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .frame(height: 56, alignment: .top)
                .allowsHitTesting(false)
        }
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    private var glassStroke: some View {
        RoundedRectangle(cornerRadius: 22, style: .continuous)
            .stroke(
                LinearGradient(
                    stops: [
                        .init(color: Color.white.opacity(0.78), location: 0.0),
                        .init(color: Color.white.opacity(0.12), location: 0.35),
                        .init(color: Color.white.opacity(0.34), location: 0.65),
                        .init(color: Color.white.opacity(0.62), location: 1.0)
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                ),
                lineWidth: 1.1
            )
            .allowsHitTesting(false)
    }

    private var glassHighlight: some View {
        Capsule()
            .fill(
                LinearGradient(
                    colors: [Color.white.opacity(0.02), Color.white.opacity(0.70), Color.white.opacity(0.02)],
                    startPoint: .leading,
                    endPoint: .trailing
                )
            )
            .frame(width: 110, height: 3)
            .padding(.top, 6)
            .allowsHitTesting(false)
    }

    private var glassDivider: some View {
        Rectangle()
            .fill(Color.primary.opacity(0.10))
            .frame(height: 0.6)
    }

    // MARK: - 头部

    private var header: some View {
        HStack(alignment: .top, spacing: 8) {
            Circle()
                .fill(taskColor)
                .frame(width: 8, height: 8)
                .padding(.top, 6)
            Text(task.title)
                .font(.subheadline.weight(.semibold))
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button { onClose() } label: {
                Image(systemName: "xmark")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(Color.secondary)
                    .frame(width: 22, height: 22)
                    .background(Color(.tertiarySystemFill), in: Circle())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
    }

    private var sectionDivider: some View {
        Rectangle()
            .fill(Color.primary.opacity(0.08))
            .frame(height: 0.6)
            .padding(.leading, 16)
            .padding(.vertical, 4)
    }

    // MARK: - 行

    private func actionRow(
        _ title: String,
        icon: String,
        tint: Color? = nil,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.body)
                    .frame(width: 20)
                Text(title)
                    .font(.subheadline)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .foregroundStyle(tint ?? Color.primary)
            .padding(.horizontal, 16)
            .padding(.vertical, 9)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func expandableRow(
        _ title: String,
        icon: String,
        page: MenuPage,
        value: String? = nil
    ) -> some View {
        Button {
            withAnimation(.easeOut(duration: 0.18)) {
                expanded = expanded == page ? nil : page
            }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: icon).font(.body).frame(width: 20)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(.subheadline)
                    if let value, !value.isEmpty {
                        Text(value).font(.caption2).foregroundStyle(Color.secondary).lineLimit(1)
                    }
                }
                Spacer(minLength: 4)
                Image(systemName: expanded == page ? "chevron.down" : "chevron.right")
                    .font(.caption)
                    .foregroundStyle(Color.secondary)
            }
            .foregroundStyle(Color.primary)
            .padding(.horizontal, 16)
            .padding(.vertical, 9)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func subRow(
        _ title: String,
        tint: Color? = nil,
        selected: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                if let tint {
                    Circle().fill(tint).frame(width: 8, height: 8)
                } else {
                    Circle().fill(Color.clear).frame(width: 8, height: 8)
                }
                Text(title)
                    .font(.subheadline)
                    .foregroundStyle(Color.primary)
                Spacer(minLength: 2)
                if selected {
                    Image(systemName: "checkmark")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.accentColor)
                }
            }
            .padding(.leading, 48)
            .padding(.trailing, 18)
            .padding(.vertical, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - 二级菜单

    private var priorityRows: some View {
        ForEach(Priority.allCases, id: \.self) { level in
            subRow(level.label, selected: task.priority == level) {
                TaskActions.setPriority(level, for: task, context: context)
                onClose()
            }
        }
    }

    private struct MoveOption: Identifiable {
        let label: String
        let date: Date
        var id: TimeInterval { date.timeIntervalSince1970 }
    }

    private var moveRows: some View {
        ForEach(moveOptions) { option in
            subRow(option.label) {
                TaskActions.move(
                    task, to: option.date, context: context,
                    notificationService: notificationService, calendar: calendar
                )
                onClose()
            }
        }
    }

    private var listRows: some View {
        let options = syncService.availableLists(for: .reminder)
        return Group {
            if options.isEmpty {
                ForEach(localLists, id: \.uuid) { list in
                    subRow(list.name, tint: Color(hex: list.colorHex),
                           selected: task.sourceListName == list.name) {
                        TaskActions.assign(
                            listName: list.name, colorHex: list.colorHex, to: task,
                            context: context, existingLists: localLists
                        )
                        onClose()
                    }
                }
            } else {
                ForEach(options) { option in
                    subRow(option.title, tint: Color(hex: option.colorHex),
                           selected: task.sourceListName == option.title) {
                        TaskActions.assign(
                            listName: option.title, colorHex: option.colorHex,
                            sourceIdentifier: option.identifier, to: task,
                            context: context, existingLists: localLists
                        )
                        onClose()
                    }
                }
            }
        }
    }

    private var moveOptions: [MoveOption] {
        let today = calendar.startOfDay(for: Date())
        var result: [MoveOption] = [MoveOption(label: "今天", date: today)]
        let formatter = DateFormatter()
        formatter.locale = Date.chineseLocale
        formatter.dateFormat = "EEEE"
        for offset in 1...7 {
            guard let date = calendar.date(byAdding: .day, value: offset, to: today) else { continue }
            var label = formatter.string(from: date)
            if offset == 1 { label += "（明天）" }
            if offset == 7 { label += "（下周）" }
            result.append(MoveOption(label: label, date: date))
        }
        return result
    }

    private var taskColor: Color {
        if let hex = task.sourceColorHex, !hex.isEmpty { return Color(hex: hex) }
        if let list = task.list { return Color(hex: list.colorHex) }
        return task.priority == .high ? .red : Color.accentColor
    }
}
