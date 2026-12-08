import Foundation
import HealthKit
import SwiftData

/// 健康写入被拒（含被 ObjC 护栏接住的校验异常）。只影响「同步到健康」，
/// 本地记录照旧，界面提示一下就够，绝不该让进程退出。
struct HealthWriteError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

/// 保证 continuation 只 resume 一次：HealthKit 的 completion 和 ObjC 护栏
/// 可能先后都会走到，重复 resume 会直接 trap。
private final class ResumeOnce {
    private let lock = NSLock()
    private var used = false

    func take() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if used { return false }
        used = true
        return true
    }
}


extension Notification.Name {
    /// 「健康」里的经期数据被外部改过（健康 App / 别的 App / 别的设备）。
    ///
    /// 由 `HKObserverQuery` 发出，RootView 收到后补一趟同步 —— 这是「在健康里记了、
    /// App 里却一直不出现」的主要修法：不再等「回到前台」那个不一定发生的时点。
    static let cycleHealthDidChange = Notification.Name("flowtask.cycleHealthDidChange")
}

/// 从「健康」里读出来的一段连续经期（中间结构，不落库）。
struct HealthCyclePeriod {    let start: Date
    let dayCount: Int
    let flow: CycleFlowLevel
    /// 逐日经量，下标 = 第几天 - 1；nil 表示那天系统里本来就没有样本（中间空档）。
    let dayFlows: [CycleFlowLevel?]
    let sampleIDs: [String]
    let days: [Date]
    /// 这段样本是否全部由本 App 写入 —— 只有自己写进去的样本才有删除权限。
    let ownedByApp: Bool
}

/// Apple 健康「经期跟踪」的双向同步。
///
/// 数据形态的对应关系：
/// - 「健康」里是**逐日**的 `HKCategorySample(.menstrualFlow)`，首日带
///   `HKMetadataKeyMenstrualCycleStart` 标记；
/// - App 里是**一次经期一条** `CycleRecord`（开始日 + 天数）。
///
/// 所以同步就是两件事：读回来时把逐日样本按「连续 + 首日标记」聚成一段；
/// 写回去时把一段展开成逐日样本，并且只给自己写过的样本做回收，
/// 不碰用户在「健康」里亲手记的那部分。
///
/// 注意：Apple 自己的**预测**（下次经期/易孕期）没有公开 API，第三方读不到，
/// 这里用「平均周期」在本地算一个预测，写回健康的首日标记会让系统自己的预测也更准。
@MainActor
final class CycleHealthService: ObservableObject {
    private enum Key {
        /// 曾经真的从「健康」读到过数据。
        ///
        /// iOS 不提供「读取授权」的查询接口：读取被关掉时查询只会静默返回空数组，
        /// 和「健康里确实没有记录」长得一模一样。靠这个标记才能把两种情况分开，
        /// 避免读取一关就把本机记录全删了。
        static let readVerified = "flowtask.cycleReadVerified"
    }

    /// 刻意用 `lazy`：HealthKit 的实例与类型都在**第一次真正用到时**才创建。
    ///
    /// 以前它们是存储属性，会在「首帧还没出来」的时候就被构造、并且紧接着在 `init` 里
    /// 同步调 `authorizationStatus(for:)` —— 这一步没有 error 通道，在免费 Apple ID
    /// 自签（没有 `com.apple.developer.healthkit`）的安装包上，它只能以不可捕获的
    /// ObjC 异常结束进程，表现就是**每次打开都闪退**，而且换数据库救不回来。
    private lazy var store = HKHealthStore()
    private lazy var flowType = HKCategoryType(.menstrualFlow)
    private let calendar = Calendar.current
    /// 逐日经量是分段按钮，用户可能连点几下：合并成一次同步，别每点一下写一遍样本。
    private var scheduledSync: Task<Void, Never>?
    /// 订阅「健康」里经期样本的变化（见 `startObserving`）。
    private var observerQuery: HKObserverQuery?
    /// 上一次因为健康数据变化而广播的时间，用来给 observer 去抖。
    private var lastObservedChangeAt = Date.distantPast
    /// 本轮同步是什么时候开始的（卡死兜底用）。
    private var syncStartedAt: Date?
    /// 同步进行中又收到「健康」的外部变更：不能直接丢掉，等这一轮结束补一趟。
    /// 以前 `guard !isSyncing` 直接 return，正好把「同步时健康里又记了一笔」漏掉，
    /// 表现就是偶尔要等下一次回前台才出现。
    private var pendingExternalHealthPull = false

    /// 设备支持「健康」、但**这个安装包的签名里没有 HealthKit 能力**（免费 Apple ID 自签）。
    ///
    /// 这种情况不是「权限没给」，而是「根本不能调用」：`HKHealthStore` 任何一个方法都会
    /// 抛不可捕获的 ObjC 异常把进程带走。唯一的处理办法是整段停用，只留手动记录。
    private static let signedWithoutHealthKit =
        HKHealthStore.isHealthDataAvailable() && !EntitlementGate.hasHealthKit

    /// 能不能碰 HealthKit。设备不支持、或签名缺能力，这里都是 `false`。
    @Published private(set) var isAvailable =
        HKHealthStore.isHealthDataAvailable() && EntitlementGate.hasHealthKit
    /// 「健康」的**写入**授权。读取这边不靠它把关（见 `readVerified` 的说明）。
    @Published private(set) var canWrite = false
    @Published private(set) var isSyncing = false
    @Published private(set) var lastSyncDate: Date?
    @Published private(set) var statusMessage = "未连接「健康」"
    /// 出错 / 需要用户去系统里处理时的说明，正常时为 nil。
    @Published private(set) var problemMessage: String?
    /// 上一轮从「健康」读到几段、写回几天 —— 出问题时一眼看出卡在读还是写在。
    @Published private(set) var pulledPeriodCount = 0
    @Published private(set) var pushedDayCount = 0
    /// 健康里已经不存在、但本机还留着的副本条数。
    ///
    /// 只在一轮**完全没读到数据**时才会大于 0：那种情况分不清是「健康里清空了」
    /// 还是「读取权限被关了」，所以不自动删，交给界面提示用户决定。
    @Published private(set) var staleCopyCount = 0
    /// 上次启动异常退出时，这一次先不做自动对账。
    ///
    /// 「点一次记录就闪退、以后每次打开都闪退」这种循环，靠的就是启动时那轮自动同步：
    /// 同一个崩溃点每次都被走到。暂停之后 App 能正常打开，用户手动点「立即同步」
    /// 才会再跑一轮 —— 至少不会连界面都进不去。
    @Published private(set) var autoSyncPaused = false

