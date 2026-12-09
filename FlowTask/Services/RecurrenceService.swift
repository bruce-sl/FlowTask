import Foundation
import SwiftData
import UserNotifications

enum RecurrenceService {
    /// 依据规则计算下一次到期时间。每周规则中 weekdays 为空时沿用当前星期。
    static func nextDate(from date: Date, rule: RecurrenceRule) -> Date {
        let calendar = Calendar.current

        switch rule.frequency {
        case .daily:
            return calendar.date(byAdding: .day, value: rule.interval, to: date) ?? date

        case .weekly:
            let currentWeekday = calendar.component(.weekday, from: date)
            let candidates = rule.weekdays.isEmpty ? [currentWeekday] : rule.weekdays
            var best = calendar.date(byAdding: .weekOfYear, value: rule.interval, to: date) ?? date
            var bestDelta = Int.max

            for offset in 1...(7 * rule.interval) {
                guard let candidate = calendar.date(byAdding: .day, value: offset, to: date) else { continue }
                let weekday = calendar.component(.weekday, from: candidate)
                if candidates.contains(weekday) && offset < bestDelta {
                    bestDelta = offset
                    best = candidate
                }
            }
            return best

        case .monthly:
            let base = calendar.date(byAdding: .month, value: rule.interval, to: date) ?? date
            var components = calendar.dateComponents([.year, .month], from: base)
            let maxDay = calendar.range(of: .day, in: .month, for: base)?.count ?? 28
            components.day = min(max(1, rule.dayOfMonth), maxDay)
            components.hour = calendar.component(.hour, from: date)
            components.minute = calendar.component(.minute, from: date)
            return calendar.date(from: components) ?? base

        case .yearly:
            let base = calendar.date(byAdding: .year, value: rule.interval, to: date) ?? date
            var components = calendar.dateComponents([.year], from: base)
            components.month = calendar.component(.month, from: date)
            let maxDay = calendar.range(of: .day, in: .month, for: base)?.count ?? 28
            components.day = min(calendar.component(.day, from: date), maxDay)
            components.hour = calendar.component(.hour, from: date)
            components.minute = calendar.component(.minute, from: date)
            return calendar.date(from: components) ?? base
        }
    }

    /// 完成重复任务后，生成下一次实例（不复制完成状态与子任务完成状态）
    @discardableResult
    static func createNextOccurrence(for task: TaskItem, in context: ModelContext) -> TaskItem? {
        guard task.recurrence != nil, let due = task.dueDate else { return nil }

        let copiedRule = RecurrenceRule(
            frequency: task.recurrence!.frequency,
            interval: task.recurrence!.interval,
            weekdays: task.recurrence!.weekdays,
            dayOfMonth: task.recurrence!.dayOfMonth
        )
        context.insert(copiedRule)

        let next = TaskItem(
            title: task.title,
            note: task.note,
            dueDate: nextDate(from: due, rule: task.recurrence!),
            reminderEnabled: task.reminderEnabled,
            reminderMinutesBefore: task.reminderMinutesBefore,
            priority: task.priority,
            tags: task.tags,
            list: task.list,
            recurrence: copiedRule,
            sortOrder: task.sortOrder,
            estimatedMinutes: task.estimatedMinutes,
            isFlagged: task.isFlagged,
            isUrgent: task.isUrgent,
            needsExternalSync: true,
            sourceListName: task.sourceListName,
            sourceColorHex: task.sourceColorHex,
            externalTarget: task.externalTarget
        )

        next.subtasks = task.subtasks.map {
            Subtask(title: $0.title, sortOrder: $0.sortOrder)
        }

        context.insert(next)
        // 记住「这条下一次是我建的」，取消完成时要按这个指针收回来。
        task.nextOccurrenceUUID = next.uuid
        return next
    }

    /// 取消完成时，把上一次完成顺手生成的下一次收回来。
    ///
    /// 只在它还是「干净的下一次」时才删：未完成、标题没被改、日期正是按规则算出来的那一天。
    /// 用户在它上面动过任何东西（改了标题、挪了日期、勾了完成）就留着 ——
    /// 宁可多一条，也不能把用户真的动过的任务删掉。
    ///
    /// 返回删除前抄下来的系统侧标识，交给调用方去提醒事项 / 日历里删掉对应那条。
    static func recycleNextOccurrence(for task: TaskItem, in context: ModelContext) -> DeletedTaskExternalIDs? {
        guard let uuid = task.nextOccurrenceUUID,
              let rule = task.recurrence,
              let due = task.dueDate else { return nil }
        // 指针只认一次：不管这次删没删，都清掉，免得下次取消误伤。
        task.nextOccurrenceUUID = nil

        let expected = nextDate(from: due, rule: rule)
        var descriptor = FetchDescriptor<TaskItem>(predicate: #Predicate<TaskItem> { $0.uuid == uuid })
        descriptor.fetchLimit = 1
        guard let next = try? context.fetch(descriptor).first else { return nil }
        guard !next.isCompleted, next.title == task.title else { return nil }
        guard let nextDue = next.dueDate,
              abs(nextDue.timeIntervalSince(expected)) < 60 else { return nil }

        let identifiers = DeletedTaskExternalIDs(
            reminderID: next.reminderIdentifier,
            eventID: next.calendarEventIdentifier
        )
        UNUserNotificationCenter.current().removePendingNotificationRequests(
            withIdentifiers: [next.uuid.uuidString]
        )
        UrgentAlarmService.cancel(for: next)
        LocationReminderService.cancel(for: next)
        DeadModels.bury(next)
        context.delete(next)
        return identifiers
    }
}
