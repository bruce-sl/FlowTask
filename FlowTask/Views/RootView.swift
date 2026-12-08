import SwiftUI
import SwiftData
import UserNotifications
import EventKit

struct RootView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.scenePhase) private var scenePhase
    @EnvironmentObject private var notificationService: NotificationService
    @EnvironmentObject private var syncService: SyncService
    @EnvironmentObject private var cycleHealth: CycleHealthService
    @EnvironmentObject private var quickCreate: QuickCreateCoordinator
    @EnvironmentObject private var taskMenu: TaskMenuCoordinator
    @AppStorage(AppBackground.storageKey) private var backgroundRaw = ""
    @Environment(\.colorScheme) private var colorScheme
    @State private var selectedTab = 0
    /// 启动序列有没有跑完（首帧 + 1.6s）。没跑完之前不响应前后台切换触发的同步，
    /// 否则启动瞬间那次 `.active` 会立刻把「全量拉取」压到首帧上。
    @State private var launchSettled = false
    /// 前台兜底对账：EventKit / iCloud 的通知偶尔会晚到甚至不到，
    /// 共享清单里别人新建的紧急任务就会「慢半拍」。每 90 秒补拉一次，
    /// 只在前台跑，避免后台耗电。
    private let syncTicker = Timer.publish(every: 90, on: .main, in: .common).autoconnect()

    private var background: AppBackground { AppBackground.resolved(raw: backgroundRaw, scheme: colorScheme) }

    /// 诊断日志里用的页签名，和下面 TabView 的顺序一一对应。
    private static let tabNames = ["任务", "周视图", "日历", "纪念日", "设置"]

    var body: some View {
        TabView(selection: $selectedTab) {
            TasksHomeView()
                .tabItem { Label("任务", systemImage: "checklist") }
                .tag(0)
            WeekView()
                .tabItem { Label("周视图", systemImage: "calendar.day.timeline.leading") }
                .tag(1)
            CalendarTasksView()
                .tabItem { Label("日历", systemImage: "calendar") }
                .tag(2)
            AnniversaryHomeView()
                .tabItem { Label("纪念日", image: "RWMark") }
                .tag(3)
            SettingsView()
                .tabItem { Label("设置", systemImage: "gearshape") }
                .tag(4)
        }
        // 标签栏和页面底同一套配色：以前是系统纯黑，页面一改色就会露出一条黑边。
        .toolbarBackground(background.tabBar(for: colorScheme), for: .tabBar)
        .toolbarBackground(.visible, for: .tabBar)
        .background { AppBackgroundFill() }
        // 页签切换留痕：崩溃日志里能看出「崩在哪个页面」。
        // 以前没有这一步，配合下面各页的留痕，闪退现场就只有一条信号名，什么都定位不到。
        .onChange(of: selectedTab) { tab in
            CrashLog.step("页签 → \(Self.tabNames[safe: tab] ?? "\(tab)")")
        }
        // 快捷创建面板弹出键盘时，底下的周视图等页面高度收缩、格子整体上移，
        // 这里让主界面忽略键盘安全区：键盘避让由 QuickCreatePanel 自己处理。
        .ignoresSafeArea(.keyboard)
        .onAppear {
            // 第一件事：先把「首屏已经出来了」记到磁盘上，再做别的。
            // 顺序很要紧 —— 后面任何一步崩了，都要能被判成「界面起来之后崩的」，
            // 而不是「开不了 App」，否则数据库会被反复换掉。
            StartupGuard.markInteractive()
            StartupGuard.phase(StartupGuard.Phase.firstFrame)
            CrashLog.mark("首屏：RootView.onAppear")
            CrashLog.copyToDocuments()

            // 首帧之后再碰系统框架（通知中心 / EventKit / HealthKit）。
            // 以前这些调用都在 6 个 @StateObject 的 init 里，等于「第一帧还没出来就先问系统」；
            // 在免费 Apple ID 自签（缺 HealthKit 等 entitlement）的安装包上，那一步失败
            // 是不可捕获的 ObjC 异常，直接把进程带走 —— 就是「不管哪个版本打开都闪退」。
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                // 每一步都落盘：启动阶段的崩溃是最难查的（连界面都进不去），
                // 而这里一共就四步，几次 fsync 完全不影响手感。
                CrashLog.mark("预热：通知中心")
                notificationService.prepare()
                CrashLog.mark("预热：EventKit")
                syncService.prepare()
                CrashLog.mark("预热：HealthKit")
                cycleHealth.prepare()
                // 音库单例第一次被访问时要扫一遍自定义铃声目录。放在这里预热，
                // 免得第一次点任务时那一下「轻震」顺带做一次目录枚举。
                _ = SoundLibrary.shared
                CrashLog.mark("预热：完成")
            }

            // 数据准备（播种 / 纪念日提醒重排）也往后放：都要读库，
            // 和首帧抢主线程时会让「打开 App」变慢，数据多时还会触发启动看门狗。
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.55) {
                CrashLog.mark("启动：播种开始")
                SeedData.seedIfNeeded(context: context)
                CrashLog.mark("启动：播种完成")
                Perf.measure("启动：纪念日提醒重排") {
                    AnniversaryReminderService.rescheduleAll(context: context)
                }
                // 每次启动重算一次提醒窗口。系统只保留 64 条待发本地通知，
                // 排序规则若有过变化（或上次被别的设备改过），这里能自愈。
                CrashLog.mark("启动：重排提醒窗口")
                Perf.measure("启动：通知窗口重排") {
                    notificationService.rescheduleWindow(context: context, force: true)
                }
                // 上一次进程没跑完：这次先停自动对账，把原因显示在经期页 / 设置里。
                cycleHealth.pauseAutoSyncIfNeeded()
                CrashLog.mark("启动：数据准备完成")
            }

            // 首次授权：几个系统弹窗排队问，任何一个失败都只影响自己的功能。
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) {
                notificationService.requestAuthorization()
                Task {
                    await syncService.requestAccess()
                    await cycleHealth.requestAuthorizationAtFirstLaunch()
                    await UrgentAlarmService.requestAuthorizationIfNeeded()
                    // 刚拿到闹钟权限：启动那一轮对账（0.55s，早于这个弹窗）是排在授权之前的，
                    // 那时只能撤不能排。这里补一次，免得第一条紧急提醒要等到下次回前台才挂上闹钟。
                    // SwiftData 的 context 只能主线程用，所以回主队列再动。
                    DispatchQueue.main.async {
                        UrgentAlarmService.reconcile(context: context)
                    }
                    LocationReminderService.requestAuthorizationIfNeeded()
                }
            }

            // 双向同步可能是「启动时自动补开」的（上次授权过、却从没手动开过开关），
            // 那种情况下这一轮不会收到通知，所以这里补一次首同步（再往后排一档）。
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) {
                CrashLog.mark("启动：序列结束")
                launchSettled = true
                guard syncService.isEnabled, syncService.lastSyncDate == nil else { return }
                syncService.syncIfNeeded(context: context)
            }

            // 撑过自检窗口就算这次启动是健康的，把痕迹清掉。
            DispatchQueue.main.asyncAfter(deadline: .now() + StartupGuard.graceSeconds) {
                StartupGuard.markHealthy()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .flowTaskCompleteReminder)) { output in
            guard let uuidString = output.object as? String,
                  let uuid = UUID(uuidString: uuidString) else { return }
            let descriptor = FetchDescriptor<TaskItem>(predicate: #Predicate<TaskItem> { $0.uuid == uuid })
            if let task = try? context.fetch(descriptor).first {
                TaskActions.complete(task, context: context, notificationService: notificationService)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .flowTaskSnoozeReminder)) { output in
            guard let notification = output.object as? UNNotification else { return }
            notificationService.snooze(notification: notification)
        }
        .onReceive(NotificationCenter.default.publisher(for: .flowTaskDataDidChange)) { _ in
            // 只推送本地改动，并且再缓一拍：创建面板的淡出动画是 0.18s，
            // EventKit 的 commit 同步阻塞主线程，必须等动画跑完再执行。
            // 走 `schedulePush` 而不是直接调：一次交互会连发好几条变更通知，
            // 合并成一次推送，省掉重复的 `commit: true`（同步写盘 + iCloud 回写）。
            syncService.schedulePush(context: context)
        }
        .onReceive(NotificationCenter.default.publisher(for: .flowTaskTaskDidDelete)) { output in
            guard let ids = output.object as? DeletedTaskExternalIDs else { return }
            // EventKit 的 remove(commit:) 是同步写盘（还带 iCloud 回写），
            // 直接在数据变更那一帧跑会把「行消失」的动画整帧吞掉 —— 录屏里就是「删除卡一下」。
            // 推到动画（0.2s）之后再做，系统侧数据晚 0.3 秒消失，用户感知不到。
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                syncService.deleteExternal(reminderID: ids.reminderID, eventID: ids.eventID)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .flowTaskSyncDidEnable)) { _ in
            // 刚在系统弹窗里授权完、同步被自动打开：等授权窗收完再拉一次系统数据，
            // 用户不用再去设置里点「立即同步」。
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                syncService.syncIfNeeded(context: context)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .EKEventStoreChanged)) { _ in
            // 自己 commit 之后系统会立刻回一条变更通知 —— 那不是外部改动。
            // 真正的「别的设备 / 别的 App 改了」才需要拉。回声窗口内先不拉，
            // 由 `pullExternalOrDefer` 在窗口过后补一次，避免漏掉窗口内真正的外部改动。
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                syncService.pullExternalOrDefer(context: context)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .flowTaskExternalTasksImported)) { _ in
            // 从系统导入的任务（共享清单里别人建的）也要进本地通知队列：
            // 只排全屏闹钟还不够，普通提醒同样要有。
            notificationService.rescheduleWindow(context: context, force: false)
            UrgentAlarmService.reconcile(context: context)
        }
        .onReceive(syncTicker) { _ in
            guard scenePhase == .active, launchSettled else { return }
            // 90 秒一次的前台兜底：不依赖系统通知一定要送达。
            syncService.pullExternalOrDefer(context: context)
        }
        .onChange(of: scenePhase) { phase in
            // 进后台只做两件便宜的事，然后立刻放手。
            //
            // 以前这里 `.background` 也会跑一次 `syncIfNeeded`（EventKit 全量拉取 +
            // 写回提醒事项），等于每次切到后台都把最重的一活重做一遍；系统给的
            // 后台时间本来就短，被打断还会留下半截状态。App 的耗电大头就是它。
            if phase == .background {
                StartupGuard.markHealthy()
                CrashLog.flush()
                return
            }
            guard phase == .active else { return }
            // 启动那一轮已经由 onAppear 里排好的序列跑过了。
            // 启动瞬间这里也会收到一次 `.active`，那时首帧刚出来，
            // 直接做全量拉取会把主线程堵住（数据多时就是「打开就闪退」）。
            guard launchSettled else { return }
            syncService.syncIfNeeded(context: context)
            AnniversaryReminderService.rescheduleAll(context: context)
            // 重新算一次通知窗口：在别的设备上改了任务、或者系统清过队列，
            // 回来这一下能自愈。
            notificationService.rescheduleWindow(context: context, force: true)
            // 回到前台顺手对一次经期：用户往往是在「健康」里记完再切回来。
            // 记录开关关掉时不读健康，避免「关了还在偷偷同步」。
            if CycleSettings.isEnabled {
                // 先在系统设置里改过健康权限的情况也要能接上：
                // 只给了「读取」时 canWrite 仍是 false，以前这里会被当成未授权跳过。
                cycleHealth.refreshAuthorizationStatus()
                Task { await cycleHealth.sync(context: context) }
            }
        }
        // 「健康」里的经期数据被外部改过（健康 App / 别的 App / 别的设备写入了样本）。
        //
        // 以前只在「回到前台」这个时点对账，可那个时点不一定发生（分屏、从通知点回、
        // 系统没发 scenePhase）。现在由 `HKObserverQuery` 直接叫醒我们补一趟。
        // 走 `manual: true`：用户确实在健康里动过手，暂停自动对账时也该跑。
        .onReceive(NotificationCenter.default.publisher(for: .cycleHealthDidChange)) { _ in
            guard CycleSettings.isEnabled else { return }
            cycleHealth.refreshAuthorizationStatus()
            Task { await cycleHealth.sync(context: context, manual: true) }
        }
        .overlay {
            // 由 isMounted 控制挂载、isPresented 控制面板自己的淡入淡出。
            // 不再用 overlay 的 removal transition：它会和键盘高度动画相互持有，
            // 让收起动画被推迟数秒（录屏里点了创建后面板停在半空）。
            if quickCreate.isMounted {
                // 每次打开都换一个标识：即便上一次的退场动画还没跑完就再次点开，
                // 面板也是从「全新入场」开始，不会继承上一次已经落出屏幕的位移。
                QuickCreatePanel()
                    .id(quickCreate.session)
            }
        }
        // 全局统一的任务快捷菜单 / 详情入口，挂在最顶层，所有页面共用。
        .overlay {
            TaskActionMenuOverlay()
        }
        // 删除确认框必须压在快捷菜单之上（菜单收起动画还没结束时确认框已经进来）。
        .overlay {
            DeleteTaskConfirmOverlay()
        }
        // 详情页统一挂在 TabView 上：所有页面点按任务都走这一处 sheet，
        // 不受菜单浮层 allowsHitTesting 状态影响，也不会被任何页面裁切。
        .sheet(item: Binding<TaskItem?>(
            get: { taskMenu.editingTask },
            set: { taskMenu.editingTask = $0 }
        )) { task in
            TaskEditorView(task: task)
        }
    }
}