    /// 视图沿用的旧名字：可以往「健康」里写。
    var isAuthorized: Bool { canWrite }

    init() {
        // 这里刻意什么都不碰：HealthKit 的实例创建与授权查询都留到首帧之后的 `prepare()`。
        // 启动路径一旦失败就是「打开就闪退」，用户连界面都看不到，比功能不可用严重得多。
        // `isAvailable` 只用到 `HKHealthStore.isHealthDataAvailable()` 这个类方法（不碰实例、
        // 不需要权限），以及读一下描述文件，都是安全的。
        statusMessage = currentStatusText
    }

    /// 首帧之后由 `RootView` 调用：读一次授权状态，把状态文案定下来。
    ///
    /// 单独做成一个方法而不是放在 `init` 里，是为了让「碰 HealthKit」这件事
    /// 一定发生在**界面已经起来之后**。
    func prepare() {
        guard isAvailable else {
            statusMessage = currentStatusText
            if Self.signedWithoutHealthKit { problemMessage = Self.missingEntitlementText }
            return
        }
        canWrite = store.authorizationStatus(for: flowType) == .sharingAuthorized
        statusMessage = currentStatusText
        startObserving()
    }

    // MARK: - 订阅健康数据变化

    /// 订阅「健康」里的经期样本变化。
    ///
    /// 在这之前，App 只在「回到前台」和「进经期页」两个时点对账。用户在健康 App 里
    /// 记完经期再切回来，如果中间没有一次真正的「后台 → 前台」（分屏、从通知点回、
    /// 或者系统没发 scenePhase 变化），对账根本不会发生 —— 表现就是
    /// 「健康里记了，App 里一直没有」。
    /// observer 让系统在数据变化时直接叫醒我们，不再依赖那两个时点。
    func startObserving() {
        guard isAvailable, CycleSettings.isEnabled, observerQuery == nil else { return }
        let query = HKObserverQuery(sampleType: flowType, predicate: nil) { [weak self] _, completion, error in
            // completion 必须调，否则系统会认为这次投递失败，后续不再通知。
            defer { completion() }
            guard error == nil, let self else { return }
            Task { @MainActor in self.healthDidChangeExternally() }
        }
        store.execute(query)
        observerQuery = query
        // 后台送达：App 不在前台时系统也会把变化攒着，等下次唤醒补上。
        // 以前是 `.immediate`：健康数据只要动一下就立刻把 App 从后台叫醒，
        // 每次唤醒都要重建 SwiftData 容器、跑一遍 RootView 的启动序列。
        // 经期数据本来就以「天」为单位，按小时投递完全够用，也把耗电从
        // 「随写入次数放大」压回一个常数。
        store.enableBackgroundDelivery(for: flowType, frequency: .hourly) { _, _ in }
    }

    /// observer 回调：去抖后广播一次，由 RootView 触发一轮同步。
    @MainActor
    private func healthDidChangeExternally() {
        // 同步进行中收到外部变更：先记下来，等这一轮结束补一趟（见 `sync` 的 defer）。
        // 这时直接丢掉，用户刚在健康里记的那一笔就要等下一次回前台才进来。
        if isSyncing {
            pendingExternalHealthPull = true
            CrashLog.step("健康：同步中收到外部变更，排队补拉")
            return
        }
        // 自己刚写完样本，系统也会回调一次。三秒内已经播过就跳过，
        // 免得「同步 → 写健康 → observer → 再同步」绕成环。
        guard Date().timeIntervalSince(lastObservedChangeAt) > 3 else { return }
        lastObservedChangeAt = Date()
        CrashLog.step("健康：收到外部变更通知")
        NotificationCenter.default.post(name: .cycleHealthDidChange, object: nil)
    }

    // MARK: - 权限

    private var readVerified: Bool {
        get { UserDefaults.standard.bool(forKey: Key.readVerified) }
        set { UserDefaults.standard.set(newValue, forKey: Key.readVerified) }
    }

    /// 签名缺 HealthKit 能力时，说明文字（经期页 / 设置页会直接展示）。
    static let missingEntitlementText = """
    这个安装包的签名里没有 HealthKit 能力（com.apple.developer.healthkit），\
    系统不允许 App 访问「健康」。免费 Apple ID 自签一定会出现这种情况，\
    与代码无关。经期仍然可以手动记录，数据只留在本机；要让数据进「健康」，\
    需要换用带 HealthKit 能力的开发者证书重新签名。
    """

    private var currentStatusText: String {
        guard CycleSettings.isEnabled else { return "经期记录已关闭" }
        if Self.signedWithoutHealthKit { return "签名不含「健康」能力" }
        guard isAvailable else { return "此设备不支持「健康」" }
        if canWrite { return "已连接「健康」" }
        // 只给了读取、没给写入：读取照常工作，只是 App 里的改动写不回去。
        return readVerified ? "只读连接" : "未连接「健康」"
    }

    /// 回前台 / 从系统设置回来后刷新一次授权状态。
    ///
    /// 以前只在 init 和申请授权时刷新，用户去「健康」里把权限重新打开再回来，
    /// 界面还停在旧状态，读取也就一直不跑 —— 看起来就是「健康里改了不同步」。
    func refreshAuthorizationStatus() {
        guard isAvailable else {
            canWrite = false
            statusMessage = currentStatusText
            return
        }
        canWrite = store.authorizationStatus(for: flowType) == .sharingAuthorized
        statusMessage = currentStatusText
    }

    /// 首次打开 App 时申请一次「健康」授权。
    ///
    /// 只在**从没申请过**时弹一次：用户如果划掉了授权页、或者拒绝了，
    /// 下次启动不再追问（iOS 本身也不会再弹），改由经期页 / 设置里的按钮手动申请。
    /// 关掉经期记录开关时不申请，避免「我只想用任务功能」的用户被健康权限打扰。
    func requestAuthorizationAtFirstLaunch() async {
        guard isAvailable, CycleSettings.isEnabled else { return }
        guard !CycleSettings.hasRequestedHealthAuth else { return }
        CycleSettings.hasRequestedHealthAuth = true
        _ = await requestAuthorization()
    }

