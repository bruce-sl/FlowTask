import Foundation
import SwiftData

/// 完成任务等共享操作，确保通知、紧急标记与外部同步在所有界面行为一致
enum TaskActions {
    static func toggleCompletion(
        _ task: TaskItem,
        context: ModelContext,
        notificationService: NotificationService? = nil
    ) {
        task.isCompleted.toggle()
        task.completedDate = task.isCompleted ? Date() : nil
        task.needsExternalSync = true
        CrashLog.step("任务：\(task.isCompleted ? "完成" : "取消完成") \(task.title.prefix(20))")

        // 勾选这一下只改内存状态：列表要立刻按「已完成」重排并跑完动画。
        //
        // 下面这些活儿每一个都是同步系统调用 —— 通知中心增删（XPC 到 usernotificationsd）、
        // 闹钟、定位围栏的 startMonitoring / stopMonitoring、以及可能新建的下一次重复任务。
        // 全压在同一帧里，就是录屏里「勾一下、行往下一跳，中间卡住」的样子。
        // 统一推到重排动画（约 0.3s）之后再做，和 RootView 里处理 EventKit 的做法一致。
        //
        // 落库仍然放在这一帧：勾选状态必须马上持久化，不能指望那 0.3 秒。
        // 但只落库、先不广播「数据变了」—— 广播会立刻触发一次 EventKit 推送，
        // 那时重复任务还没建出来，推上去的内容是半截的。广播留给下面那一半。
        persist(context)

        let completed = task.isCompleted
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            guard task.modelContext != nil else { return }
            applyCompletionSideEffects(
                task,
                completed: completed,
                context: context,
                notificationService: notificationService
            )
        }
    }

    /// `toggleCompletion` 推后执行的那一半：系统侧的通知 / 闹钟 / 定位围栏，最后落库。
    private static func applyCompletionSideEffects(
        _ task: TaskItem,
        completed: Bool,
        context: ModelContext,
        notificationService: NotificationService?
    ) {
        let start = Perf.begin()
        if completed {
            notificationService?.cancel(for: task)
            UrgentAlarmService.cancel(for: task)
            LocationReminderService.cancel(for: task)
            if let next = RecurrenceService.createNextOccurrence(for: task, in: context) {
                notificationService?.schedule(for: next)
                UrgentAlarmService.schedule(for: next)
                LocationReminderService.schedule(for: next)
            }
        } else {
            // 取消完成：先把上一次完成顺手建出来的「下一次」收回来。
            //
            // 不收的话，勾一下再取消就会留下一条用户没要求的新任务 —— 同名同时间，
            // 而且还会被推到提醒事项里多出一条。这是「取消完成后格子里多一条」的根因。
            if let removed = RecurrenceService.recycleNextOccurrence(for: task, in: context) {
                NotificationCenter.default.post(name: .flowTaskTaskDidDelete, object: removed)
            }
            notificationService?.schedule(for: task)
            UrgentAlarmService.schedule(for: task)
            LocationReminderService.schedule(for: task)
        }

        save(context)
        // 完成一条就腾出一个通知名额：让窗口重算一次，
        // 原本因为超出预算没排上的那条能补进来（没超预算时这一步是空操作）。
        // 走延迟合并版：连着勾几条只算最后一次。
        notificationService?.scheduleWindowReschedule(context: context, force: false)
        Perf.end("完成一条的后续（通知/闹钟/重复任务）", since: start, threshold: 0.1)
    }

    static func complete(
        _ task: TaskItem,
        context: ModelContext,
        notificationService: NotificationService? = nil
    ) {
        guard !task.isCompleted else { return }
        toggleCompletion(task, context: context, notificationService: notificationService)
    }

    static func toggleFlag(
        _ task: TaskItem,
        context: ModelContext
    ) {
        task.isFlagged.toggle()
        task.needsExternalSync = true
        save(context)
    }

    static func toggleUrgent(
        _ task: TaskItem,
        context: ModelContext,
        notificationService: NotificationService? = nil
    ) {
        task.isUrgent.toggle()
        if task.isUrgent && task.priority == .none {
            task.priority = .high
        }
        if task.isUrgent {
            // 紧急 = 到点必须响。没有截止时间就排不了闹钟，至少别把提醒关着；
            // 有截止时间时强制打开提醒，避免「勾了紧急却因为提醒开关关着而不响」。
            if task.dueDate != nil { task.reminderEnabled = true }
            notificationService?.schedule(for: task)
            UrgentAlarmService.schedule(for: task)
        } else {
            UrgentAlarmService.cancel(for: task)
        }
        task.needsExternalSync = true
        save(context)
    }

    static func delete(
        _ task: TaskItem,
        context: ModelContext,
        notificationService: NotificationService? = nil
    ) {
        // 先把要用的东西读出来：`context.delete` 之后这个对象就作废了，属性不能再碰。
        let uuid = task.uuid
        let title = String(task.title.prefix(24))
        let externalIDs = DeletedTaskExternalIDs(
            reminderID: task.reminderIdentifier,
            eventID: task.calendarEventIdentifier
        )
        CrashLog.mark("任务：删除 \(title)")

        // 只做「标记删除 + 落盘」：这两句必须在调用方的 `withAnimation` 事务里同步跑完，
        // `@Query` 才会当帧少一条，行收起 / 下面的行上移才有动画可看。
        // 单行删除的本地写入只有几毫秒，不是卡顿来源。
        //
        // `bury` 先于 delete：删掉之后到 `@Query` 刷新之间还有几毫秒，视图可能再算一次 body，
        // 那时读到这条被删的模型就会 `_assertionFailure`（SIGTRAP）。
        DeadModels.bury(task)
        context.delete(task)
        try? context.save()

        // 剩下的全是「跟系统进程往返」的活：撤销待发通知（XPC 到 usernotificationsd）、
        // 撤销全屏闹钟与定位围栏、再让 EventKit 把系统侧的提醒事项/日程删掉。
        // 以前这些排在 `context.delete` 前面，等于点「删除」那一帧要等它们跑完 ——
        // 录屏里确认框停在半透明 0.86 秒就是这么来的。
        // 现在整体推到退场动画之后：确认框已经看不见了，系统侧晚 0.35 秒生效无感知。
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            notificationService?.cancel(id: uuid)
            UrgentAlarmService.cancel(id: uuid)
            LocationReminderService.cancel(id: uuid)
            NotificationCenter.default.post(name: .flowTaskTaskDidDelete, object: externalIDs)
            NotificationCenter.default.post(name: .flowTaskDataDidChange, object: nil)
        }
    }

    /// 把任务改期到另一天，保留原来的时分；用于周视图拖拽与「快速移动」。
    static func move(
        _ task: TaskItem,
        to date: Date,
        context: ModelContext,
        notificationService: NotificationService? = nil,
        calendar: Calendar = .current
    ) {
        let time = calendar.dateComponents([.hour, .minute], from: task.dueDate ?? date)
        var target = calendar.dateComponents([.year, .month, .day], from: date)
        target.hour = time.hour
        target.minute = time.minute
        task.dueDate = calendar.date(from: target) ?? date
        task.needsExternalSync = true
        refreshReminder(task, notificationService: notificationService)
        // 改期把这条推到了队列更靠后的位置：如果任务多到超过系统 64 条上限，
        // 光排自己这一条是不够的（会被后面的挤掉），必须让窗口重新算一次优先级。
        notificationService?.scheduleWindowReschedule(context: context, force: false)
        save(context)
    }

    /// 批量操作里的「清除日期」：去掉截止时间，同时撤掉提醒与闹钟。
    static func clearDueDate(
        _ task: TaskItem,
        context: ModelContext,
        notificationService: NotificationService? = nil
    ) {
        task.dueDate = nil
        task.needsExternalSync = true
        notificationService?.cancel(for: task)
        UrgentAlarmService.cancel(for: task)
        LocationReminderService.cancel(for: task)
        save(context)
    }

    /// 「跳过」：整体顺延一天。
    static func skipOneDay(
        _ task: TaskItem,
        context: ModelContext,
        notificationService: NotificationService? = nil
    ) {
        let from = task.dueDate ?? Date()
        task.dueDate = Calendar.current.date(byAdding: .day, value: 1, to: from) ?? from
        task.needsExternalSync = true
        refreshReminder(task, notificationService: notificationService)
        save(context)
    }

    static func setPriority(_ priority: Priority, for task: TaskItem, context: ModelContext) {
        task.priority = priority
        task.needsExternalSync = true
        save(context)
    }

    /// 切换任务所属清单（同时更新来源颜色并触发外部同步）。
    static func assign(
        listName: String,
        colorHex: String,
        sourceIdentifier: String? = nil,
        to task: TaskItem,
        context: ModelContext,
        existingLists: [TaskList]
    ) {
        var list = existingLists.first { $0.name == listName }
        if list == nil {
            list = TaskList(name: listName, colorHex: colorHex, icon: "list.bullet", sortOrder: 50)
            if let list { context.insert(list) }
        }
        task.list = list
        task.sourceListName = listName
        task.sourceColorHex = colorHex
        // 换清单就换标识：同名清单 / 共享清单靠它精确写回。
        task.sourceListIdentifier = sourceIdentifier
        task.needsExternalSync = true
        save(context)
    }

    /// 复制一份任务（含附图与标记），新副本会单独推送到系统侧。
    static func duplicate(
        _ task: TaskItem,
        context: ModelContext,
        notificationService: NotificationService? = nil
    ) {
        let copy = TaskItem(
            title: task.title,
            note: task.note,
            dueDate: task.dueDate,
            reminderEnabled: task.reminderEnabled,
            reminderMinutesBefore: task.reminderMinutesBefore,
            priority: task.priority,
            tags: task.tags,
            list: task.list,
            isFlagged: task.isFlagged,
            isUrgent: task.isUrgent,
            needsExternalSync: true,
            sourceListName: task.sourceListName,
            sourceColorHex: task.sourceColorHex,
            sourceListIdentifier: task.sourceListIdentifier,
            externalTarget: task.externalTarget,
            imageData: task.imageData
        )
        context.insert(copy)
        save(context)
        refreshReminder(copy, notificationService: notificationService)
    }

    static func refreshReminder(_ task: TaskItem, notificationService: NotificationService?) {
        notificationService?.cancel(for: task)
        notificationService?.schedule(for: task)
        UrgentAlarmService.cancel(for: task)
        UrgentAlarmService.schedule(for: task)
        LocationReminderService.cancel(for: task)
        LocationReminderService.schedule(for: task)
    }

    /// 只落库，不通知同步。
    private static func persist(_ context: ModelContext) {
        try? context.save()
    }

    private static func save(_ context: ModelContext) {
        persist(context)
        NotificationCenter.default.post(name: .flowTaskDataDidChange, object: nil)
    }
}
