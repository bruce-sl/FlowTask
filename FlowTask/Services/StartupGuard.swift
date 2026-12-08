import Foundation

/// 启动守卫：用**磁盘文件**记录「这一次启动走到哪一步了」。
///
/// 为什么不用 `UserDefaults`：闪退时系统不保证把 defaults 刷盘（进程直接没了，
/// 内存里的改动可能一行都没写下去）。文件写一次就落盘，崩溃后下一次启动一定读得到。
///
/// 四个文件（`Application Support/FlowTaskRuntime/`）：
/// - `launch.state`：`booting`（还没出第一帧）/ `interactive`（界面已经起来了）；
/// - `boot.count`：连续几次启动是「没跑完」的；
/// - `last.phase`：最后一次记录的阶段名，用来看崩在哪一步；
/// - `last.error`：上一次开库失败的系统报错原文（有才写）。
///
/// 判定规则（v1.46 重写）：
/// - **只有崩在「数据库」这一段**才会在下次启动把旧库挪走。以前是「只要崩在第一帧之前
///   就换库」——可崩溃点往往跟数据库毫无关系（比如第一帧之前去问 HealthKit / EventKit），
///   结果就是每次启动都把用户的数据备份走、换个空库、再崩一次，永远进不去。
/// - 连续两次崩在第一帧之前、又不是数据库的锅：进入**恢复模式**，这一轮不建库，
///   直接开一个只读磁盘状态的最小界面，保证用户至少能进 App 并把库重置掉。
/// - 上一次停在 `interactive` → 是用户操作时才崩的，不动数据库。
/// - 从 1.44 升上来时没有这些文件，但旧版留了个 `flowtask.launchStamp` 戳
///   （只有启动后 6 秒内退出才会留下），那是同等强度的证据，按 `booting` 处理。
enum StartupGuard {
    /// 阶段名常量：写进磁盘的那串文字，崩了之后一眼看出停在哪。
    enum Phase {
        static let appInit = "进程启动"
        static let storeBegin = "数据库-打开"
        static let storeOk = "数据库-就绪"
        static let storeMemory = "数据库-内存模式"
        static let storeFailed = "数据库-不可用"
        /// 库已经就绪、正在建首屏（这一段的崩溃不算数据库的锅）。
        static let firstFrameBuild = "首屏构建中"
        static let firstFrame = "首屏已显示"
    }

    private static let folder = URL.applicationSupportDirectory
        .appending(path: "FlowTaskRuntime", directoryHint: .isDirectory)
    private static let stateURL = folder.appending(path: "launch.state")
    private static let countURL = folder.appending(path: "boot.count")
    private static let phaseURL = folder.appending(path: "last.phase")
    private static let errorURL = folder.appending(path: "last.error")

    /// 1.44 及更早版本的启动哨兵（只在「启动后 6 秒内退出」时留下）。
    private static let legacyStampKey = "flowtask.launchStamp"

    /// 上一次启动没跑完。
    private(set) static var previousRunCrashed = false
    /// 上一次连第一帧都没出来。
    private(set) static var crashedBeforeFirstFrame = false
    /// 这一次要不要先把旧库挪走再开。
    private(set) static var shouldQuarantineStore = false
    /// 连续异常启动次数。
    private(set) static var abnormalBootCount = 0
    /// 上一次记录的阶段（崩在哪一步）。
    private(set) static var lastPhase: String?
    /// 上一次开库失败的系统报错。
    private(set) static var lastStoreError: String?
    /// 这一次真的把旧库挪走了（供界面说明用）。
    private(set) static var didQuarantine = false
    /// 旧库备份目录名（与 `PersistenceController` 共用）。
    private(set) static var quarantineFolderName: String?
    /// 这次启动走「恢复模式」：不建库，只给一个能点的最小界面。
    private(set) static var isRecoveryMode = false

    /// 自检窗口：进程活过这么久就算「这次起来了」。
    static let graceSeconds: Double = 6

    static func begin() {
        let fm = FileManager.default
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)

        lastPhase = read(phaseURL)
        lastStoreError = read(errorURL)
        let state = read(stateURL)
        let previousCount = Int(read(countURL) ?? "") ?? 0

