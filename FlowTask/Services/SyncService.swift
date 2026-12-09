import Foundation
import SwiftUI
import SwiftData
import EventKit
import CoreLocation
import UserNotifications

extension Notification.Name {
    /// App 内数据发生变化，需要推送到系统提醒事项与日历
    static let flowTaskDataDidChange = Notification.Name("flowtask.dataDidChange")
    /// 任务被删除，系统侧的对应条目也要移除
    static let flowTaskTaskDidDelete = Notification.Name("flowtask.taskDidDelete")
    /// 双向同步刚刚被自动开启（首次授权后），需要立刻走一次全量同步
    static let flowTaskSyncDidEnable = Notification.Name("flowtask.syncDidEnable")
    /// 刚从系统提醒事项 / 日历导入了任务：本地通知窗口需要按新任务重算一遍。
    static let flowTaskExternalTasksImported = Notification.Name("flowtask.externalTasksImported")
}

struct DeletedTaskExternalIDs {
    let reminderID: String?
    let eventID: String?
}

struct ExternalCalendarOption: Identifiable, Hashable {
    let title: String
    let colorHex: String
    /// EventKit 的 `calendarIdentifier`。同名清单 / 共享清单靠它区分。
    var identifier: String? = nil
    var id: String { identifier ?? title }
}

/// iOS 提醒事项 / 日历双向同步。使用专门的「FlowTask」清单与日历，避免污染用户其他数据。
@MainActor
final class SyncService: ObservableObject {
    private enum Key {
        static let enabled = "flowtask.externalSyncEnabled"
    }
    private let listName = "FlowTask"
    /// 同 `CycleHealthService`：EventKit 的实例留到首帧之后再用（`lazy` + `prepare()`），
    /// 启动路径上不碰任何系统框架。
    private lazy var store = EKEventStore()
    private let calendar = Calendar.current

    /// 自己刚往 EventKit 里写过东西的时刻。
    ///
    /// EventKit 在**我们自己的 commit** 之后也会立刻发一次 `EKEventStoreChanged`，
    /// 那不是「外部变更」。以前收一次就全量拉一遍（所有提醒事项 + 所有日程），
    /// 等于每次本地改动都做两份工 —— 这是耗电里最实的一块。
    private var lastLocalCommitAt = Date.distantPast

    /// 这次 `EKEventStoreChanged` 是不是被自己刚才那次 commit 触发的。
    ///
    /// 窗口从 2.5 秒收到 1.5 秒：2.5 秒太长，用户连着操作时窗口永远是「热」的，
    /// 外部改动只能一直等，看起来就是「双向同步慢半拍」。
    var isSelfTriggeredChange: Bool {
        Date().timeIntervalSince(lastLocalCommitAt) < 1.5
    }

    private func noteLocalCommit() {
        lastLocalCommitAt = Date()
    }

    /// 因为「自己 commit 的回声」而推迟的补拉任务。见 `pullExternalOrDefer`。
    private var catchUpPullWorkItem: DispatchWorkItem?
    /// 这次补拉的**约定时刻**。
    ///
    /// 以前每来一条变更通知就 `cancel` 再重排 2.6 秒后执行 —— 用户在页面上连着点几下，
    /// 每次本地改动都会把「回声窗口」刷新一遍，于是那个补拉被无限往后推，
    /// 外部改动（共享清单里别人建的任务）要等用户停下来才进得来。
    /// 现在只认「最早的那个时刻」：已经排好的补拉不会被新的往后挤。
    private var catchUpDueAt: Date?
    /// 提醒事项的拉取是异步的（`fetchReminders` 回调）。在它回来之前，
    /// 不能再开一轮全量拉取，否则两轮回调会各自 `apply` 一次 —— 轻则白做，
    /// 重则同一批提醒被导入两次。这里用「在飞 + 待补」两个标记串起来。
    private var reminderPullInFlight = false
    /// 每一轮 fetchReminders 的代号：超时兜底和迟到的回调靠它判断自己是否已经过期。
    private var reminderPullGeneration = 0
    /// 拉取期间用户又改了本地数据：等这一轮拉完再推，别在 apply 中途插队。
    private var pendingPushAfterPull = false
    /// 上一轮提醒事项拉取完成的时间，诊断 / 去抖用。
    private(set) var lastReminderPullAt: Date?

    @Published private(set) var remindersGranted = false
    @Published private(set) var calendarGranted = false
    @Published private(set) var isEnabled = UserDefaults.standard.bool(forKey: Key.enabled)
    @Published private(set) var isSyncing = false
    @Published private(set) var lastSyncDate: Date?
    @Published private(set) var statusMessage = "未开启"
    /// 系统「提醒事项」里出现过的标签（`#标签`）。提醒事项没有标签的公开 API，
    /// 标签本身就是标题 / 备注里的 `#词`，所以这里扫一遍所有提醒事项收集出来，
    /// 供创建面板的「更多 → 标签」直接复用，用户勾选后写回备注就又是同一个系统标签。
    @Published private(set) var reminderTags: [String] = []
    /// 上次扫描时间：面板反复弹出时不要每次都遍历整个提醒事项库。
    private var tagsScannedAt: Date?

    init() {
        // 只读本地开关，不碰 EventKit：权限查询放到首帧之后的 `prepare()`。
        statusMessage = isEnabled ? "已开启，等待同步" : "未开启"
    }

    /// 首帧之后由 `RootView` 调用：刷新权限，并按需自动打开双向同步。
    ///
    /// 以前这两件事都在 `init` 里做 —— 等于「第一帧还没出来就先去问系统」，
    /// 而且 `autoEnableIfNeeded()` 发的通知在那时候还没人监听（RootView 尚未挂载）。
    func prepare() {
        refreshPermissions()
        if isEnabled {
            // 之前授权过、后来在系统设置里改成「仅添加」：这时读不到系统数据，
            // 双向同步等于只剩一半。明确说出来，并提示要「完整访问」。
            statusMessage = (remindersGranted || calendarGranted)
                ? "已开启，等待同步"
                : "需要「完整访问」提醒事项 / 日历权限才能双向同步"
        } else if autoEnableIfNeeded() {
            statusMessage = "已开启，等待同步"
        }
    }

    // MARK: - 权限

    func refreshPermissions() {
        let reminderStatus = EKEventStore.authorizationStatus(for: .reminder)
        let calendarStatus = EKEventStore.authorizationStatus(for: .event)
        remindersGranted = isGranted(reminderStatus)
        calendarGranted = isGranted(calendarStatus)
    }

