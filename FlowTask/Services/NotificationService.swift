import Foundation
import SwiftData
import UserNotifications
import UIKit

extension Notification.Name {
    static let flowTaskCompleteReminder = Notification.Name("flowTask.completeReminder")
    static let flowTaskSnoozeReminder = Notification.Name("flowTask.snoozeReminder")
}

/// 系统对每个 App 的待发本地通知有 **64 条硬上限**，超出的会被静默丢弃（不报错、不提示）。
///
/// 这就是「把未完成的紧急任务拖到别的日期后，到点完全不提醒」的根因：
/// 以前是「谁改期就只排谁」，任务一多，队列最远的那条正好被系统丢掉，
/// 而 App 这边以为自己排上了，于是推送和闹钟双双静默。
/// 留 4 条余量给系统自己的（以及地理围栏通知）。
enum NotificationBudget {
    static let maxPending = 60
}

/// 诊断用：把「应该排几条 / 系统里真的有几条」摆出来，不再靠猜。
struct ReminderAudit {
    struct Item: Identifiable {
        let id: String
        let title: String
        let fireDate: Date
        let isUrgent: Bool
        /// 系统里真的有这条待发通知吗。
        let pending: Bool
        /// 这条紧急任务在本机有没有挂着全屏闹钟。
        let alarmArmed: Bool
    }

    var pendingCount = 0
    var wantedCount = 0
    var items: [Item] = []
    var alarmAuthorized = false
    var alarmStateText = ""
    /// 应排闹钟的紧急任务条数 / 本机真的挂着的条数。
    var urgentTotal = 0
    var urgentArmed = 0
    var lastError: String?

    var overflow: Int { max(0, wantedCount - NotificationBudget.maxPending) }
}

final class NotificationService: NSObject, ObservableObject {
    static let categoryIdentifier = "FLOWTASK_REMINDER"
    static let completeAction = "FLOWTASK_COMPLETE"
    static let snoozeAction = "FLOWTASK_SNOOZE"

    @Published private(set) var authorizationGranted = false
    /// 上一次窗口重排后真正排上的条数 / 因预算被丢掉的条数。给诊断页看。
    @Published private(set) var scheduledWindowCount = 0
    @Published private(set) var droppedByBudget = 0
    /// 最近一次调度失败（系统拒绝 add 时才会有值）。
    @Published private(set) var lastErrorMessage: String?

    override init() {
        super.init()
        // 只挂 delegate：冷启动时「点通知进 App」的回调要在启动阶段就有人接，
        // 这一步只是一次属性赋值。注册分类 / 查授权这类会跟系统来回的调用
        // 放到首帧之后的 `prepare()`。
        UNUserNotificationCenter.current().delegate = self
    }

    /// 首帧之后调用：注册快捷操作分类、刷新授权状态。
    func prepare() {
        registerCategory()
        refreshAuthorization()
    }

    // MARK: 权限

    func refreshAuthorization() {
        UNUserNotificationCenter.current().getNotificationSettings { [weak self] settings in
            DispatchQueue.main.async {
                self?.authorizationGranted = settings.authorizationStatus == .authorized
            }
        }
    }