    /// 记录开关被重新打开：刷新状态，从没授权过就申请一次，然后立刻对一次账。
    func trackingDidEnable(context: ModelContext) async {
        guard isAvailable else { return }
        refreshAuthorizationStatus()
        if !canWrite, !readVerified {
            _ = await requestAuthorization()
        }
        // 开关重新打开时也把订阅接上（关掉时会停）。
        startObserving()
        await sync(context: context, manual: true)
    }

    /// 记录开关被关掉：停掉还没跑完的同步，状态文案改成「已关闭」。
    func trackingDidDisable() {
        scheduledSync?.cancel()
        scheduledSync = nil
        pendingExternalHealthPull = false
        // 关掉经期记录就真的别再收「健康」的通知：以前 observer 一直挂着，
        // 关了开关还会把 App 叫醒（虽然同步会被开关挡住，但白耗电）。
        if isAvailable, let observerQuery {
            store.stop(observerQuery)
            self.observerQuery = nil
            store.disableBackgroundDelivery(for: flowType) { _, _ in }
        }
        isSyncing = false
        problemMessage = nil
        staleCopyCount = 0
        statusMessage = currentStatusText
    }

    func requestAuthorization() async -> Bool {
        guard isAvailable else {
            statusMessage = currentStatusText
            if Self.signedWithoutHealthKit { problemMessage = Self.missingEntitlementText }
            return false
        }
        // 手动申请过一次之后，即使失败也算「问过了」，避免首次启动逻辑再弹第二次。
        CycleSettings.hasRequestedHealthAuth = true
        do {
            try await store.requestAuthorization(toShare: [flowType], read: [flowType])
        } catch {
            let description = error.localizedDescription
            canWrite = false
            statusMessage = "连接失败"
            if description.lowercased().contains("entitlement") {
                // 侧载工具没有把 com.apple.developer.healthkit 带进签名：
                // 系统直接以 Code=4 拒绝，连授权页都不会弹。
                problemMessage = """
                这个安装包没有携带 HealthKit 权限（com.apple.developer.healthkit），系统拒绝了访问。\
                用 SideStore / AltStore 自签时，需要签名工具保留该能力（部分版本会把它剥掉）。\
                没有它时经期页面仍可正常手动记录，只是数据只留在本机。
                """
            } else {
                problemMessage = "无法连接「健康」：\(description)"
            }
            return false
        }

        let status = store.authorizationStatus(for: flowType)
        canWrite = status == .sharingAuthorized
        if canWrite {
            statusMessage = "已连接「健康」"
            problemMessage = nil
        } else {
            statusMessage = "未授权"
            // `.notDetermined` 说明系统连授权页都没弹：多半是安装包没带 HealthKit 权限。
            if status == .notDetermined {
                problemMessage = """
                系统没有弹出「健康」授权页，通常是这个安装包缺少 HealthKit 权限 \
                （com.apple.developer.healthkit）。用 SideStore / AltStore 自签时，\
                需要该工具支持并在 App 的设置里允许「健康」；缺少时经期页面仍可手动记录。
                """
            } else {
                problemMessage = "在「健康 App → 共享 → App → FlowTask」里把「经期跟踪」的读取和写入都打开。"
            }
        }
        return canWrite
    }

    // MARK: - 同步

    /// 自动对账该不该跑。
    ///
    /// 上一次启动没跑完（哨兵没清掉）就说明进程在某个自动任务里退出了，
    /// 这一次先把自动对账停掉，避免又踩同一个点。
    private var autoSyncAllowed: Bool {
        if autoSyncPaused { return false }
        if StartupGuard.previousRunCrashed {
            autoSyncPaused = true
            problemMessage = "上次启动时 App 异常退出，这次先暂停自动同步；点「立即同步」可以手动跑一轮。"
            return false
        }
        return true
    }

    /// 启动时调用：把「上次闪退」这件事在界面上说清楚。
    func pauseAutoSyncIfNeeded() {
        guard StartupGuard.previousRunCrashed, !autoSyncPaused else { return }
        autoSyncPaused = true
        problemMessage = "上次启动时 App 异常退出，这次先暂停自动同步；点「立即同步」可以手动跑一轮。"
    }

    /// 用户手动要求恢复自动同步。
    func resumeAutoSync() {
        autoSyncPaused = false
        problemMessage = nil
    }

