import SwiftUI
import SwiftData

@main
struct FlowTaskApp: App {
    @AppStorage("appearance") private var appearance = 0
    @AppStorage("globalFontScale") private var globalFontScale = 1
    @StateObject private var notificationService = NotificationService()
    @StateObject private var syncService = SyncService()
    @StateObject private var cycleHealth = CycleHealthService()
    @StateObject private var quickCreate = QuickCreateCoordinator()
    @StateObject private var taskMenu = TaskMenuCoordinator()
    /// 任务页进入多选时，用它通知 RootView 收起底部模块栏。
    @StateObject private var batchSelection = BatchSelectionCoordinator()
    /// SwiftData 容器：建不出来时是 `nil`（交给恢复页），启动路径上不允许出现 `try!`。
    private let persistence = PersistenceController.shared
    /// 恢复页里点了「继续进入 App」：库是好的，就直接进主界面，不用重开一次。
    @State private var recovered = false

    init() {
        // 第一件事：装崩溃捕获。必须早于任何可能崩的代码（包括 @StateObject 的创建）。
        CrashLog.install()
        CrashLog.step("App.init：进程启动")
    }

    var body: some Scene {
        WindowGroup {
            rootContent
        }
    }

    /// 两条启动分支：
    /// - 建库成功且没被判成恢复模式 → 正常界面；
    /// - 建库失败 / 连续崩在启动阶段 → `StoreRecoveryView`（不碰 SwiftData、不碰系统框架，
    ///   只读启动守卫写在磁盘上的阶段名，因此它一定起得来）。
    @ViewBuilder
    private var rootContent: some View {
        if let container = persistence.container, recovered || !StartupGuard.isRecoveryMode {
            mainInterface
                .modelContainer(container)
        } else {
            StoreRecoveryView(
                storeIssue: persistence.startupIssue,
                backupFolderName: persistence.backupFolderName,
                containerUnavailable: persistence.container == nil,
                onContinue: {
                    StartupGuard.clearCrashMarks()
                    recovered = true
                }
            )
        }
    }

    private var mainInterface: some View {
        RootView()
            .environmentObject(notificationService)
            .environmentObject(syncService)
            .environmentObject(cycleHealth)
            .environmentObject(quickCreate)
            .environmentObject(taskMenu)
            .environmentObject(batchSelection)
            .preferredColorScheme(colorScheme)
            .environment(\.dynamicTypeSize, dynamicTypeSize)
            // 全 App 日期汉化：DatePicker 的月份/星期、系统日期格式一律中文。
            .environment(\.locale, Locale(identifier: "zh_CN"))
    }

    private var dynamicTypeSize: DynamicTypeSize {
        switch globalFontScale {
        case 0: return .small
        case 1: return .medium
        case 2: return .large
        case 3: return .xLarge
        default: return .xxLarge
        }
    }

    private var colorScheme: ColorScheme? {
        switch appearance {
        case 1: return .light
        case 2: return .dark
        default: return nil
        }
    }
}