    private func isGranted(_ status: EKAuthorizationStatus) -> Bool {
        if status == .authorized { return true }
        if #available(iOS 17.0, *) {
            // 只认「完整访问」。`.writeOnly` 能写不能读：拉取会静默返回空，
            // 再走 `mirrorDeletions` 就会把本机从系统同步来的任务全部当成
            // 「系统里已经删了」而清掉 —— 这是最危险的一种权限状态。
            return status == .fullAccess
        }
        return false
    }

    func requestAccess() async {
        if #available(iOS 17.0, *) {
            do {
                remindersGranted = try await store.requestFullAccessToReminders()
            } catch {
                remindersGranted = false
            }
            do {
                calendarGranted = try await store.requestFullAccessToEvents()
            } catch {
                calendarGranted = false
            }
        } else {
            remindersGranted = await requestLegacyAccess(.reminder)
            calendarGranted = await requestLegacyAccess(.event)
        }
        // 用户刚在系统弹窗里点了「允许」，就别再让他回设置里手动打开一次同步。
        autoEnableIfNeeded()
    }

    /// 首次授权成功后自动开启双向同步。
    ///
    /// 只在「从来没设置过」时自动开：`UserDefaults` 里已经有这个键（用户主动关过），
    /// 就不再强行打开，避免把用户的选择覆盖掉。
    /// 提醒事项 / 日历任一授权即可开启，只同步已授权的那一侧。
    @discardableResult
    private func autoEnableIfNeeded() -> Bool {
        guard !isEnabled,
              UserDefaults.standard.object(forKey: Key.enabled) == nil,
              remindersGranted || calendarGranted else { return false }
        isEnabled = true
        UserDefaults.standard.set(true, forKey: Key.enabled)
        statusMessage = "已自动开启双向同步"
        NotificationCenter.default.post(name: .flowTaskSyncDidEnable, object: nil)
        return true
    }

    private func requestLegacyAccess(_ type: EKEntityType) async -> Bool {
        await withCheckedContinuation { continuation in
            store.requestAccess(to: type) { granted, _ in
                continuation.resume(returning: granted)
            }
        }
    }

    /// 创建任务时可选的系统清单/日历，默认使用系统默认清单。
    func availableLists(for target: ExternalTarget) -> [ExternalCalendarOption] {
        let calendars: [EKCalendar]
        switch target {
        case .reminder:
            guard remindersGranted else { return [] }
            calendars = store.calendars(for: .reminder)
        case .calendar:
            guard calendarGranted else { return [] }
            calendars = store.calendars(for: .event)
        }
        return Self.options(from: calendars)
    }

    /// 任务页左上角「提醒事项清单」那一节用的清单列表。
    ///
    /// 和 `availableLists` 只差一处：不看 `remindersGranted` 这个缓存值。
    /// 它是 `prepare()` 之后才刷新的，首帧就打开菜单时会误判成「没授权」、
    /// 这一节整个不出现。这里直接问系统要当前权限（只是两个枚举值的读取）。
    func reminderListOptions() -> [ExternalCalendarOption] {
        guard isGranted(EKEventStore.authorizationStatus(for: .reminder)) else { return [] }
        return Self.options(from: store.calendars(for: .reminder))
    }

    private static func options(from calendars: [EKCalendar]) -> [ExternalCalendarOption] {
        calendars
            .map {
                ExternalCalendarOption(
                    title: $0.title,
                    colorHex: $0.safeColorHex,
                    identifier: $0.calendarIdentifier
                )
            }
            .sorted { $0.title < $1.title }
    }

    func defaultListTitle(for target: ExternalTarget) -> String? {
        switch target {
        case .reminder:
            guard remindersGranted else { return nil }
            return store.defaultCalendarForNewReminders()?.title
                ?? store.calendars(for: .reminder).first?.title
        case .calendar:
            guard calendarGranted else { return nil }
            return store.defaultCalendarForNewEvents?.title
                ?? store.calendars(for: .event).first?.title
        }
    }

    // MARK: - 标签（提醒事项 #hashtag）

    /// 提醒事项的标签既没有 EventKit API、也没有独立字段：它就是标题 / 备注里的 `#词`。
    /// 这个方法是「读」的那一半 —— 把所有清单里的提醒事项扫一遍，把出现过的标签汇总起来。
    /// 结果缓存在 `reminderTags`，默认 60 秒内不重复扫描。
    func refreshReminderTagsIfNeeded(force: Bool = false) {
        guard remindersGranted else { return }
        if !force, let tagsScannedAt, Date().timeIntervalSince(tagsScannedAt) < 60 { return }
        tagsScannedAt = Date()
        let lists = store.calendars(for: .reminder)
        guard !lists.isEmpty else { return }
        let predicate = store.predicateForReminders(in: lists)
        store.fetchReminders(matching: predicate) { [weak self] reminders in
            guard let self, let reminders else { return }
            var names = Set<String>()
            for reminder in reminders {
                names.formUnion(Self.hashtags(in: reminder.title ?? ""))
                names.formUnion(Self.hashtags(in: reminder.notes ?? ""))
            }
            let sorted = names.sorted()
            DispatchQueue.main.async {
                if self.reminderTags != sorted { self.reminderTags = sorted }
            }
        }
    }

    /// 从一段文字里取出所有 `#标签`。标签不能含空格，所以匹配到空白或下一个 `#` 为止。
    nonisolated static func hashtags(in text: String) -> [String] {
        guard text.contains("#") else { return [] }
        guard let regex = try? NSRegularExpression(pattern: "#([^\\s#]+)") else { return [] }
        let range = NSRange(text.startIndex..., in: text)
        return regex.matches(in: text, range: range).compactMap { match in
            guard let tokenRange = Range(match.range(at: 1), in: text) else { return nil }
            // 句尾的 `#标签，` 会把标点带进来，统一削掉。
            let name = String(text[tokenRange])
                .trimmingCharacters(in: CharacterSet(charactersIn: "，。,.、!！?？;；:：)]）}》\"'"))
            return name.isEmpty ? nil : name
        }
    }

    /// 把备注里的 `#标签` 抹掉，只留正文：标签已经单独存进 `TaskItem.tags`，
    /// 留在正文里会在本地任务详情重复出现一遍。
    nonisolated static func stripHashtags(_ text: String) -> String {
        guard text.contains("#") else { return text }
        guard let regex = try? NSRegularExpression(pattern: "#[^\\s#]+") else { return text }
        let range = NSRange(text.startIndex..., in: text)
        let replaced = regex.stringByReplacingMatches(in: text, range: range, withTemplate: "")
        return replaced
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
    }

    // MARK: - 开关

    func setEnabled(_ enabled: Bool, context: ModelContext) async {
        if enabled {
            await requestAccess()
            // 提醒事项与日历任一授权即可开启；只同步已授权的一侧。
            guard remindersGranted || calendarGranted else {
                statusMessage = "请在系统设置中允许提醒事项与日历权限"
                isEnabled = false
                UserDefaults.standard.set(false, forKey: Key.enabled)
                return
            }
            isEnabled = true
            UserDefaults.standard.set(true, forKey: Key.enabled)
            statusMessage = "同步已开启"
            syncIfNeeded(context: context)
        } else {
            isEnabled = false
            UserDefaults.standard.set(false, forKey: Key.enabled)
            statusMessage = "同步已关闭"
        }
    }

    // MARK: - 同步入口

    /// App 内数据变化时只推送本地改动到系统。
    /// 之前这里会顺带全量拉取全部提醒事项（真机上能阻塞主线程数秒），
    /// 是「创建任务后面板停留数秒」的根因；全量拉取只在系统数据变化 / 回到前台时做。
    ///
    /// **合并**：一次交互往往会连发好几条 `.flowTaskDataDidChange`（落库、重排、
    /// 建下一次重复任务各一条）。以前每条都单独走一轮推送，而每次推送里至少有一次
    /// `store.save(commit: true)` —— 那是同步写盘 + iCloud 回写，主线程上几十毫秒起步，
    /// 连做三次就是明显的「点一下要等一下」。现在合并成一次。
    private var pushWorkItem: DispatchWorkItem?

    func schedulePush(context: ModelContext, delay: Double = 0.5) {
        guard isEnabled, remindersGranted || calendarGranted else { return }
        pushWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.pushWorkItem = nil
            Perf.measure("同步：推送本地改动") {
                self.pushLocalChangesIfNeeded(context: context)
            }
        }
        pushWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
    }

    func pushLocalChangesIfNeeded(context: ModelContext) {
        guard isEnabled, remindersGranted || calendarGranted else { return }
        // 正在拉取（或刚有一轮还没收尾）：先记下来，等这一轮结束再推。
        // 直接插进去会让 `apply` 和 `push` 同时改同一批 TaskItem，最后一笔谁赢看运气。
        if isSyncing || reminderPullInFlight {
            pendingPushAfterPull = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
                self?.pushLocalChangesIfNeeded(context: context)
            }
            return
        }
        isSyncing = true
        pushLocalChanges(context: context)
        try? context.save()
        isSyncing = false
        lastSyncDate = Date()
    }

    func syncIfNeeded(context: ModelContext) {
        guard isEnabled, remindersGranted || calendarGranted else { return }
        cancelCatchUpPull()
        guard !isSyncing, !reminderPullInFlight else {
            scheduleCatchUpPull(context: context, after: 0.9)
            return
        }
        isSyncing = true
        Perf.measure("同步：推送本地改动（全量同步）") { pushLocalChanges(context: context) }
        if calendarGranted { Perf.measure("同步：拉取系统日程") { pullExternalEvents(context: context) } }
        try? context.save()
        pullRemindersThenFinish(context: context, status: "最近同步：")
    }

    /// 系统侧数据变化时由根视图调用
    func pullExternalChanges(context: ModelContext) {
        guard isEnabled, remindersGranted || calendarGranted else { return }
        cancelCatchUpPull()
        guard !isSyncing, !reminderPullInFlight else {
            scheduleCatchUpPull(context: context, after: 0.9)
            return
        }
        isSyncing = true
        if calendarGranted { Perf.measure("同步：拉取系统日程") { pullExternalEvents(context: context) } }
        try? context.save()
        pullRemindersThenFinish(context: context, status: "已从系统同步：")
    }

    /// `EKEventStoreChanged` 之后的统一入口。
    ///
    /// 自己刚 commit 完，系统也会立刻回一条 `EKEventStoreChanged`（回声）——那不是外部改动，
    /// 立即全量拉一遍纯属白做。但也不能像以前那样直接丢掉：万一这 2.5 秒的「回声窗口」里
    /// 别的设备 / 别的 App 也改了一笔，直接丢就会把它漏掉，表现就是「有时候同步慢半拍」。
    /// 所以：窗口内先不拉，把拉取推迟到窗口过后补一次；窗口外则照常立即拉。
    func pullExternalOrDefer(context: ModelContext) {
        guard isEnabled, remindersGranted || calendarGranted else { return }
        if isSelfTriggeredChange {
            // 窗口内先不拉（多半是自己 commit 的回声），窗口过后补一次。
            scheduleCatchUpPull(context: context, after: 1.6)
        } else if isSyncing || reminderPullInFlight {
            // 正在忙：这一条不能丢，等这一轮收尾再补拉。
            scheduleCatchUpPull(context: context, after: 0.6)
        } else {
            pullExternalChanges(context: context)
        }
    }

    /// 把「补拉」统一排到稍后，并保证同一时间只有一个待执行的补拉。
    ///
    /// 关键约束：**已排的那次只能提前，不能被往后推**。连续操作时每一条通知都想
    /// 「等 1.6 秒后再说」，如果每次都取消重排，外部改动就永远等不到。
    private func scheduleCatchUpPull(context: ModelContext, after seconds: Double) {
        let due = Date().addingTimeInterval(seconds)
        if catchUpPullWorkItem != nil, let existing = catchUpDueAt, existing <= due {
            // 已经有一次更早（或同样早）的补拉在排队，保持原计划。
            return
        }
        catchUpPullWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            self?.catchUpPullWorkItem = nil
            self?.catchUpDueAt = nil
            self?.pullExternalChanges(context: context)
        }
        catchUpPullWorkItem = item
        catchUpDueAt = due
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: item)
    }

    private func cancelCatchUpPull() {
        catchUpPullWorkItem?.cancel()
        catchUpPullWorkItem = nil
        catchUpDueAt = nil
    }

    /// 提醒事项的拉取是异步的：等 `fetchReminders` 真正回来、`apply` 完，
    /// 才把 `isSyncing` 放掉。以前在这里立刻放掉，两轮回调就能同时跑。
    private func pullRemindersThenFinish(context: ModelContext, status: String) {
        guard remindersGranted else {
            finishSyncCycle(context: context, status: status)
            return
        }
        pullExternalReminders(context: context) { [weak self] in
            self?.finishSyncCycle(context: context, status: status)
        }
    }

    private func finishSyncCycle(context: ModelContext, status: String) {
        if pendingPushAfterPull {
            pendingPushAfterPull = false
            pushLocalChanges(context: context)
            try? context.save()
        }
        isSyncing = false
        lastSyncDate = Date()
        statusMessage = "\(status)\(Date().shortTime)"
    }

    func deleteExternal(reminderID: String?, eventID: String?) {
        guard isEnabled else { return }
        if let reminderID,
           let reminder = store.calendarItem(withIdentifier: reminderID) as? EKReminder {
            try? store.remove(reminder, commit: true)
        }
        if let eventID,
           let event = store.event(withIdentifier: eventID) {
            try? store.remove(event, span: .thisEvent, commit: true)
        }
    }

    // MARK: - 系统日历日程（日历界面展示与编辑）

    /// 某一天的系统日历日程（全部日历）。
    func systemEvents(on date: Date) -> [EKEvent] {
        guard calendarGranted else { return [] }
        let start = calendar.startOfDay(for: date)
        guard let end = calendar.date(byAdding: .day, value: 1, to: start) else { return [] }
        let predicate = store.predicateForEvents(withStart: start, end: end, calendars: nil)
        return store.events(matching: predicate)
            .filter { !$0.isAllDay || !$0.title.isEmpty }
            .sorted { $0.startDate < $1.startDate }
    }

    /// 一段时间内的系统日程（整月的月历标记用）。
    ///
    /// 中国大陆节假日这类订阅日历也在里面 —— 它们基本都是全天事件，
    /// 所以月历上除了任务圆点，还能把「元旦 / 春节」这种日子标出来。
    func systemEvents(from start: Date, to end: Date) -> [EKEvent] {
        guard calendarGranted, end > start else { return [] }
        let predicate = store.predicateForEvents(withStart: start, end: end, calendars: nil)
        return store.events(matching: predicate)
            .filter { !$0.title.isEmpty }
            .sorted { $0.startDate < $1.startDate }
    }

    /// 修改系统日程（标题 / 时间），写回系统日历。
    func updateSystemEvent(id: String, title: String, start: Date, end: Date) -> Bool {
        guard calendarGranted, let event = store.event(withIdentifier: id) else { return false }
        event.title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        event.startDate = start
        event.endDate = max(end, start.addingTimeInterval(60))
        do {
            try store.save(event, span: .thisEvent, commit: true)
            noteLocalCommit()
            return true
        } catch {
            statusMessage = "日程保存失败：\(error.localizedDescription)"
            return false
        }
    }

    private func pushLocalChanges(context: ModelContext) {
        let descriptor = FetchDescriptor<TaskItem>(
            predicate: #Predicate<TaskItem> {
                $0.needsExternalSync == true && $0.externalSyncEnabled == true
            }
        )
        guard let tasks = try? context.fetch(descriptor) else { return }

        for task in tasks {
            let success: Bool
            switch task.externalTarget {
            case .reminder:
                // 提醒事项未授权时先跳过，保留待推送标记，等授权后再推。
                guard remindersGranted else { continue }
                if let eventID = task.calendarEventIdentifier,
                   let event = store.event(withIdentifier: eventID) {
                    try? store.remove(event, span: .thisEvent, commit: true)
                }
                task.calendarEventIdentifier = nil
                // 旧数据兜底：系统侧还带着重复规则、本地却没记下来（老版本同步进来的那批）。
                // 先把规则继承到本地，再往下推 —— 推送会把系统侧那份清掉，
                // 不先继承的话，两边就都不知道这条是重复任务了，完成一次以后再也不出现。
                if task.recurrence == nil,
                   let reminderID = task.reminderIdentifier,
                   let existing = store.calendarItem(withIdentifier: reminderID) as? EKReminder,
                   let inherited = recurrenceRule(from: existing) {
                    context.insert(inherited)
                    task.recurrence = inherited
                }
                success = pushReminder(task)
            case .calendar:
                // 日历未授权时先跳过，保留待推送标记。
                guard calendarGranted else { continue }
                if let reminderID = task.reminderIdentifier,
                   let reminder = store.calendarItem(withIdentifier: reminderID) as? EKReminder {
                    try? store.remove(reminder, commit: true)
                }
                task.reminderIdentifier = nil
                success = pushEvent(task)
            }
            task.needsExternalSync = !success
            if success {
                task.lastExternalSyncDate = Date()
            }
        }
    }

    // MARK: - 本地 -> 系统

    private func pushReminder(_ task: TaskItem) -> Bool {
        let reminder: EKReminder
        if let id = task.reminderIdentifier,
           let existing = store.calendarItem(withIdentifier: id) as? EKReminder {
            reminder = existing
        } else {
            // 优先按清单标识精确命中（共享清单 / 同名清单必需），
            // 其次按名字，最后系统默认清单，最后才新建 FlowTask 清单。
            let list = reminderList(forIdentifier: task.sourceListIdentifier)
                ?? reminderList(for: task.sourceListName)
                ?? store.defaultCalendarForNewReminders()
                ?? flowTaskList()
            guard let list else { return false }
            reminder = EKReminder(eventStore: store)
            reminder.calendar = list
        }

        // 清单在 App 内被切换时，把提醒事项移动到对应清单。
        if let desired = reminderList(forIdentifier: task.sourceListIdentifier)
            ?? reminderList(for: task.sourceListName),
           desired.calendarIdentifier != reminder.calendar?.calendarIdentifier {
            reminder.calendar = desired
        }

        reminder.title = task.title
        reminder.notes = notes(for: task)
        // 重复由 App 自己管：每完成一次，本地生成下一次并单独推送。
        //
        // 系统侧这条提醒不能带重复规则 —— 一旦带上，在提醒事项里勾完成，
        // iOS 会自动把「下一次」那条提醒建出来；它带着一个新标识回到 App 里，
        // 就多出一条同名同时间的一次性任务（1.73 里那个偶发的幽灵任务）。
        if reminder.recurrenceRules?.isEmpty == false {
            reminder.recurrenceRules = nil
        }
        reminder.isCompleted = task.isCompleted
        reminder.completionDate = task.completedDate
        // 紧急任务在系统提醒事项里体现为最高优先级；旗标退化为中优先级 + 备注标记。
        // EventKit 没有公开的 flag / urgent 写入接口，这是目前唯一能写进系统的等价表现。
        if task.isUrgent {
            reminder.priority = 1
        } else if task.isFlagged {
            reminder.priority = min(priorityValue(task.priority), 5)
            if reminder.priority == 0 { reminder.priority = 5 }
        } else {
            reminder.priority = priorityValue(task.priority)
        }

        var alarms: [EKAlarm] = []
        if let due = task.dueDate {
            reminder.dueDateComponents = calendar.dateComponents(
                [.year, .month, .day, .hour, .minute],
                from: due
            )
            if task.reminderEnabled {
                let fireDate = due.addingTimeInterval(-Double(task.reminderMinutesBefore) * 60)
                alarms.append(EKAlarm(absoluteDate: fireDate))
            }
            // 紧急任务额外挂一个到点即刻响铃的闹钟，尽量接近系统的 Urgent 行为。
            if task.isUrgent,
               !(task.reminderEnabled && task.reminderMinutesBefore == 0) {
                alarms.append(EKAlarm(absoluteDate: due))
            }
        } else {
            reminder.dueDateComponents = nil
        }

        // 系统提醒事项风格的地理围栏：到达 / 离开时提醒
        if task.hasLocation,
           let latitude = task.locationLatitude,
           let longitude = task.locationLongitude {
            let structured = EKStructuredLocation(title: task.locationTitle ?? "位置")
            structured.geoLocation = CLLocation(latitude: latitude, longitude: longitude)
            structured.radius = max(100, task.locationRadius)
            let geoAlarm = EKAlarm()
            geoAlarm.structuredLocation = structured
            geoAlarm.proximity = task.locationTrigger == .arrive ? .enter : .leave
            alarms.append(geoAlarm)
        }
        reminder.alarms = alarms

        do {
            try store.save(reminder, commit: true)
            noteLocalCommit()
            task.reminderIdentifier = reminder.calendarItemIdentifier
            let info = listInfo(for: reminder.calendar)
            task.sourceListName = info.name
            task.sourceColorHex = info.colorHex
            task.sourceListIdentifier = reminder.calendar?.calendarIdentifier
            return true
        } catch {
            statusMessage = "提醒事项同步失败：\(error.localizedDescription)"
            return false
        }
    }

    private func pushEvent(_ task: TaskItem) -> Bool {
        guard let due = task.dueDate else {
            if let id = task.calendarEventIdentifier,
               let event = store.event(withIdentifier: id) {
                try? store.remove(event, span: .thisEvent, commit: true)
            }
            task.calendarEventIdentifier = nil
            return true
        }

        let event: EKEvent
        if let id = task.calendarEventIdentifier,
           let existing = store.event(withIdentifier: id) {
            event = existing
        } else {
            // 用户在「写入位置 → 系统清单」里选的日历要真的生效；
            // 没选 / 找不到才退回专用的 FlowTask 日历。
            guard let targetCalendar = eventCalendar(for: task) ?? flowTaskCalendar() else { return false }
            event = EKEvent(eventStore: store)
            event.calendar = targetCalendar
        }

        event.title = task.title
        event.notes = notes(for: task)
        event.startDate = due
        let minutes = 30
        event.endDate = due.addingTimeInterval(Double(minutes) * 60)
        event.alarms = task.reminderEnabled
            ? [EKAlarm(relativeOffset: -Double(task.reminderMinutesBefore) * 60)]
            : []

        do {
            try store.save(event, span: .thisEvent, commit: true)
            noteLocalCommit()
            task.calendarEventIdentifier = event.eventIdentifier
            let info = listInfo(for: event.calendar)
            task.sourceListName = info.name
            task.sourceColorHex = info.colorHex
            task.sourceListIdentifier = event.calendar?.calendarIdentifier
            return true
        } catch {
            statusMessage = "日历同步失败：\(error.localizedDescription)"
            return false
        }
    }

    // MARK: - 系统 -> 本地

    /// 拉取所有提醒事项清单。
    ///
    /// `completion` 一定会在**主线程、且 apply 已经跑完之后**调用一次 ——
    /// 上层的 `isSyncing` 要靠它收尾，不能再像以前那样「发出请求就当同步完了」。
    private func pullExternalReminders(
        context: ModelContext,
        completion: (() -> Void)? = nil
    ) {
        guard remindersGranted else {
            completion?()
            return
        }
        // 同一时间只允许一轮 fetchReminders：两次 apply 交错会把同一条提醒导入两遍。
        guard !reminderPullInFlight else {
            completion?()
            return
        }
        // 拉取所有提醒事项清单，按清单名称与颜色区分展示
        let lists = store.calendars(for: .reminder)
        guard !lists.isEmpty else {
            completion?()
            return
        }
        reminderPullInFlight = true
        reminderPullGeneration += 1
        let generation = reminderPullGeneration
        let predicate = store.predicateForReminders(in: lists)
        store.fetchReminders(matching: predicate) { [weak self] reminders in
            guard let self else { return }
            DispatchQueue.main.async {
                guard generation == self.reminderPullGeneration else { return }
                // 让可能还挂着的超时兜底失效。
                self.reminderPullGeneration += 1
                if let reminders {
                    self.apply(reminders: reminders, context: context)
                } else {
                    CrashLog.step("同步：fetchReminders 返回空（可能读取权限被关）")
                }
                self.reminderPullInFlight = false
                self.lastReminderPullAt = Date()
                completion?()
            }
        }
        // EventKit 的 fetch 回调极少数情况下不回来（存储被系统锁住 / 权限刚被改）。
        // 不兜底的话 `isSyncing` 会永久为 true，之后所有同步都静默不跑。
        DispatchQueue.main.asyncAfter(deadline: .now() + 20) { [weak self] in
            guard let self,
                  generation == self.reminderPullGeneration,
                  self.reminderPullInFlight else { return }
            self.reminderPullGeneration += 1
            self.reminderPullInFlight = false
            CrashLog.step("同步：fetchReminders 超时，强制收尾")
            completion?()
        }
    }

    private func apply(reminders: [EKReminder], context: ModelContext) {
        let start = Perf.begin()
        let descriptor = FetchDescriptor<TaskItem>()
        var local = (try? context.fetch(descriptor)) ?? []

        // 标签按名字复用：一次导入里同名的 `#标签` 只建一条 Tag 记录。
        var tagCache: [String: Tag] = [:]
        for tag in (try? context.fetch(FetchDescriptor<Tag>())) ?? [] {
            tagCache[tag.name] = tag
        }
        func resolvedTags(_ names: [String]) -> [Tag] {
            names.map { name in
                if let existing = tagCache[name] { return existing }
                let created = Tag(name: name)
                context.insert(created)
                tagCache[name] = created
                return created
            }
        }

        /// 「提前几分钟提醒」没有可以在提醒事项里写明的位置，只能从系统闹钟的绝对时间反推：
        /// A 那边设「截止前 10 分钟」，写进 EKAlarm 的就是 `due - 10min`；
        /// B 这边读回来同样能算出 10。不然共享清单里的任务在 B 手机上会变成「到点才响」，
        /// 和 A 那边差出一截（紧急任务尤其明显）。
        func leadMinutes(for reminder: EKReminder, due: Date?) -> Int? {
            guard let due,
                  let earliest = reminder.alarms?.compactMap({ $0.absoluteDate }).min(),
                  earliest < due else { return nil }
            let minutes = Int((due.timeIntervalSince(earliest) / 60).rounded())
            return min(7 * 24 * 60, max(0, minutes))
        }

        // 系统提醒事项里被删除的任务，App 内同步移除。
        mirrorDeletions(
            externalIDs: Set(reminders.map { $0.calendarItemIdentifier }),
            entity: .reminder,
            context: context
        )
        // 上面这一步会 `context.delete` 掉几条。`local` 里那些对象此刻已经失效，
        // 而下面的循环还要读它们的属性（重名判断里的 `recurrence` / `title` / `dueDate`）——
        // SwiftData 对已删除的模型取属性会直接 trap（真机上就是 SIGTRAP 闪退，
        // 日志里只能看到一条信号名）。这里重取一份，只留还活着的。
        local = (try? context.fetch(descriptor)) ?? []

        for reminder in reminders {
            let identifier = reminder.calendarItemIdentifier
            let note = reminder.notes ?? ""
            let notedFlag = note.contains("[星标]")
            let notedUrgent = note.contains("[紧急]")
            // 备注标记是跨端主载体；同时尽力读取系统私有旗标/紧急状态（读不到自动降级）。
            let flagged = notedFlag || (reminder.ft_flagged ?? false)
            let urgent = notedUrgent || (reminder.ft_urgent ?? false)
            // 标签就是标题 / 备注里的 `#词`。
            let hashtags = Self.hashtags(in: (reminder.title ?? "") + "\n" + note)
            // 老版本把标签写成「标签：a, b」这一行；那一行没有对应标签记录也不会被误删。
            let usesLegacyTagLine = note.components(separatedBy: .newlines)
                .contains { $0.trimmingCharacters(in: .whitespaces).hasPrefix("标签：") }
            if let task = local.first(where: { $0.reminderIdentifier == identifier }) {
                // 本地有待推送改动时，外部变更不覆盖本地，保留推送标记
                if task.needsExternalSync { continue }
                task.title = reminder.title
                task.note = cleanNote(reminder.notes)
                task.isCompleted = reminder.isCompleted
                task.completedDate = reminder.completionDate
                if let components = reminder.dueDateComponents,
                   let date = calendar.date(from: components) {
                    task.dueDate = date
                } else {
                    // 对方把截止时间删了：本地也要跟着清掉，否则会一直挂着一个
                    // 系统里已经不存在的「逾期」。
                    task.dueDate = nil
                }
                // 系统里闹钟被删掉 / 加上，本地也要跟着变；否则 B 这边会一直以为
                // 自己该提醒，重新排一条本地通知，A 那边却早就取消了。
                task.reminderEnabled = reminder.alarms?.isEmpty == false
                if let lead = leadMinutes(for: reminder, due: task.dueDate) {
                    task.reminderMinutesBefore = lead
                }
                task.isUrgent = urgent
                task.isFlagged = flagged
                task.priority = priority(from: reminder.priority)
                // 空标签不覆盖：避免老数据（备注里还是「标签：」）被一次性清空。
                if !hashtags.isEmpty {
                    task.tags = resolvedTags(hashtags)
                } else if !usesLegacyTagLine {
                    task.tags = []
                }
                let info = listInfo(for: reminder.calendar)
                task.sourceListName = info.name
                task.sourceColorHex = info.colorHex
                task.sourceListIdentifier = reminder.calendar?.calendarIdentifier
                task.lastExternalSyncDate = Date()
                // 系统侧带了重复规则、本地还没有：补上。
                // 这是「同样是每日重复，有的任务显示循环、有的不显示」的另一半原因 ——
                // 从提醒事项同步进来的那批，本地一直没建规则。只补不删，避免两端来回抖。
                if task.recurrence == nil, let rule = recurrenceRule(from: reminder) {
                    context.insert(rule)
                    task.recurrence = rule
                }
            } else {
                let importDue = reminder.dueDateComponents.flatMap { calendar.date(from: $0) }

                // 同一条重复任务在系统侧有时会留下两条：一条已完成的历史、一条「下一次」。
                // 只按 identifier 认亲的话，后者会被当成新任务再建一条 ——
                // 表现就是格子里多出一条同名同时间、却没有循环标记的任务。
                // 这里只拦「本地已有同名重复任务、且落在同一天」的情况，普通同名任务不受影响。
                var duplicateOfRecurring = false
                if let importDue {
                    duplicateOfRecurring = local.contains { other in
                        guard let otherRecurrence = other.recurrence,
                              other.reminderIdentifier != nil,
                              other.title == reminder.title,
                              let otherDue = other.dueDate else { return false }
                        // 同一天的重名：系统里留着的那条副本。
                        if calendar.isDate(otherDue, inSameDayAs: importDue) { return true }
                        // 系统把「下一次」也建出来了：本地自己生成的那条正好落在这一天，
                        // 说明这条提醒只是同一个日子的另一份，不该再建一条。
                        let expected = RecurrenceService.nextDate(from: otherDue, rule: otherRecurrence)
                        return calendar.isDate(expected, inSameDayAs: importDue)
                    }
                }
                if duplicateOfRecurring { continue }

                let importedRule = recurrenceRule(from: reminder)
                if let importedRule { context.insert(importedRule) }
                let task = TaskItem(
                    title: reminder.title,
                    note: cleanNote(reminder.notes),
                    isCompleted: reminder.isCompleted,
                    completedDate: reminder.completionDate,
                    dueDate: importDue,
                    reminderEnabled: reminder.alarms?.isEmpty == false,
                    reminderMinutesBefore: leadMinutes(for: reminder, due: importDue) ?? 0,
                    priority: priority(from: reminder.priority),
                    tags: resolvedTags(hashtags),
                    recurrence: importedRule,
                    isFlagged: flagged,
                    isUrgent: urgent,
                    reminderIdentifier: identifier,
                    needsExternalSync: false,
                    lastExternalSyncDate: Date(),
                    sourceListName: listInfo(for: reminder.calendar).name,
                    sourceColorHex: listInfo(for: reminder.calendar).colorHex,
                    sourceListIdentifier: reminder.calendar?.calendarIdentifier
                )
                context.insert(task)
                // 同一批里再来一条同名同日的重复提醒时，也要被上面的判断拦住。
                local.append(task)
            }
        }
        try? context.save()
        // 从这里进来的任务（尤其是**共享清单里别人新建的**）没走过本地的新建 / 改期动作，
        // 所以从来没人给它们排过全屏闹钟 —— 现象就是「B 看到是紧急、也收到普通通知，
        // 但到点没有全屏闹钟」。闹钟是本机各排一条，这里补一轮对账。
        Perf.measure("同步：全屏闹钟对账") {
            UrgentAlarmService.reconcile(context: context)
        }
        // 从系统拉进来的任务（共享清单里别人建的）没走过本地「新建 / 改期」，
        // 本地通知也不会自己排上。通知 RootView 重算一次窗口，B 这边才不会只有闹钟、
        // 没有普通的提前提醒。
        NotificationCenter.default.post(name: .flowTaskExternalTasksImported, object: nil)
        // 导入完成后标签集合可能变了，让创建面板的下一次弹出拿到最新的一份。
        tagsScannedAt = nil
        Perf.end("同步：应用 \(reminders.count) 条提醒事项", since: start, threshold: 0.12)
        CrashLog.step("同步：提醒事项已应用（\(reminders.count) 条 / 本地 \(local.count) 条）")
    }

    /// 提醒事项里的重复规则 → 本地规则。
    ///
    /// 只认「每天 / 每周 / 每月 / 每年」四档：本地没有「每两周」「每月最后一个周五」这种档位，
    /// 生搬硬套会让日期算错，所以宁可当不重复，也不要算出一个错的日子。
    private func recurrenceRule(from reminder: EKReminder) -> RecurrenceRule? {
        guard let rule = reminder.recurrenceRules?.first else { return nil }
        let frequency: RecurrenceFrequency
        switch rule.frequency {
        case .daily: frequency = .daily
        case .weekly: frequency = .weekly
        case .monthly: frequency = .monthly
        case .yearly: frequency = .yearly
        default: return nil
        }
        // EKWeekday 与本地约定一致：1 = 周日 … 7 = 周六。
        let weekdays = rule.daysOfTheWeek?.map { $0.dayOfTheWeek.rawValue } ?? []
        let dayOfMonth = rule.daysOfTheMonth?.first?.intValue ?? 1
        return RecurrenceRule(
            frequency: frequency,
            interval: max(1, rule.interval),
            weekdays: weekdays,
            dayOfMonth: dayOfMonth
        )
    }

    /// 系统侧已经不存在的条目，在本地做镜像删除。
    /// 只删「来自系统同步、没有本地待推送改动」的任务，并用 EventKit 二次确认，
    /// 避免拉取结果不完整或刚创建还没推送时被误删。
    private func mirrorDeletions(
        externalIDs: Set<String>,
        entity: ExternalTarget,
        context: ModelContext
    ) {
        let descriptor = FetchDescriptor<TaskItem>()
        guard let local = try? context.fetch(descriptor) else { return }
        for task in local {
            // 待推送的任务一般不因为「系统里没有」就删掉：它可能正要推上去。
            // 但**已完成**的除外 —— 完成态已经落库，用户又在提醒事项里把对应那条删了，
            // 就是明确不要了；不删的话它会一直挂在 App 里显示已完成（1.73 反馈的那条）。
            guard !task.needsExternalSync || task.isCompleted, task.externalTarget == entity else { continue }
            let identifier: String?
            switch entity {
            case .reminder: identifier = task.reminderIdentifier
            case .calendar: identifier = task.calendarEventIdentifier
            }
            guard let identifier, !identifier.isEmpty, !externalIDs.contains(identifier) else { continue }
            let stillExists: Bool
            switch entity {
            case .reminder: stillExists = store.calendarItem(withIdentifier: identifier) != nil
            case .calendar: stillExists = store.event(withIdentifier: identifier) != nil
            }
            guard !stillExists else { continue }
            removeMirrored(task, context: context)
        }
    }

    private func removeMirrored(_ task: TaskItem, context: ModelContext) {
        UNUserNotificationCenter.current().removePendingNotificationRequests(
            withIdentifiers: [task.uuid.uuidString]
        )
        UrgentAlarmService.cancel(for: task)
        LocationReminderService.cancel(for: task)
        // 不广播删除通知：系统侧条目已经不存在，无需再反向删除一次。
        // 先登记再删：`apply` 之后紧跟着 save + 视图刷新，中间那个窗口里
        // 任何一次 body 求值读到这条都会 SIGTRAP（见 `DeadModels`）。
        DeadModels.bury(task)
        context.delete(task)
    }

    private func pullExternalEvents(context: ModelContext) {
        // 只拉「App 自己管的」日历：专用的 FlowTask 日历 + 本地任务明确选过的日历。
        // 以前只拉 FlowTask 日历 —— 用户在「写入位置」里选了别的日历，
        // 写进去的日程就永远拉不回来，看起来就是「日历双向同步只通一半」。
        var targets: [EKCalendar] = []
        var seen = Set<String>()
        func add(_ cal: EKCalendar?) {
            guard let cal, seen.insert(cal.calendarIdentifier).inserted else { return }
            targets.append(cal)
        }
        add(existingFlowTaskCalendar())
        let local = (try? context.fetch(FetchDescriptor<TaskItem>())) ?? []
        for task in local where task.externalTarget == .calendar {
            if let id = task.sourceListIdentifier {
                add(eventCalendar(identifier: id))
            }
            if let name = task.sourceListName {
                add(eventCalendar(named: name))
            }
        }
        guard !targets.isEmpty else { return }

        let start = calendar.date(byAdding: .month, value: -1, to: Date()) ?? Date()
        let end = calendar.date(byAdding: .year, value: 1, to: Date()) ?? Date()
        let predicate = store.predicateForEvents(withStart: start, end: end, calendars: targets)
        let events = store.events(matching: predicate)
        apply(events: events, context: context)
    }

    private func apply(events: [EKEvent], context: ModelContext) {
        let descriptor = FetchDescriptor<TaskItem>()
        var local = (try? context.fetch(descriptor)) ?? []

        mirrorDeletions(
            externalIDs: Set(events.map { $0.eventIdentifier }),
            entity: .calendar,
            context: context
        )
        // 同 `apply(reminders:)`：镜像删除之后旧数组里的对象已经失效，
        // 下面按 `calendarEventIdentifier` 认亲时读它们会 trap。
        local = (try? context.fetch(descriptor)) ?? []

        for event in events {
            let identifier = event.eventIdentifier
            if let task = local.first(where: { $0.calendarEventIdentifier == identifier }) {
                if task.needsExternalSync { continue }
                task.title = event.title
                task.note = cleanNote(event.notes)
                task.isUrgent = (event.notes ?? "").contains("[紧急]")
                task.isFlagged = (event.notes ?? "").contains("[星标]")
                task.dueDate = event.startDate
                task.estimatedMinutes = max(0, Int(event.endDate.timeIntervalSince(event.startDate) / 60))
                task.reminderEnabled = event.alarms?.isEmpty == false
                if let alarm = event.alarms?.first {
                    // 相对闹钟：relativeOffset 为负（提前）；绝对闹钟：用开始时间反推。
                    let secondsBefore: TimeInterval
                    if let absolute = alarm.absoluteDate {
                        secondsBefore = event.startDate.timeIntervalSince(absolute)
                    } else {
                        secondsBefore = -alarm.relativeOffset
                    }
                    task.reminderMinutesBefore = min(
                        7 * 24 * 60,
                        max(0, Int((secondsBefore / 60).rounded()))
                    )
                }
                let info = listInfo(for: event.calendar)
                task.sourceListName = info.name
                task.sourceColorHex = info.colorHex
                task.sourceListIdentifier = event.calendar?.calendarIdentifier
                task.lastExternalSyncDate = Date()
            } else {
                let lead: Int = {
                    guard let alarm = event.alarms?.first else { return 0 }
                    let secondsBefore = alarm.absoluteDate.map {
                        event.startDate.timeIntervalSince($0)
                    } ?? -alarm.relativeOffset
                    return min(7 * 24 * 60, max(0, Int((secondsBefore / 60).rounded())))
                }()
                let task = TaskItem(
                    title: event.title.isEmpty ? "新日程" : event.title,
                    note: cleanNote(event.notes),
                    dueDate: event.startDate,
                    reminderEnabled: event.alarms?.isEmpty == false,
                    reminderMinutesBefore: lead,
                    estimatedMinutes: max(0, Int(event.endDate.timeIntervalSince(event.startDate) / 60)),
                    isFlagged: (event.notes ?? "").contains("[星标]"),
                    isUrgent: (event.notes ?? "").contains("[紧急]"),
                    calendarEventIdentifier: identifier,
                    needsExternalSync: false,
                    lastExternalSyncDate: Date(),
                    sourceListName: listInfo(for: event.calendar).name,
                    sourceColorHex: listInfo(for: event.calendar).colorHex,
                    sourceListIdentifier: event.calendar?.calendarIdentifier,
                    externalTarget: .calendar
                )
                context.insert(task)
            }
        }
        try? context.save()
        UrgentAlarmService.reconcile(context: context)
        NotificationCenter.default.post(name: .flowTaskExternalTasksImported, object: nil)
    }

    // MARK: - 清单与颜色

    private func reminderList(for name: String?) -> EKCalendar? {
        guard let name, !name.isEmpty else { return nil }
        return store.calendars(for: .reminder).first { $0.title == name }
    }

    private func reminderList(forIdentifier identifier: String?) -> EKCalendar? {
        guard let identifier, !identifier.isEmpty else { return nil }
        return store.calendars(for: .reminder).first { $0.calendarIdentifier == identifier }
    }

    /// 任务应该写进哪个系统日历：标识优先，其次名字。
    private func eventCalendar(for task: TaskItem) -> EKCalendar? {
        eventCalendar(identifier: task.sourceListIdentifier)
            ?? eventCalendar(named: task.sourceListName)
    }

    private func eventCalendar(identifier: String?) -> EKCalendar? {
        guard let identifier, !identifier.isEmpty else { return nil }
        return store.calendars(for: .event).first { $0.calendarIdentifier == identifier }
    }

    private func eventCalendar(named name: String?) -> EKCalendar? {
        guard let name, !name.isEmpty else { return nil }
        return store.calendars(for: .event).first { $0.title == name }
    }

    /// 只看已经存在的专用日历，不顺手新建 —— 拉取路径不该有写副作用。
    private func existingFlowTaskCalendar() -> EKCalendar? {
        store.calendars(for: .event).first { $0.title == listName }
    }

    private func listInfo(for calendar: EKCalendar?) -> (name: String?, colorHex: String?) {
        guard let calendar else { return (nil, nil) }
        return (calendar.title, calendar.safeColorHex)
    }

    // MARK: - 专用容器

    private func flowTaskList() -> EKCalendar? {
        if let existing = store.calendars(for: .reminder).first(where: { $0.title == listName }) {
            return existing
        }
        guard let source = store.sources.first(where: { $0.sourceType == .local }) ?? store.sources.first else {
            return nil
        }
        let list = EKCalendar(for: .reminder, eventStore: store)
        list.title = listName
        list.source = source
        do {
            try store.saveCalendar(list, commit: true)
            return list
        } catch {
            statusMessage = "创建提醒事项清单失败：\(error.localizedDescription)"
            return nil
        }
    }

    private func flowTaskCalendar() -> EKCalendar? {
        if let existing = store.calendars(for: .event).first(where: { $0.title == listName }) {
            return existing
        }
        let newCalendar = EKCalendar(for: .event, eventStore: store)
        newCalendar.title = listName
        newCalendar.source = store.defaultCalendarForNewEvents?.source ?? store.sources.first
        do {
            try store.saveCalendar(newCalendar, commit: true)
            return newCalendar
        } catch {
            statusMessage = "创建日历失败：\(error.localizedDescription)"
            return nil
        }
    }

    private func priorityValue(_ priority: Priority) -> Int {
        switch priority {
        case .high: return 1
        case .medium: return 5
        case .low: return 9
        case .none: return 0
        }
    }

    private func priority(from value: Int) -> Priority {
        switch value {
        case 1: return .high
        case 5: return .medium
        case 9: return .low
        default: return .none
        }
    }

    private func cleanNote(_ raw: String?) -> String {
        guard let raw else { return "" }
        let body = raw.components(separatedBy: .newlines)
            .filter { line in
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                return trimmed != "[紧急]"
                    && trimmed != "[星标]"
                    && !trimmed.hasPrefix("标签：")
                    && trimmed != "子任务："
                    && !trimmed.hasPrefix("○ ")
                    && !trimmed.hasPrefix("✓ ")
            }
            .joined(separator: "\n")
        // 备注里的 `#标签` 在提醒事项里是原生标签，回到本地时由 tags 承载，正文里不再保留。
        return Self.stripHashtags(body)
    }

    private func notes(for task: TaskItem) -> String {
        var lines: [String] = []
        if !task.note.isEmpty { lines.append(task.note) }
        if task.isUrgent { lines.append("[紧急]") }
        if task.isFlagged { lines.append("[星标]") }
        // 标签写成 `#标签`：提醒事项会把它识别成系统标签（标签浏览器、智能列表都能用），
        // 这也是第三方 App 写标签的唯一合法途径 —— Apple 没有提供标签 API。
        if !task.tags.isEmpty {
            lines.append(task.tags.map { "#\($0.name)" }.joined(separator: " "))
        }
        if !task.subtasks.isEmpty {
            lines.append("子任务：")
            lines.append(contentsOf: task.subtasks.map { "\($0.isCompleted ? "✓" : "○") \($0.title)" })
        }
        return lines.joined(separator: "\n")
    }
}

// MARK: - 日历颜色兜底

extension EKCalendar {
    /// 少数日历（典型的「生日」日历、部分订阅日历）的 `cgColor` 是 nil。
    /// 直接 `UIColor(cgColor:)` 给 nil 会当场崩，这里统一给一个中性兜底色。
    var safeColorHex: String {
        guard let cgColor else { return "#8E8E93" }
        return UIColor(cgColor: cgColor).hexString
    }

    var safeUIColor: UIColor {
        guard let cgColor else { return UIColor.systemGray }
        return UIColor(cgColor: cgColor)
    }
}