    /// 拉「健康」→ 落库（含清理健康里已删掉的）→ 把本地待推送的写回「健康」。
    ///
    /// `manual` 表示这一轮是用户手动点的（下拉刷新、按钮、刚改完记录）。
    /// 自动对账在「上次启动异常退出」时会被跳过，手动点的那次仍然照跑。
    func sync(context: ModelContext, requestIfNeeded: Bool = false, manual: Bool = false) async {
        guard CycleSettings.isEnabled else { return }
        // 卡死兜底：上一轮如果因为 HealthKit 的回调没回来一直挂着，`isSyncing` 会永久为 true，
        // 之后每一轮都在这行直接 return —— 表现就是「从此再也同步不了，还不报错」。
        // 超过 25 秒就当上一轮死了，放这一轮过去。
        if isSyncing, let started = syncStartedAt, Date().timeIntervalSince(started) > 25 {
            CrashLog.step("同步：上一轮超时未结束，强制放行")
            isSyncing = false
        }
        guard isAvailable, !isSyncing else { return }
        if !manual, !autoSyncAllowed { return }

        refreshAuthorizationStatus()
        if requestIfNeeded, !CycleSettings.hasRequestedHealthAuth {
            _ = await requestAuthorization()
        }

        isSyncing = true
        syncStartedAt = Date()
        defer {
            isSyncing = false
            syncStartedAt = nil
            // 刚往健康里写过样本时，系统随后会回调一次 observer。把「上次外部变更」
            // 的时间推到现在，让那声回声落在 3 秒静默窗里，避免自己触发自己。
            if pushedDayCount > 0 { lastObservedChangeAt = Date() }
            // 同步期间排队的那个外部变更，等这一轮收尾后再补一趟。
            if pendingExternalHealthPull {
                pendingExternalHealthPull = false
                Task { @MainActor [weak self] in
                    try? await Task.sleep(nanoseconds: 900_000_000)
                    guard let self,
                          CycleSettings.isEnabled,
                          self.isAvailable,
                          !self.isSyncing else { return }
                    CrashLog.step("健康：补拉排队中的外部变更")
                    await self.sync(context: context, manual: true)
                }
            }
        }
        CrashLog.step("同步：开始（canWrite=\(canWrite)）")

        // 读取：**不再**用「写入授权」把关。以前 canWrite == false 就直接 return，
        // 只给了读取权限的用户会永远读不到健康里的记录 —— 判断成「同步坏了」。
        do {
            StartupGuard.phase("同步-读取健康")
            let window = queryWindow()
            let samples = try await fetchSamples(from: window.start, to: window.end)
            CrashLog.step("同步：读到 \(samples.count) 条样本")
            // 取消掉的日子：健康里万一还留着样本（别人的删不掉、或者上一轮没删成功），
            // 这里再压一次，同时把这几天的样本从本轮读取里剔掉，免得又被当成经期读回来。
            StartupGuard.phase("同步-清理取消日")
            let usable = await sweepCanceled(samples, context: context)
            CrashLog.step("同步：清理取消日完成，剩 \(usable.count) 条")
            let periods = group(usable)
            CrashLog.step("同步：聚成 \(periods.count) 段经期")
            pulledPeriodCount = periods.count
            if !samples.isEmpty { readVerified = true }

            StartupGuard.phase("同步-写入本地")
            apply(periods: periods, context: context)
            CrashLog.step("同步：写入本地完成")
            pruneRemoved(periods: periods, window: window, context: context)
            CrashLog.step("同步：清理健康已删完成")

            lastSyncDate = Date()
            statusMessage = "已同步 \(Date().shortTime)"
            // 读得到 0 条、但「写入」是通的：大概率是「读取」权限没开 ——
            // 健康 App 的权限页里读和写是两个独立开关，只开写就一条也读不到。
            // 这句话直接写出来，免得用户又摸到「同步坏了」。
            if samples.isEmpty, canWrite, CycleSettings.hasRequestedHealthAuth {
                problemMessage = "「健康」里这次没读到任何经期数据。健康 App 里明明有记录的话，请检查：健康 App → 右上角头像 → 隐私与访问 → App → FlowTask → 打开「经期跟踪」的读取开关。"
            } else {
                problemMessage = nil
            }
        } catch {
            statusMessage = "同步失败"
            problemMessage = "读取「健康」失败：\(error.localizedDescription)"
            return
        }

        // 写入：没有写入权限时，把本地「待推送」标记清掉。
        // 否则这些记录每一轮读取都会被跳过（apply 里保护本地未推送的改动），
        // 健康里怎么改都进不来，正好就是「在健康里改了不同步」。
        if canWrite {
            markLocalOnlyRecords(context: context)
            do {
                StartupGuard.phase("同步-写回健康")
                pushedDayCount = try await pushPending(context: context)
                CrashLog.step("同步：写回健康完成，\(pushedDayCount) 天")
            } catch {
                pushedDayCount = 0
                clearPendingFlags(context: context)
                problemMessage = "写入「健康」失败，这一轮以健康里的记录为准：\(error.localizedDescription)"
            }
        } else {
            pushedDayCount = 0
            clearPendingFlags(context: context)
            problemMessage = staleCopyCount > 0
                ? "没有「写入」健康权限，而且这一轮没读到任何经期数据。"
                : "没有「写入」健康权限：健康里改的会同步进来，App 里改的暂时只能留在本机。"
        }
        StartupGuard.phase("同步-完成")
        CrashLog.step("同步：结束")
    }

    /// 用户自己（本 App 的「经期」）在 App 里取消 / 删除一次经期。
    ///
    /// 之前只按记录里存过的样本 UUID 删，删的是「App 亲手写进去的」那部分；
    /// 一旦这条记录是从「健康」读回来的、或者样本 ID 因为重装 / 换签名对不上，
    /// 就一条都删不掉 —— 表现为「App 里取消了，健康里还留着」。
    /// 现在改成按**日期区间**删：这几次记录的每一天在「健康」里的月经量样本都清掉，
    /// 不管是谁写进去的（用户点取消，就是「这几天不是经期」，健康里也不该留着）。
    func delete(_ record: CycleRecord, context: ModelContext) async {
        guard record.isAlive else { return }
        let start = record.startDate
        let days = record.dayRange
        addTombstone(CycleMath.dayKey(start))
        // 记录一删，这几天就查不到「被取消」的痕迹了。月历还得知道它们已经不是经期，
        // 否则「今天」正好落在其中一天时，圈 / 蓝底会重新冒出来。
        CycleCancelMarks.add(days)
        context.delete(record)
        try? context.save()

        guard CycleSettings.isEnabled, isAvailable, canWrite else { return }
        await clearDays(days)
    }

    /// 记录已经从库里删掉了，这里只负责把「这几天」从健康里压下去。
    ///
    /// 传进来的是纯值（开始日 + 日期列表），**不碰已经失效的模型**：
    /// 后台 Task 里再去读已删除记录的属性，SwiftData 会直接把进程带走。
    func forgetPeriod(startDate: Date, days: [Date]) async {
        guard !days.isEmpty else { return }
        addTombstone(CycleMath.dayKey(startDate))
        CycleCancelMarks.add(days)
        guard CycleSettings.isEnabled, isAvailable, canWrite else { return }
        await clearDays(days)
    }

