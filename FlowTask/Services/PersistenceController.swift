import Foundation
import SwiftData

/// App 的 SwiftData 容器，外加启动救火。
///
/// 为什么不再用 `.modelContainer(for:)`：那个便利方法在「库打不开」时会直接
/// `fatalError`，表现就是**每次打开都闪退** —— 用户连进 App 清数据的机会都没有。
/// 更麻烦的是 `ModelContainer` 内部有些失败路径同样是 `fatalError`，`try?` 也接不住。
///
/// v1.46 的两处硬要求：
/// 1. **启动路径上不允许出现任何 trap**（`try!` / 强解包 / `fatalError`）。
///    容器建不出来时 `container` 就是 `nil`，界面走恢复页 —— 那是一个不碰 SwiftData
///    的最小页面，保证用户至少能进 App 把库重置掉。
/// 2. **不要因为「别的阶段崩了」就换库**。换库只解决「库打不开」，
///    解决不了「首帧之前去问 HealthKit」这类崩溃，反而会把用户数据一次次搬走。
///    判定交给 `StartupGuard`，这里只按它的结论执行。
///
/// 逐级退让：
/// 1. 正常打开原来的库；
/// 2. 上次崩在开库 / 这次打不开 → 把旧库整套挪进备份目录，换一个空库起来（旧数据没删）；
/// 3. 连空库都建不起来 → 退到内存库，App 至少能进；
/// 4. 连内存库都建不起来 → `container = nil`，走恢复页（不再 `try!` 硬崩）。
///
/// 容器建好之后顺手跑一次 `CycleStoreSanitizer`，把「一读就崩」的坏记录就地修掉。
final class PersistenceController {
    static let shared = PersistenceController()

    static let models: [any PersistentModel.Type] = [
        TaskItem.self,
        TaskList.self,
        Tag.self,
        RecurrenceRule.self,
        Subtask.self,
        Anniversary.self,
        CycleRecord.self
    ]

    /// nil = 库彻底建不起来。这时**不要**再碰 SwiftData，界面直接走恢复页。
    let container: ModelContainer?
    /// 启动时数据库出过问题的说明（设置页 / 恢复页展示用），正常时为 nil。
    private(set) var startupIssue: String?
    /// 旧库备份目录名，备份位于 Application Support/FlowTaskStoreBackup/<名字>/。
    private(set) var backupFolderName: String?
    /// 这次启动是不是换了个空库（原来的库读不出来）。
    private(set) var didRebuildStore = false
    /// 这次是不是退到了内存库（改动不会保存）。
    private(set) var isInMemoryStore = false

    /// SwiftData 默认的库位置：Application Support/default.store。
    static var defaultStoreURL: URL {
        URL.applicationSupportDirectory.appending(path: "default.store")
    }

    private init() {
        // 最早的一行代码：先把崩溃捕获装上。`PersistenceController.shared` 是 App 里
        // 第一个被创建的存储属性，比 `App.init` 的主体还早，所以装在这里才能真正盖住启动过程。
        CrashLog.install()

        // 必须先判断「上次是不是崩在开库这一段」，再决定要不要碰旧库。
        StartupGuard.begin()
        CrashLog.step("建库：开始（isRecoveryMode=\(StartupGuard.isRecoveryMode) 上次阶段=\(StartupGuard.lastPhase ?? "-")）")

        let schema = Schema(Self.models)
        var resolved: ModelContainer?
        var issue: String?
        var backup: String?
        var rebuilt = false
        var inMemory = false

        // 建容器统一走这里：把系统报错原文记下来（设置页 / 恢复页能直接看到），
        // 并且绝不使用 `try!` —— 最后一级失败就返回 nil，交给恢复页处理。
        func open(_ configuration: ModelConfiguration) -> ModelContainer? {
            do {
                return try ModelContainer(for: schema, configurations: configuration)
            } catch {
                StartupGuard.noteStoreError(error.localizedDescription)
                return nil
            }
        }

        let quarantined = StartupGuard.shouldQuarantineStore
        // 从这里开始，任何一次崩溃都会在下次启动被判成「崩在数据库这一段」。
        StartupGuard.phase(StartupGuard.Phase.storeBegin)

        if !quarantined, let normal = open(ModelConfiguration(schema: schema)) {
            CrashLog.step("建库：正常打开成功")
            resolved = normal
        } else {
            // 有崩溃证据，或者库读不出来：先备份（移动，不删），再建新库。
            backup = Self.moveStoreAside()
            rebuilt = true
            StartupGuard.noteQuarantine(folderName: backup)

            if let fresh = open(ModelConfiguration(schema: schema)) {
                resolved = fresh
                let place = backup.map { "「\($0)」" } ?? "备份目录"
                if quarantined {
                    let step = StartupGuard.lastPhase.map { "（上次中断在：\($0)）" } ?? ""
                    issue = """
                    上次启动没能打开 App\(step)，已把旧数据库整体备份到 \(place)，并新建了一个空库。\
                    备份没有删除，需要找回数据可以从那里取。
                    """
                } else {
                    issue = "本机数据库读取失败，已新建一个空库；旧库备份在 \(place)。"
                }
            } else if let memory = open(ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)) {
                resolved = memory
                inMemory = true
                issue = "本机数据库不可用，这次以内存模式运行，改动不会保存。"
            } else {
                resolved = nil
                let detail = StartupGuard.lastStoreError.map { "（\($0)）" } ?? ""
                issue = "本机数据库完全不可用\(detail)。可以在恢复页里清掉本地数据库再试一次。"
            }
        }

