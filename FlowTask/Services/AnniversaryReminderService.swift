import Foundation
import UserNotifications
import SwiftData

/// 纪念日提醒：普通本地通知 + 可选 iOS 26 全屏紧急闹钟。
/// 支持提前 N 天、指定时刻触发；每年重复的纪念日会在下一次发生日前重新调度。
/// 里程碑（777 天这类）可以单独开提醒，走普通通知。
enum AnniversaryReminderService {
    private static func identifier(_ item: Anniversary) -> String {
        "anniv-\(item.uuid.uuidString)"
    }

    private static func milestonePrefix(_ item: Anniversary) -> String {
        "anniv-ms-\(item.uuid.uuidString)-"
    }

    private static func milestoneIdentifier(_ item: Anniversary, step: Int) -> String {
        milestonePrefix(item) + String(step)
    }

    static func schedule(for item: Anniversary) {
        cancel(for: item)
        guard item.reminderEnabled, let fire = item.nextReminderFireDate else {
            // 主提醒关掉了，里程碑提醒仍然按自己的开关排。
            scheduleMilestones(for: item)
            return
        }

        let content = UNMutableNotificationContent()
        // 标题给日子本身，正文写「还有几天 + 具体日期」，锁屏上一眼就能读完。
        content.title = item.title
        let days = item.daysUntil
        let dayText: String
        switch days {
        case 0: dayText = "就是今天"
        case 1: dayText = "还有 1 天"
        default: dayText = "还有 \(days) 天"
        }
        content.body = "\(dayText) · \(item.nextOccurrence.chineseMonthDay)"
        content.sound = SoundLibrary.shared.selectedSound
        content.userInfo = ["anniversaryID": item.uuid.uuidString]

        let components = Calendar.current.dateComponents(
            [.year, .month, .day, .hour, .minute],
            from: fire
        )
        let trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: false)
        let request = UNNotificationRequest(
            identifier: identifier(item),
            content: content,
            trigger: trigger
        )
        UNUserNotificationCenter.current().add(request)

        // 紧急纪念日同时调度全屏闹钟（旧系统自动忽略）。
        UrgentAlarmService.scheduleAnniversaryAlarm(item)

        scheduleMilestones(for: item)
    }

    /// 里程碑提醒：只排「还没到的」那些，最多 8 条。
    ///
    /// iOS 的待触发本地通知上限是 64 条，一次排满几十年后的里程碑会把
    /// 其它提醒（任务、经期）挤掉，所以这里按时间取最近的若干个。
    static func scheduleMilestones(for item: Anniversary) {
        cancelMilestones(for: item)

        let steps = item.milestoneReminderSteps.sorted()
        guard !steps.isEmpty else { return }

        let calendar = Calendar.current
        let start = calendar.startOfDay(for: item.date)
        let hour = min(23, max(0, item.reminderHour))
        let minute = min(59, max(0, item.reminderMinute))

        var scheduled = 0
        for step in steps {
            guard scheduled < 8 else { break }
            // 每个天数可以单独设「提前几天」：提前的那一天按同一个时刻响。
            let lead = item.milestoneLead(for: step)
            guard let day = calendar.date(byAdding: .day, value: step, to: start),
                  let fireDay = calendar.date(byAdding: .day, value: -lead, to: day),
                  let fire = calendar.date(bySettingHour: hour, minute: minute, second: 0, of: fireDay),
                  fire > Date() else { continue }

            let content = UNMutableNotificationContent()
            content.title = "\(item.title) · \(step) 天"
            content.body = lead > 0
                ? "\(lead) 天后是第 \(step) 天（\(day.chineseShortMonthDay)）"
                : "今天是第 \(step) 天，\(fire.chineseMonthDay)"
            content.sound = SoundLibrary.shared.selectedSound
            content.userInfo = [
                "anniversaryID": item.uuid.uuidString,
                "milestoneStep": step
            ]

            let components = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: fire)
            let request = UNNotificationRequest(
                identifier: milestoneIdentifier(item, step: step),
                content: content,
                trigger: UNCalendarNotificationTrigger(dateMatching: components, repeats: false)
            )
            UNUserNotificationCenter.current().add(request)
            scheduled += 1
        }
    }

    /// 清掉这个纪念日名下所有里程碑提醒。
    ///
    /// 不能用「查待触发列表 → 删掉匹配前缀的」：`getPendingNotificationRequests` 是异步的，
    /// 回调跑起来时新一轮提醒可能已经加进去了，结果把自己刚排的也删了。
    /// 这里按固定的天数清单逐个算 id 去删，确定、同步、不会误伤。
    static func cancelMilestones(for item: Anniversary) {
        let ids = AnniversaryMilestoneSteps.all.map { milestoneIdentifier(item, step: $0) }
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: ids)
    }

    static func cancel(for item: Anniversary) {
        UNUserNotificationCenter.current().removePendingNotificationRequests(
            withIdentifiers: [identifier(item)]
        )
        cancelMilestones(for: item)
        UrgentAlarmService.cancelAnniversaryAlarm(item)
    }

    /// 启动 / 回到前台时刷新全部纪念日提醒：
    /// 每年重复的纪念日跨年后 nextOccurrence 会滚到新的一年，需要重新调度。
    static func rescheduleAll(context: ModelContext) {
        let descriptor = FetchDescriptor<Anniversary>(
            predicate: #Predicate<Anniversary> { $0.reminderEnabled == true }
        )
        guard let items = try? context.fetch(descriptor) else { return }
        for item in items {
            schedule(for: item)
        }

        // 只开了里程碑提醒、没开主提醒的也要排上。
        let milestoneDescriptor = FetchDescriptor<Anniversary>()
        guard let all = try? context.fetch(milestoneDescriptor) else { return }
        for item in all where !item.reminderEnabled && !item.milestoneReminderSteps.isEmpty {
            scheduleMilestones(for: item)
        }
    }
}