    func requestAuthorization() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .badge, .sound]) { [weak self] granted, error in
            if let error = error {
                print("通知权限申请失败: \(error.localizedDescription)")
            }
            DispatchQueue.main.async {
                self?.authorizationGranted = granted
            }
        }
    }

    /// 还没问过才弹系统授权框。
    ///
    /// 给「详情页里临时开一条提醒」这种没有 `NotificationService` 实例的地方用：
    /// 以前里程碑提醒直接被放进待触发队列，但用户从没被问过通知权限，
    /// 到点什么都不会响，看起来就是「提醒没生效」。
    static func requestAuthorizationIfNeeded() {
        UNUserNotificationCenter.current().getNotificationSettings { settings in
            guard settings.authorizationStatus == .notDetermined else { return }
            UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .badge, .sound]) { _, error in
                if let error = error {
                    print("通知权限申请失败: \(error.localizedDescription)")
                }
            }
        }
    }

    private func registerCategory() {
        let complete = UNNotificationAction(
            identifier: Self.completeAction,
            title: "完成",
            options: [.foreground]
        )
        let snooze = UNNotificationAction(
            identifier: Self.snoozeAction,
            title: "10 分钟后再提醒",
            options: []
        )
        let category = UNNotificationCategory(
            identifier: Self.categoryIdentifier,
            actions: [complete, snooze],
            intentIdentifiers: [],
            options: []
        )
        UNUserNotificationCenter.current().setNotificationCategories([category])
    }

    // MARK: 调度

    func schedule(for task: TaskItem) {
        guard task.reminderEnabled, let due = task.dueDate else { return }
        guard fireDate(for: task) > Date() else { return }
        enqueue(task, due: due)
    }

    /// 触发时刻 = 截止时刻 - 提前分钟数。集中在一处算，排程和诊断不会算出两个答案。
    private func fireDate(for task: TaskItem) -> Date {
        let due = task.dueDate ?? Date()
        return Calendar.current.date(
            byAdding: .minute,
            value: -task.reminderMinutesBefore,
            to: due
        ) ?? due
    }

    private func enqueue(_ task: TaskItem, due: Date) {
        let fireDate = Calendar.current.date(
            byAdding: .minute,
            value: -task.reminderMinutesBefore,
            to: due
        ) ?? due

        let content = UNMutableNotificationContent()
        // 标题放任务名、正文放时间。
        //
        // 以前反过来（标题「任务提醒」、正文只有任务名）：锁屏上第一行看起来
        // 像是 App 名字，而且完全看不出这条提醒是几点的事 —— 用户得回 App 里找。
        content.title = task.title
        content.body = reminderBody(for: task)
        content.sound = SoundLibrary.shared.selectedSound
        content.categoryIdentifier = Self.categoryIdentifier
        content.userInfo = ["taskID": task.uuid.uuidString]

        let components = Calendar.current.dateComponents(
            [.year, .month, .day, .hour, .minute],
            from: fireDate
        )
        let trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: false)
        let request = UNNotificationRequest(
            identifier: task.uuid.uuidString,
            content: content,
            trigger: trigger
        )

        // 以前这里只 print，真机上看不到 —— 加上诊断页就能看见到底是谁被系统拒了。
        //
        // 先把标题取成字符串：add 的回调落在后台队列，那里再碰 SwiftData 对象不安全。
        let title = task.title
        let stamp = fireDate.chineseFullDate
        UNUserNotificationCenter.current().add(request) { [weak self] error in
            guard let error else { return }
            CrashLog.step("通知调度失败 \(title)：\(error.localizedDescription)")
            DispatchQueue.main.async {
                self?.lastErrorMessage = "\(stamp) · \(title)：\(error.localizedDescription)"
            }
        }
    }

    /// 通知正文：把「这条提醒是几点的、提前了多久」直接写在锁屏上。
    ///
    /// - 有具体时间：`今天 20:00`（跨年时带年份，其它日子带月日）
    /// - 只有日期没有钟点：`今天 全天`
    /// - 提前提醒：后面再补一句 `提前 10 分钟`，这样到点没响也能立刻看出是自己设的提前量
    private func reminderBody(for task: TaskItem) -> String {
        guard let due = task.dueDate else { return "" }
        var text = due.isDateOnly ? "\(due.friendlyDescription) 全天" : due.friendlyDescription
        if task.reminderMinutesBefore > 0 {
            text += "（提前 \(task.reminderMinutesBefore) 分钟）"
        }
        return text
    }

    // MARK: 全窗口重排

    /// 按预算重排**所有**任务的提醒。
    ///
    /// 为什么不能只排「刚改期的那一条」：系统只保留最近 64 条待发通知，
    /// 谁在窗口外谁就被丢掉，而客户端完全感知不到。改期到更远日期时最容易被挤掉，
    /// 现象就是「到点一声不响」。这里一次性把整个窗口按优先级重排：
    ///
    /// 1. **紧急任务先占位** —— 用户最在意的那类，永远不该被预算挤掉；
    /// 2. 其余按触发时间由近到远；
    /// 3. 超出预算的**主动不排**（而不是交给系统随机丢），并在诊断页报数。
    /// - Parameter force: 启动 / 回前台时传 true（重新算整个窗口）；
    ///   改期这类「已经单独排过自己那条」的场景传 false，只有真的超预算才动全窗口，
    ///   免得每拖一下都把 60 条重排一遍（那本身也是个耗电项）。
    func rescheduleWindow(context: ModelContext, force: Bool = true) {
        let descriptor = FetchDescriptor<TaskItem>()
        let tasks = (try? context.fetch(descriptor)) ?? []
        rescheduleWindow(tasks: tasks, force: force)
    }

    func rescheduleWindow(tasks: [TaskItem], force: Bool = true) {
        let now = Date()

        // 全屏闹钟不归 UNUserNotificationCenter 管，是另一条队列：这里顺手对一遍账。
        // 只在整个窗口重算时做（启动 / 回前台），改期那种「只动自己一条」的场景
        // 已经由 TaskActions 单独排过闹钟了。
        if force {
            UrgentAlarmService.reconcile(tasks: tasks)
        }

        var armed: [TaskItem] = []
        var wanted: [(fire: Date, task: TaskItem)] = []
        for task in tasks {
            // armed 收**全部**任务，不是只收「开着提醒」的：
            // 把提醒开关关掉、或者清掉日期之后，之前排的那条请求还躺在系统队列里，
            // 没人会去撤它（下次照样响）。用全量 uuid 做差集才能一并清干净。
            armed.append(task)
            guard task.reminderEnabled, task.dueDate != nil, !task.isCompleted else { continue }
            let fire = fireDate(for: task)
            guard fire > now else { continue }
            wanted.append((fire, task))
        }

        // 紧急优先，其次按时间。这样「不重要的远期任务」先被牺牲。
        wanted.sort { lhs, rhs in
            if lhs.task.isUrgent != rhs.task.isUrgent { return lhs.task.isUrgent }
            if lhs.fire != rhs.fire { return lhs.fire < rhs.fire }
            return lhs.task.uuid.uuidString < rhs.task.uuid.uuidString
        }
        let keep = Array(wanted.prefix(NotificationBudget.maxPending))
        let keepIDs = Set(keep.map { $0.task.uuid.uuidString })

        scheduledWindowCount = keep.count
        droppedByBudget = wanted.count - keep.count
        if droppedByBudget > 0 {
            CrashLog.step("通知预算不足：应排 \(wanted.count) 条，只排了 \(keep.count) 条")
        }

        let center = UNUserNotificationCenter.current()
        // 只撤「任务类」请求：它们的 identifier 就是任务 UUID。
        // 地理围栏的 identifier 带 `flowtask.location.` 前缀，绝不在这里误删。
        //
        // 这一步**每次都要做**：关掉提醒开关、清掉日期、勾完成之后，
        // 旧请求不会自己消失，而调用方未必走过 cancel。清一次很便宜。
        // 只看「开过提醒」的任务：从来没开过提醒的，identifier 上不可能有残留请求。
        // 这样正常改期时这个集合是空的，不会每拖一下都发一次 XPC 去删。
        let staleIDs = armed
            .filter { $0.reminderEnabled }
            .map { $0.uuid.uuidString }
            .filter { !keepIDs.contains($0) }
        if !staleIDs.isEmpty {
            center.removePendingNotificationRequests(withIdentifiers: staleIDs)
        }

        // 没超预算时不用重排整个窗口：调用方（改期 / 改优先级）已经单独排过自己那条，
        // 再排 60 条纯属浪费主线程。
        if !force, droppedByBudget == 0 { return }

        for entry in keep {
            guard let due = entry.task.dueDate else { continue }
            enqueue(entry.task, due: due)
        }
    }

    // MARK: 诊断

    /// 把「App 以为自己排了什么」和「系统里真的排了什么」逐条对上。
    ///
    /// 用回调而不是 async：`getPendingNotificationRequests` 的回调落在后台队列，
    /// 那里不能碰 SwiftData 对象，所以先在主线程把结果拍成值类型再进回调。
    func audit(context: ModelContext, completion: @escaping (ReminderAudit) -> Void) {
        let now = Date()
        let tasks = (try? context.fetch(FetchDescriptor<TaskItem>())) ?? []

        var planned: [(fire: Date, id: String, title: String, urgent: Bool)] = []
        for task in tasks {
            guard task.reminderEnabled, !task.isCompleted, task.dueDate != nil else { continue }
            let fire = fireDate(for: task)
            guard fire > now else { continue }
            planned.append((fire, task.uuid.uuidString, task.title, task.isUrgent))
        }
        planned.sort { $0.fire < $1.fire }

        let wantedCount = planned.count
        let capped = Array(planned.prefix(NotificationBudget.maxPending))
        let errorText = lastErrorMessage
        let alarmText = UrgentAlarmService.authorizationDescription
        let alarmOK = UrgentAlarmService.isAuthorized
        let urgentCount = planned.filter { $0.urgent }.count
        let armedCount = UrgentAlarmService.armedCount
        // 每条的闹钟状态在这里先拍成 Bool：进回调之后就别再碰 UserDefaults 之外的活对象。
        let armedIDs = Set(capped.filter { $0.urgent }.map { $0.id })
        let armedFlags = Dictionary(
            armedIDs.map { id in
                (id, UUID(uuidString: id).map { UrgentAlarmService.isArmed($0) } ?? false)
            },
            uniquingKeysWith: { first, _ in first }
        )

        UNUserNotificationCenter.current().getPendingNotificationRequests { pending in
            let ids = Set(pending.map(\.identifier))
            var result = ReminderAudit()
            result.pendingCount = pending.count
            result.wantedCount = wantedCount
            result.urgentTotal = urgentCount
            result.urgentArmed = armedCount
            result.items = capped.map {
                ReminderAudit.Item(
                    id: $0.id,
                    title: $0.title,
                    fireDate: $0.fire,
                    isUrgent: $0.urgent,
                    pending: ids.contains($0.id),
                    alarmArmed: armedFlags[$0.id] ?? false
                )
            }
            result.lastError = errorText
            result.alarmStateText = alarmText
            result.alarmAuthorized = alarmOK
            DispatchQueue.main.async { completion(result) }
        }
    }

    func cancel(for task: TaskItem) {
        cancel(id: task.uuid)
    }

    /// 按 uuid 撤通知：删除任务时对象已经作废，只能靠这个 id 来撤。
    func cancel(id: UUID) {
        UNUserNotificationCenter.current().removePendingNotificationRequests(
            withIdentifiers: [id.uuidString]
        )
    }

    func cancelAll() {
        UNUserNotificationCenter.current().removeAllPendingNotificationRequests()
    }

    /// 用于「稍后提醒」动作：基于原通知内容重新调度一个 10 分钟后的通知
    func snooze(notification: UNNotification) {
        let content = notification.request.content.mutableCopy() as? UNMutableNotificationContent
        let copy = content ?? UNMutableNotificationContent()
        // 标题继续用任务名（不要换成「稍后提醒」——那会变成第二条看不出是什么事的通知）。
        // 正文写清楚新的响铃时刻。
        let fireDate = Date().addingTimeInterval(10 * 60)
        copy.body = "已稍后 · \(fireDate.chineseTime) 再提醒"
        copy.sound = SoundLibrary.shared.selectedSound
        copy.categoryIdentifier = Self.categoryIdentifier

        let components = Calendar.current.dateComponents(
            [.year, .month, .day, .hour, .minute],
            from: fireDate
        )
        let request = UNNotificationRequest(
            identifier: "\(notification.request.identifier)-snooze-\(UUID().uuidString)",
            content: copy,
            trigger: UNCalendarNotificationTrigger(dateMatching: components, repeats: false)
        )
        UNUserNotificationCenter.current().add(request)
    }
}

// MARK: - UNUserNotificationCenterDelegate

extension NotificationService: UNUserNotificationCenterDelegate {
    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        if SoundLibrary.shared.hapticsEnabled {
            UINotificationFeedbackGenerator().notificationOccurred(.warning)
        }
        completionHandler([.banner, .sound, .badge])
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let taskID = response.notification.request.content.userInfo["taskID"] as? String ?? ""

        switch response.actionIdentifier {
        case Self.completeAction:
            NotificationCenter.default.post(
                name: .flowTaskCompleteReminder,
                object: taskID
            )
        case Self.snoozeAction:
            NotificationCenter.default.post(
                name: .flowTaskSnoozeReminder,
                object: response.notification
            )
        default:
            break
        }
        completionHandler()
    }
}