    /// 把这几天的月经量痕迹从「健康」里压下去。
    ///
    /// 两步：
    /// 1. 本 App 写进去的样本直接删掉；
    /// 2. 删不掉的（「健康」App 亲手记的、别的 App 写的 —— iOS 不允许第三方删别人的样本）
    ///    用一条 value = 「无经量」的样本盖住，这一天就不会再被当成经期。
    private func clearDays(_ days: [Date]) async {
        guard isAvailable, canWrite, !days.isEmpty else { return }
        let starts = days.map { calendar.startOfDay(for: $0) }
        guard let first = starts.min(),
              let last = starts.max(),
              let end = calendar.date(byAdding: .day, value: 1, to: last) else { return }

        let samples = (try? await fetchSamples(from: first, to: end)) ?? []
        let dayKeys = Set(starts.map(CycleMath.dayKey))
        let inDays = samples.filter { dayKeys.contains(CycleMath.dayKey($0.startDate)) }
        guard !inDays.isEmpty else { return }

        let noneValue = HKCategoryValueMenstrualFlow.none.rawValue
        // 自己写的「无经量」占位样本留着别删，否则每一轮同步都会删了又写。
        let owned = inDays.filter { isOwned($0) && $0.value != noneValue }
        if !owned.isEmpty { try? await delete(samples: owned) }

        var blankedKeys = Set<Int>()
        for sample in inDays where isOwned(sample) && sample.value == noneValue {
            blankedKeys.insert(CycleMath.dayKey(sample.startDate))
        }

        var blanks: [HKCategorySample] = []
        for sample in inDays where !isOwned(sample) {
            let start = calendar.startOfDay(for: sample.startDate)
            let key = CycleMath.dayKey(start)
            guard !blankedKeys.contains(key) else { continue }
            guard let blank = daySample(day: start, value: noneValue, cycleStart: false) else { continue }
            blankedKeys.insert(key)
            blanks.append(blank)
        }
        guard !blanks.isEmpty else { return }
        try? await save(samples: blanks)
    }

    /// 造一条「整天」的样本，日期不合法就返回 nil。
    ///
    /// `HKCategorySample` 在 `end <= start` 时会直接抛 Objective-C 异常（Swift 接不住，
    /// 进程立即退出）。以前用 `date(byAdding:) ?? start` 再减 1 秒兜底，日期一旦算不出来
    /// 就正好造出「结束早于开始」的样本 —— 一次写入失败，之后每次启动重试都会崩。
    ///
    /// `cycleStart` 不是可选参数：`HKMetadataKeyMenstrualCycleStart` 是 Apple 对
    /// `menstrualFlow` 样本的**必需元数据**（"This metadata key is required for
    /// menstrualFlow category samples"）。用多个样本记录一次经期时，第一个样本设 `true`、
    /// 其余**全部**设 `false`；少给这一天，HealthKit 就抛
    /// `_HKObjectValidationFailureException`（missing a required metadata key），
    /// 那是 ObjC 异常，Swift catch 不到 —— 写成参数就不可能有哪一天漏掉。
    private func daySample(day: Date, value: Int, cycleStart: Bool) -> HKCategorySample? {
        let start = calendar.startOfDay(for: day)
        guard start.timeIntervalSince1970.isFinite else { return nil }
        guard let next = calendar.date(byAdding: .day, value: 1, to: start), next > start else { return nil }
        let end = next.addingTimeInterval(-1)
        guard end > start else { return nil }
        let metadata: [String: Any] = [HKMetadataKeyMenstrualCycleStart: cycleStart]
        return HKCategorySample(type: flowType, value: value, start: start, end: end, metadata: metadata)
    }


