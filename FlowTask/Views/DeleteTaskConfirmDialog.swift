import SwiftUI
import SwiftData

// MARK: - 通用确认浮层

/// 「确定要删除」这一层。
///
/// 录屏（bug-删除确认弹窗卡顿.MP4）逐帧量出来的问题：
/// 遮罩先到位、面板却停在大约一半透明度上整整 0.86 秒，然后才「啪」地消失。
/// 原因有三条，这里逐条避开：
///
/// 1. 以前是 `if let task { ... }` + `.transition` + 外层 `.animation(value:)`。
///    增删子树和动画分属两次提交，面板和遮罩各自入场，中间那一帧就卡住了。
///    现在这一层**常驻**，只改 `opacity` / `scaleEffect`，层级结构永远不变。
/// 2. 面板背景用了 `.ultraThinMaterial`。毛玻璃要在出现那一刻抓一次背板快照，
///    第一次出现必然掉帧。改成实色面板，铺上遮罩后肉眼几乎看不出差别，成本归零。
/// 3. 点「删除」时把「落库 + 通知中心撤销 + 闹钟撤销 + EventKit 写盘」全放在同一帧，
///    动画会被这些同步系统调用顶住。现在先播完退场动画（0.14s），
///    0.17s 后才真正删除 —— 删除期间主线程再忙，用户也看不见。
struct ConfirmDeleteLayer: View {
    let title: String
    let isPresented: Bool
    let onCancel: () -> Void
    /// 退场动画播完之后才调用：重活（落库、系统侧撤销）都放这里。
    let onDelete: () -> Void

    @State private var scrimShown = false
    @State private var panelShown = false

    var body: some View {
        ZStack {
            // 遮罩：点空白处等于取消，绝不会误删。
            Color.black.opacity(0.46)
                .ignoresSafeArea()
                .opacity(scrimShown ? 1 : 0)
                .contentShape(Rectangle())
                .onTapGesture { cancel() }

            DeleteTaskConfirmDialog(
                title: title,
                onCancel: cancel,
                onDelete: confirm
            )
            .opacity(panelShown ? 1 : 0)
            .scaleEffect(panelShown ? 1 : 0.94)
        }
        .allowsHitTesting(scrimShown)
        .onChange(of: isPresented) { _, presented in
            if presented { present() } else { hide() }
        }
        .onAppear {
            if isPresented { present() }
        }
    }

    private func present() {
        guard !scrimShown else { return }
        // 遮罩先落，面板紧跟着弹一下：两件事不挤在同一帧，入场更跟手。
        withAnimation(.easeOut(duration: 0.14)) { scrimShown = true }
        withAnimation(.easeOut(duration: 0.18)) { panelShown = true }
    }

    private func hide() {
        guard scrimShown || panelShown else { return }
        withAnimation(.easeIn(duration: 0.13)) {
            scrimShown = false
            panelShown = false
        }
    }

    private func cancel() {
        hide()
        onCancel()
    }

    private func confirm() {
        hide()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.17) {
            onDelete()
        }
    }
}

// MARK: - 删除任务确认浮层（挂在 RootView 顶层）

/// 快捷菜单 / 任务页侧滑里的「删除」都不直接删数据，只把任务放进
/// `taskMenu.pendingDeleteTask`，由这一层弹出确认框。
/// 删除是唯一不可恢复的操作，误触一次就找不回来了。
struct DeleteTaskConfirmOverlay: View {
    @Environment(\.modelContext) private var context
    @EnvironmentObject private var notificationService: NotificationService
    @EnvironmentObject private var taskMenu: TaskMenuCoordinator

    var body: some View {
        ConfirmDeleteLayer(
            title: "你确定要删除此任务吗？",
            isPresented: taskMenu.pendingDeleteTask != nil,
            onCancel: { taskMenu.cancelDelete() },
            onDelete: { deletePendingTask() }
        )
    }

    private func deletePendingTask() {
        guard let task = taskMenu.pendingDeleteTask else { return }
        taskMenu.confirmDelete()
        withAnimation(.easeInOut(duration: 0.2)) {
            TaskActions.delete(
                task,
                context: context,
                notificationService: notificationService
            )
        }
    }
}

// MARK: - 确认框本体

struct DeleteTaskConfirmDialog: View {
    @Environment(\.colorScheme) private var colorScheme

    let title: String
    let onCancel: () -> Void
    let onDelete: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            Text(title)
                .font(.system(size: 17, weight: .regular))
                .foregroundStyle(Color.primary)
                .multilineTextAlignment(.center)
                .lineSpacing(3)
                .padding(.top, 22)
                .padding(.horizontal, 22)

            HStack(spacing: 12) {
                dialogButton("取消", action: onCancel)
                dialogButton("删除", action: onDelete)
            }
            .padding(.horizontal, 14)
            .padding(.top, 18)
            .padding(.bottom, 15)
        }
        .frame(width: 304)
        .background { panelBackground }
        .overlay { panelStroke }
        .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.42 : 0.18),
                radius: 28, y: 12)
    }

    // MARK: 外观

    /// 实色面板 + 一点点顶部高光。
    ///
    /// 这里刻意不用毛玻璃材质：材质要抓背板快照，第一次出现会卡一两帧，
    /// 而遮罩压下去之后实色和毛玻璃几乎分不出来。
    private var panelBackground: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 26, style: .continuous)
                .fill(Color(.secondarySystemBackground).opacity(colorScheme == .dark ? 0.97 : 0.99))
            RoundedRectangle(cornerRadius: 26, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [Color.white.opacity(colorScheme == .dark ? 0.07 : 0.55),
                                 Color.clear],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
        }
    }

    private var panelStroke: some View {
        RoundedRectangle(cornerRadius: 26, style: .continuous)
            .stroke(Color.white.opacity(colorScheme == .dark ? 0.10 : 0.55), lineWidth: 0.8)
            .allowsHitTesting(false)
    }

    /// 两个按钮等宽、胶囊形、红色常规字重文字。
    private func dialogButton(_ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label)
                .font(.system(size: 17, weight: .regular))
                .foregroundStyle(Color.red)
                .frame(maxWidth: .infinity)
                .frame(height: 47)
                .background(Color(.tertiarySystemFill), in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(ConfirmDialogButtonStyle())
    }
}

/// 按下时轻微缩小 + 变暗，给一点触感反馈（系统确认框也是这个手感）。
private struct ConfirmDialogButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .opacity(configuration.isPressed ? 0.72 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}