        let legacyCrashed: Bool = {
            guard let stamp = UserDefaults.standard.object(forKey: legacyStampKey) as? Double else {
                return false
            }
            let age = Date().timeIntervalSince1970 - stamp
            // 只认「刚启动就没了」的那种；隔了很久的旧值不算。
            return age >= 0 && age < 3600
        }()

        if let state {
            switch state {
            case "booting":
                // 连第一帧都没出来。
                previousRunCrashed = true
                crashedBeforeFirstFrame = true
                abnormalBootCount = previousCount + 1
                // 只有崩在开库这一段才动数据库。别的原因（系统框架、权限、UI）
                // 换库救不回来，只会把用户的数据一次次搬走。
                shouldQuarantineStore = isStorePhase(lastPhase)
            case "interactive":
                // 界面起来之后才崩的：多半是某个操作，先别动数据。
                previousRunCrashed = true
                abnormalBootCount = previousCount + 1
                shouldQuarantineStore = false
            default:
                abnormalBootCount = 0
            }
        } else if legacyCrashed {
            previousRunCrashed = true
            crashedBeforeFirstFrame = true
            abnormalBootCount = max(2, previousCount + 1)
            shouldQuarantineStore = true
        } else {
            abnormalBootCount = 0
        }

        // 连崩两次都出不了第一帧、而且不是数据库的锅：这一轮先别硬撑。
        // 恢复模式不建库、不碰系统框架，所以它一定起得来。
        isRecoveryMode = crashedBeforeFirstFrame
            && abnormalBootCount >= 2
            && !shouldQuarantineStore

        write(String(abnormalBootCount), to: countURL)
        write("booting", to: stateURL)
        // 旧哨兵从此不再使用，留着反而会在下次启动被误判。
        UserDefaults.standard.removeObject(forKey: legacyStampKey)
    }

    /// 首屏已经画出来了：之后再崩，就不算「开不了 App」。
    static func markInteractive() {
        write("interactive", to: stateURL)
    }

    /// 正常运行（或退到后台）足够久：这次启动是健康的，把痕迹清掉。
    static func markHealthy() {
        try? FileManager.default.removeItem(at: stateURL)
        write("0", to: countURL)
        previousRunCrashed = false
        crashedBeforeFirstFrame = false
        abnormalBootCount = 0
    }

    /// 记一个阶段名。崩了之后可以在设置里看到崩在哪一步。
    static func phase(_ text: String) {
        lastPhase = text
        write(text, to: phaseURL)
    }

    /// 记下开库失败的系统报错：设置页 / 恢复页直接显示原文，不再只写「未知阶段」。
    static func noteStoreError(_ text: String) {
        lastStoreError = text
        write(text, to: errorURL)
    }

    /// 旧库被挪走时调用，把目录名留给界面显示。
    static func noteQuarantine(folderName: String?) {
        didQuarantine = true
        quarantineFolderName = folderName
    }

    /// 恢复页里「继续尝试正常启动」/「重建后重试」用：把崩溃痕迹清干净，
    /// 下次打开就是一次全新的启动判定。
    static func clearCrashMarks() {
        try? FileManager.default.removeItem(at: stateURL)
        try? FileManager.default.removeItem(at: countURL)
        try? FileManager.default.removeItem(at: phaseURL)
        try? FileManager.default.removeItem(at: errorURL)
        previousRunCrashed = false
        crashedBeforeFirstFrame = false
        shouldQuarantineStore = false
        abnormalBootCount = 0
        lastPhase = nil
        lastStoreError = nil
        isRecoveryMode = false
    }

    /// 这个阶段是不是「数据库」那一段。
    ///
    /// 只认「打开中」和「刚打开完、体检还没跑完」这两步：这两步之间除了开库和
    /// `CycleStoreSanitizer` 没有别的代码，崩在这里换库才有意义。
    /// 一旦进到「首屏已显示」，之后再崩就跟数据库无关了，绝不能动用户的数据。
    private static func isStorePhase(_ phase: String?) -> Bool {
        guard let phase else { return false }
        return phase == Phase.storeBegin || phase == Phase.storeOk
    }

    // MARK: - 文件读写

    private static func read(_ url: URL) -> String? {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func write(_ text: String, to url: URL) {
        // `.atomic` 会先写临时文件再 rename，进程随时被杀也不会留下半截文件。
        try? Data(text.utf8).write(to: url, options: .atomic)
    }
}