        let containerState = resolved == nil ? "nil" : "ok"
        CrashLog.step("建库：结束（容器=\(containerState) 内存模式=\(inMemory) 重建=\(rebuilt)）")
        container = resolved
        startupIssue = issue
        backupFolderName = backup
        didRebuildStore = rebuilt
        isInMemoryStore = inMemory

        if let resolved {
            StartupGuard.phase(StartupGuard.Phase.storeOk)
            // 建好就做一次数据体检：用独立上下文跑，不依赖 main actor，
            // 也早于 SwiftUI 开始读数据。
            CrashLog.step("建库：开始体检")
            CycleStoreSanitizer.run(container: resolved)
            CrashLog.step("建库：体检完成")
            // 标记换成「首屏构建中」：从这里往后崩（建界面、初始化服务）就跟数据库无关，
            // 下次启动不会动用户的库。
            StartupGuard.phase(StartupGuard.Phase.firstFrameBuild)
        } else {
            StartupGuard.phase(StartupGuard.Phase.storeFailed)
        }
    }

    // MARK: - 备份

    /// 把 default.store（含 -shm / -wal）整套挪到带时间戳的备份目录。
    /// 返回目录名；没找到任何库文件时返回 nil。
    private static func moveStoreAside() -> String? {
        let fm = FileManager.default
        let stamp = Self.stampFormatter.string(from: Date())
        let root = URL.applicationSupportDirectory.appending(path: "FlowTaskStoreBackup", directoryHint: .isDirectory)
        let folder = root.appending(path: stamp, directoryHint: .isDirectory)

        do {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        } catch {
            return nil
        }

        let base = defaultStoreURL
        var moved = false
        for suffix in ["", "-shm", "-wal", "-backup"] {
            let source = URL(fileURLWithPath: base.path + suffix)
            guard fm.fileExists(atPath: source.path) else { continue }
            do {
                try fm.moveItem(at: source, to: folder.appending(path: source.lastPathComponent))
                // 主库文件挪走了才算「换库成功」，否则新库还是打开的同一份旧文件。
                if suffix.isEmpty { moved = true }
            } catch {
                // 单个附属文件（-wal / -shm）挪不动不影响整体：SQLite 会重建它们。
            }
        }

        // 顺手把经期的两份 UserDefaults 名单留一份文本：万一以后要照着找回取消痕迹。
        if moved {
            let defaults = UserDefaults.standard
            let lines = [
                "tombstones: \(defaults.array(forKey: CycleDeletedPeriods.defaultsKey) ?? [])",
                "canceled: \(defaults.array(forKey: "flowtask.cycleCanceledDays") ?? [])"
            ]
            try? Data(lines.joined(separator: "\n").utf8)
                .write(to: folder.appending(path: "cycle-defaults.txt"), options: .atomic)
        }
        return moved ? stamp : nil
    }

    /// 恢复页用：把现在的库整套备份走，并清掉崩溃痕迹，下次启动就是一个空库。
    /// 返回备份目录名（nil 表示没找到库文件或没挪动）。
    @discardableResult
    static func rebuildStore() -> String? {
        let name = moveStoreAside()
        StartupGuard.clearCrashMarks()
        return name
    }

    private static let stampFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return formatter
    }()
}