    /// 新建 / 编辑后调用：清掉同一天的 tombstone，标记待推送，稍后同步一次。
    ///
    /// 逐日经量是分段按钮，一次编辑里可能连改几天，所以合并 0.35 秒再推，
    /// 避免每点一下都往「健康」写一轮样本。
    func recordDidChange(_ record: CycleRecord, context: ModelContext) async {
        guard CycleSettings.isEnabled, record.isAlive else { return }
        removeTombstone(CycleMath.dayKey(record.startDate))
        record.needsHealthSync = true
        try? context.save()

        scheduledSync?.cancel()
        scheduledSync = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 350_000_000)
            guard !Task.isCancelled, let self else { return }
            // 这是用户刚改完记录触发的，算手动同步：暂停自动对账时也要跑。
            await self.sync(context: context, manual: true)
        }
    }

    /// 一轮完全没读到数据时，把本机这些「健康里已经不存在」的副本清掉。
    ///
    /// 只在用户手动点按钮时调用：读取权限被关掉也会表现为「读不到」，
    /// 自动删就等于把用户数据删了，所以这个决定交给用户。
    func removeStaleCopies(context: ModelContext) {
        guard let records = try? context.fetch(FetchDescriptor<CycleRecord>()) else { return }
        let cutoff = Date().addingTimeInterval(2 * 86400)
        var removed = 0
        for record in records {
            guard record.origin == .health || !record.healthSampleIDs.isEmpty else { continue }
            guard record.startDate <= cutoff else { continue }
            context.delete(record)
            removed += 1
        }
        guard removed > 0 else { return }
        try? context.save()
        staleCopyCount = 0
        problemMessage = "已清掉 \(removed) 条「健康」里不存在的副本。"
    }

    // MARK: - 读

    /// 剔掉「用户已经取消掉」的那些天：既从本轮读取里剔除，也尽量从「健康」里清掉。
    ///
    /// 本地还记着这一天（后来又被记上了）就不动，一切以 App 里的记录为准。
    private func sweepCanceled(_ samples: [HKCategorySample], context: ModelContext) async -> [HKCategorySample] {
        guard !samples.isEmpty else { return samples }
        let records = (try? context.fetch(FetchDescriptor<CycleRecord>())) ?? []
        var activeKeys = Set<Int>()
        for record in records {
            for day in record.dayRange where !record.isCanceled(day) {
                activeKeys.insert(CycleMath.dayKey(day))
            }
        }

        var usable: [HKCategorySample] = []
        var dropped: [Date] = []
        // 同一天有哪些样本（按天分组一次，别在循环里反复扫）。
        let samplesByDay = Dictionary(grouping: samples) {
            CycleMath.dayKey(calendar.startOfDay(for: $0.startDate))
        }
        let noneValue = HKCategoryValueMenstrualFlow.none.rawValue

        for sample in samples {
            let day = calendar.startOfDay(for: sample.startDate)
            let key = CycleMath.dayKey(day)
            if activeKeys.contains(key) {
                usable.append(sample)
                continue
            }
            guard CycleCancelMarks.isMarked(day) else {
                usable.append(sample)
                continue
            }

            // 这一天被「取消」过，但要看是谁记的：
            //
            // 如果「健康」里有一条**不是本 App 写的**经量样本（健康 App / 别的 App 记的），
            // 说明用户又在健康里亲手记了一次经期 —— 以健康为准，把这条取消痕迹撤掉。
            // 以前这里无条件丢掉，于是「在健康里记的经期永远进不来」，
            // 还会被当成「用户要求清掉」，紧接着把健康里那条也用「无经量」盖住。
            //
            // 唯一的例外：那天存在本 App 写下的「无经量」遮盖样本 ——
            // 那是「在 App 里把健康里记的那次删掉了」的明确证据，继续压制。
            let daySamples = samplesByDay[key] ?? []
            let recordedInHealthApp = daySamples.contains {
                !isOwned($0) && $0.value != noneValue
            }
            let appBlanked = daySamples.contains { isOwned($0) && $0.value == noneValue }

            if recordedInHealthApp && !appBlanked {
                CycleCancelMarks.remove(day)
                CrashLog.step("同步：\(key) 健康里有人手动记过，撤掉取消痕迹")
                usable.append(sample)
            } else {
                dropped.append(day)
            }
        }
        guard !dropped.isEmpty else { return usable }
        await clearDays(dropped)
        return usable
    }

    private func queryWindow() -> (start: Date, end: Date) {
        let now = Date()
        let start = calendar.date(byAdding: .month, value: -24, to: calendar.startOfDay(for: now))
            ?? now.addingTimeInterval(-730 * 86400)
        let end = calendar.date(byAdding: .day, value: 60, to: calendar.startOfDay(for: now))
            ?? now
        return (start, end)
    }

    private func fetchSamples(from start: Date, to end: Date) async throws -> [HKCategorySample] {
        let predicate = HKQuery.predicateForSamples(withStart: start, end: end, options: [])
        let sort = [NSSortDescriptor(key: HKSampleSortIdentifierStartDate, ascending: true)]
        return try await withCheckedThrowingContinuation { continuation in
            let query = HKSampleQuery(
                sampleType: flowType,
                predicate: predicate,
                limit: HKObjectQueryNoLimit,
                sortDescriptors: sort
            ) { _, samples, error in
                if let error {
                    continuation.resume(throwing: error)
                    return
                }
                continuation.resume(returning: (samples as? [HKCategorySample]) ?? [])
            }
            store.execute(query)
        }
    }

    private func samples(withIDs ids: Set<UUID>) async throws -> [HKCategorySample] {
        let predicate = HKQuery.predicateForObjects(with: ids)
        return try await withCheckedThrowingContinuation { continuation in
            let query = HKSampleQuery(
                sampleType: flowType,
                predicate: predicate,
                limit: HKObjectQueryNoLimit,
                sortDescriptors: nil
            ) { _, samples, error in
                if let error {
                    continuation.resume(throwing: error)
                    return
                }
                continuation.resume(returning: (samples as? [HKCategorySample]) ?? [])
            }
            store.execute(query)
        }
    }

    /// 这条样本是不是本 App 写进「健康」的。
    ///
    /// 除了 `Bundle.main`，也要认 `HKSource.default()`：用 SideStore / AltStore 重签、
    /// 或者换过 bundle id 的安装，历史样本的来源和当前 `Bundle.main` 对不上，
    /// 只比一个的话就会把「自己的样本」当成别人的，删也删不掉。
    private func isOwned(_ sample: HKCategorySample) -> Bool {
        let source = sample.sourceRevision.source.bundleIdentifier
        if source == Bundle.main.bundleIdentifier { return true }
        if source == HKSource.default().bundleIdentifier { return true }
        return false
    }

    /// 逐日样本 → 分段经期。
    ///
    /// 同一天可能有多条样本（不同设备 / 不同 App 各写一条），先按天合并取最大经量；
    /// 然后按「日期连续 + 没有新的周期起始标记」聚段。段与段之间的间隔通常在 20 天以上，
    /// 而一次经期里用户可能只记了第 1、3、5 天，所以把 7 天以内的空档视作同一段。
    private func group(_ samples: [HKCategorySample]) -> [HealthCyclePeriod] {
        struct DayEntry {
            var day: Date
            var flow: Int
            var ids: [String]
            var owned: Bool
            var isCycleStart: Bool
        }

        var byDay: [Int: DayEntry] = [:]
        for sample in samples {
            // 5 = 「无经量」，表示当天没有出血，不构成经期的一天。
            guard sample.value != HKCategoryValueMenstrualFlow.none.rawValue else { continue }
            let day = calendar.startOfDay(for: sample.startDate)
            let key = CycleMath.dayKey(day)
            let id = sample.uuid.uuidString
            let owned = isOwned(sample)
            let isStart = (sample.metadata?[HKMetadataKeyMenstrualCycleStart] as? Bool) ?? false
            if var entry = byDay[key] {
                entry.flow = max(entry.flow, sample.value)
                if !entry.ids.contains(id) { entry.ids.append(id) }
                entry.owned = entry.owned && owned
                entry.isCycleStart = entry.isCycleStart || isStart
                byDay[key] = entry
            } else {
                byDay[key] = DayEntry(
                    day: day,
                    flow: sample.value,
                    ids: [id],
                    owned: owned,
                    isCycleStart: isStart
                )
            }
        }

        let days = byDay.values.sorted { $0.day < $1.day }
        var groups: [[DayEntry]] = []
        for entry in days {
            if let lastGroup = groups.last, let previous = lastGroup.last {
                let gap = calendar.dateComponents([.day], from: previous.day, to: entry.day).day ?? 0
                if gap <= 6 && !entry.isCycleStart {
                    groups[groups.count - 1].append(entry)
                    continue
                }
            }
            groups.append([entry])
        }

        return groups.compactMap { group in
            guard let first = group.first, let last = group.last else { return nil }
            let span = (calendar.dateComponents([.day], from: first.day, to: last.day).day ?? 0) + 1
            let dayCount = min(15, max(1, span))
            let flow = CycleFlowLevel.from(raw: group.map(\.flow).max() ?? CycleFlowLevel.unspecified.rawValue)
            var dates: [Date] = []
            var dayFlows: [CycleFlowLevel?] = []
            for offset in 0..<dayCount {
                if let date = calendar.date(byAdding: .day, value: offset, to: first.day) {
                    dates.append(date)
                    // 逐日把经量带上；中间空档（用户只记了第 1、3 天）留 nil，
                    // 写回时不会凭空给那几天造一条样本。
                    dayFlows.append(byDay[CycleMath.dayKey(date)].map { CycleFlowLevel.from(raw: $0.flow) })
                }
            }
            return HealthCyclePeriod(
                start: first.day,
                dayCount: dayCount,
                flow: flow,
                dayFlows: dayFlows,
                sampleIDs: group.flatMap(\.ids),
                days: dates,
                ownedByApp: group.allSatisfy(\.owned)
            )
        }
    }

    private func apply(periods: [HealthCyclePeriod], context: ModelContext) {
        guard let records = try? context.fetch(FetchDescriptor<CycleRecord>()) else { return }
        let tombstones = tombstoneKeys()

        CrashLog.step("应用经期：开始（\(periods.count) 段 / 本地 \(records.count) 条）")
        for period in periods {
            let key = CycleMath.dayKey(period.start)
            CrashLog.step("应用经期：段 \(key) 天数 \(period.dayCount)")
            guard !tombstones.contains(key) else { continue }

            guard let found = match(period, in: records) else {
                let record = CycleRecord(
                    startDate: period.start,
                    dayCount: period.dayCount,
                    flow: period.flow,
                    origin: .health
                )
                record.dayFlowRaws = period.dayFlows.map { $0?.rawValue ?? 0 }
                record.healthSampleIDs = period.sampleIDs
                record.lastSyncDate = Date()
                context.insert(record)
                continue
            }

            let existing = found.record
            // 本地刚改过、还没写回「健康」：只刷新样本 ID，别用健康里的旧值盖掉用户的改动。
            if existing.needsHealthSync {
                CrashLog.step("应用经期：本地待推送，只刷新样本 ID")
                existing.healthSampleIDs = period.sampleIDs
                existing.lastSyncDate = Date()
                continue
            }

            existing.startDate = period.start
            existing.dayCount = period.dayCount
            existing.flowRaw = period.flow.rawValue
            existing.dayFlowRaws = period.dayFlows.map { $0?.rawValue ?? 0 }
            existing.healthSampleIDs = period.sampleIDs
            existing.origin = .health
            existing.lastSyncDate = Date()
            CrashLog.step("应用经期：更新字段完成，准备 trimCanceledDays")
            existing.trimCanceledDays()
            CrashLog.step("应用经期：trimCanceledDays 完成")

            // 开始日在健康里被挪过（例如 12.3 改成 12.4）：日期已经跟着更新了，
            // 但本机原来按旧日期写的样本还在健康里 —— 标一个待推送，
            // 下一轮会把旧样本回收、按新日期重写，不然会留下孤儿样本，
            // 下次读回来又变成「多出来的一次经期」。
            if found.shifted {
                existing.needsHealthSync = true
            }
        }
        CrashLog.step("应用经期：准备 save")
        try? context.save()
        CrashLog.step("应用经期：save 完成")
    }

    /// 找本地已有的同一次经期。
    ///
    /// 先按开始日精确匹配；对不上时容忍 2 天误差 —— 健康里把开始日往前/往后挪了一天、
    /// 或者本地补记时差一两天，都属于「同一次经期」。周期之间至少隔 15 天，
    /// 这个容差不会把两次经期误合并。
    private func match(
        _ period: HealthCyclePeriod,
        in records: [CycleRecord]
    ) -> (record: CycleRecord, shifted: Bool)? {
        let key = CycleMath.dayKey(period.start)
        if let exact = records.first(where: { CycleMath.dayKey($0.startDate) == key }) {
            return (exact, false)
        }
        let tolerance = 2 * 86400
        let near = records
            .map { (record: $0, distance: abs(CycleMath.dayKey($0.startDate) - key)) }
            .filter { $0.distance <= tolerance }
            .min { $0.distance < $1.distance }
        guard let near else { return nil }
        return (near.record, true)
    }

    /// 健康里已经删掉 / 挪走的那次经期，本机也要跟着消失。
    ///
    /// 只在**这一轮确实读到了数据**时才清理：读取权限被关掉时查询返回空数组，
    /// 和「健康里清空了」无法区分，那种情况交给 `removeStaleCopies` 让用户决定。
    private func pruneRemoved(
        periods: [HealthCyclePeriod],
        window: (start: Date, end: Date),
        context: ModelContext
    ) {
        guard let records = try? context.fetch(FetchDescriptor<CycleRecord>()) else { return }
        // 只有和「健康」绑定过的记录才会被健康侧的删除影响；纯本地记录一条都不碰。
        let healthBound = records.filter { $0.origin == .health || !$0.healthSampleIDs.isEmpty }
        guard !healthBound.isEmpty else {
            staleCopyCount = 0
            return
        }

        guard !periods.isEmpty else {
            staleCopyCount = healthBound.count
            return
        }

        let keys = Set(periods.map { CycleMath.dayKey($0.start) })
        let cutoff = Date().addingTimeInterval(2 * 86400)
        var removed = 0
        for record in healthBound {
            guard record.startDate >= window.start, record.startDate <= cutoff else { continue }
            guard !record.needsHealthSync else { continue }
            guard !keys.contains(CycleMath.dayKey(record.startDate)) else { continue }
            CrashLog.step("清理副本：删除 \(CycleMath.dayKey(record.startDate))")
            context.delete(record)
            removed += 1
        }
        if removed > 0 { try? context.save() }
        staleCopyCount = 0
    }

    // MARK: - 写

    /// 把只有一个本地副本、还没写进健康的记录标成待推送。
    ///
    /// 之前写入权限关着时建的记录（或者推送失败被清掉标记的记录），
    /// 等权限打开后要能自己补上，不然它就永远只活在本机。
    private func markLocalOnlyRecords(context: ModelContext) {
        guard let records = try? context.fetch(FetchDescriptor<CycleRecord>()) else { return }
        var changed = false
        for record in records
        where record.origin == .local && record.healthSampleIDs.isEmpty && !record.needsHealthSync {
            record.needsHealthSync = true
            changed = true
        }
        if changed { try? context.save() }
    }

    private func clearPendingFlags(context: ModelContext) {
        guard let records = try? context.fetch(FetchDescriptor<CycleRecord>()) else { return }
        var changed = false
        for record in records where record.needsHealthSync {
            record.needsHealthSync = false
            changed = true
        }
        if changed { try? context.save() }
    }

    /// 返回这一轮真正写进「健康」的天数。
    @discardableResult
    private func pushPending(context: ModelContext) async throws -> Int {
        guard canWrite else { return 0 }
        guard let records = try? context.fetch(FetchDescriptor<CycleRecord>()) else { return 0 }
        let pending = records.filter { $0.needsHealthSync }
        CrashLog.step("写健康：待推送 \(pending.count) 条")
        guard !pending.isEmpty else { return 0 }

        let window = queryWindow()
        let existing = (try? await fetchSamples(from: window.start, to: window.end)) ?? []

        // 这一天「健康」里已有的、不是本 App 写的样本 —— 说明用户（或别的 App）已经记过了，
        // 再写一条只会让健康 App 里出现重复条目。
        let foreignDays: Set<Int> = Set(
            existing.filter { !isOwned($0) }.map { CycleMath.dayKey($0.startDate) }
        )
        // 本 App 写过的日期：用来判断「从健康读回来的这段里，那天到底有没有样本」。
        let ownedDays: Set<Int> = Set(
            existing.filter { isOwned($0) }.map { CycleMath.dayKey($0.startDate) }
        )

        var writtenDays = 0
        for record in pending {
            record.trimCanceledDays()

            // 之前取消这一天时盖过一条「无经量」占位样本，现在又重新记上了：先把它撤掉。
            let activeKeys = Set(
                record.dayRange.filter { !record.isCanceled($0) }.map(CycleMath.dayKey)
            )
            let blanks = existing.filter {
                isOwned($0)
                    && $0.value == HKCategoryValueMenstrualFlow.none.rawValue
                    && activeKeys.contains(CycleMath.dayKey($0.startDate))
            }
            if !blanks.isEmpty { try? await delete(samples: blanks) }

            if !record.healthSampleIDs.isEmpty {
                let ids = Set(record.healthSampleIDs.compactMap { UUID(uuidString: $0) })
                if !ids.isEmpty, let olds = try? await samples(withIDs: ids) {
                    let owned = olds.filter { isOwned($0) }
                    if !owned.isEmpty { try? await delete(samples: owned) }
                }
            }

            var newIDs: [String] = []
            var newSamples: [HKCategorySample] = []
            let firstActive = record.firstActiveDay.map { calendar.startOfDay(for: $0) }
            for (index, day) in record.dayRange.enumerated() {
                // 用户逐日取消掉的那一天：不写样本（上面已经把旧样本回收掉了）。
                guard !record.isCanceled(day) else { continue }
                let key = CycleMath.dayKey(day)
                guard !foreignDays.contains(key) else { continue }

                let explicit = record.explicitFlow(atDayIndex: index + 1)
                // 从「健康」读回来的经期，中间可能有本来就没记的空档：
                // 那天既没单独选量、系统里也没有样本，就不要凭空补一条出血记录。
                if explicit == nil, record.origin == .health, !ownedDays.contains(key), index > 0 {
                    continue
                }
                let level = explicit ?? record.flow

                let start = calendar.startOfDay(for: day)
                // 周期开始标记打在实际的第一天上：第 1 天被取消时顺延到第 2 天，
                // 否则健康 App 认不出这是一次新周期，系统预测会跟着失准。
                // 其余天必须显式给 false —— 这个键是必需元数据，缺一天就整批写入失败。
                let isCycleStart = firstActive.map { calendar.isDate(start, inSameDayAs: $0) } ?? false

                guard let sample = daySample(
                    day: start,
                    value: level.rawValue,
                    cycleStart: isCycleStart
                ) else { continue }
                newSamples.append(sample)
                newIDs.append(sample.uuid.uuidString)
            }

            if !newSamples.isEmpty {
                try await save(samples: newSamples)
                writtenDays += newSamples.count
            }
            record.healthSampleIDs = newIDs
            record.needsHealthSync = false
            record.lastSyncDate = Date()

            // 这段里被逐日取消掉的那几天：「健康」里如果还留着（本机的已在上面的重写里回收，
            // 别人的样本删不掉），同样压一条「无经量」，别让健康里还挂着这几天。
            let canceledDays = record.dayRange.filter { record.isCanceled($0) }
            if !canceledDays.isEmpty { await clearDays(canceledDays) }
        }
        try? context.save()
        return writtenDays
    }

    private func save(samples: [HKCategorySample]) async throws {
        // 再兜两道：
        // 1. 结束早于开始的样本，健康会直接抛异常（进程跟着退出）；
        // 2. 少了 `HKMetadataKeyMenstrualCycleStart` 的 menstrualFlow 样本，健康同样抛
        //    `_HKObjectValidationFailureException`。这种样本直接不发，别连累整批。
        let usable = samples.filter {
            $0.endDate > $0.startDate
                && ($0.metadata?[HKMetadataKeyMenstrualCycleStart] as? Bool) != nil
        }
        guard !usable.isEmpty else { return }

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let once = ResumeOnce()
            var guardMessage: NSString?
            // `store.save` 是 ObjC 方法，校验失败抛的是 ObjC 异常 —— Swift 的 catch 接不住，
            // 进程会被直接杀掉。所以这一步必须裹在 ObjC 的 @try/@catch 里。
            let ok = FTGuardRun({
                store.save(usable) { _, error in
                    guard once.take() else { return }
                    if let error {
                        continuation.resume(throwing: error)
                    } else {
                        continuation.resume()
                    }
                }
            }, &guardMessage)

            if !ok, once.take() {
                let text = (guardMessage as String?) ?? "健康拒绝了这次写入"
                CrashLog.step("健康写入被拒：\(text)")
                continuation.resume(throwing: HealthWriteError(message: text))
            }
        }
    }

    private func delete(samples: [HKCategorySample]) async throws {
        guard !samples.isEmpty else { return }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let once = ResumeOnce()
            var guardMessage: NSString?
            let ok = FTGuardRun({
                store.delete(samples) { _, error in
                    guard once.take() else { return }
                    if let error {
                        continuation.resume(throwing: error)
                    } else {
                        continuation.resume()
                    }
                }
            }, &guardMessage)

            if !ok, once.take() {
                let text = (guardMessage as String?) ?? "健康拒绝删除"
                CrashLog.step("健康删除被拒：\(text)")
                continuation.resume(throwing: HealthWriteError(message: text))
            }
        }
    }

    // MARK: - Tombstone（在 App 内删掉的经期，不要被再次拉回来）

    private func tombstoneKeys() -> Set<Int> {
        CycleDeletedPeriods.keys()
    }

    private func addTombstone(_ key: Int) {
        CycleDeletedPeriods.add(key)
    }

    private func removeTombstone(_ key: Int) {
        CycleDeletedPeriods.remove(key)
    }
}
