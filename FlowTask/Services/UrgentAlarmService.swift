import Foundation
import SwiftData
import SwiftUI

#if canImport(AlarmKit)
import AlarmKit

@available(iOS 26.0, *)
private struct FlowTaskAlarmMetadata: AlarmMetadata {
    var taskID: String?
}
#endif

/// iOS 26 AlarmKit 全屏紧急闹钟。旧系统自动回退为普通本地通知。
enum UrgentAlarmService {
    /// 最近一次排程失败的原因。诊断页拿它解释「为什么全屏闹钟没响」。
    private(set) static var lastScheduleError: String?

    static func requestAuthorizationIfNeeded() async {
        #if canImport(AlarmKit)
        if #available(iOS 26.0, *) {
            _ = try? await AlarmManager.shared.requestAuthorization()
        }
        #endif
    }

    static func statusDescription() async -> String {
        authorizationDescription
    }

    /// 同步版本：诊断页要在主线程直接读，不想为一行状态再开一个 async 上下文。
    static var authorizationDescription: String {
        #if canImport(AlarmKit)
        if #available(iOS 26.0, *) {
            switch AlarmManager.shared.authorizationState {
            case .authorized: return "已开启"
            case .denied: return "未授权，请在系统设置中开启"
            case .notDetermined: return "未申请"
            @unknown default: return "未知"
            }
        }
        return "需要 iOS 26"
        #else
        return "需要 iOS 26"
        #endif
    }

    static var isAuthorized: Bool {
        #if canImport(AlarmKit)
        if #available(iOS 26.0, *) {
            return AlarmManager.shared.authorizationState == .authorized
        }
        #endif
        return false
    }

    @discardableResult
    static func schedule(for task: TaskItem) -> Bool {
        guard task.isUrgent, task.reminderEnabled, let due = task.dueDate, due > Date() else { return false }

        #if canImport(AlarmKit)
        if #available(iOS 26.0, *) {
            let fireDate = Calendar.current.date(
                byAdding: .minute,
                value: -task.reminderMinutesBefore,
                to: due
            ) ?? due
            guard fireDate > Date() else { return false }

            let stopButton = AlarmButton(
                text: LocalizedStringResource(stringLiteral: "停止"),
                textColor: .white,
                systemImageName: "stop.circle.fill"
            )
            let alert = AlarmPresentation.Alert(
                title: LocalizedStringResource(stringLiteral: "紧急任务：\(task.title)"),
                stopButton: stopButton,
                secondaryButton: nil,
                secondaryButtonBehavior: nil
            )
            let presentation = AlarmPresentation(alert: alert, countdown: nil, paused: nil)
            let attributes = AlarmAttributes<FlowTaskAlarmMetadata>(
                presentation: presentation,
                metadata: FlowTaskAlarmMetadata(taskID: task.uuid.uuidString),
                tintColor: .red
            )
            let configuration: AlarmManager.AlarmConfiguration<FlowTaskAlarmMetadata> = .alarm(
                schedule: .fixed(fireDate),
                attributes: attributes,
                stopIntent: nil,
                secondaryIntent: nil,
                sound: .default
            )

            // 以前这里用 `try?` 把错误吞掉了：AlarmKit 未授权 / 被系统拒排时，
            // App 以为闹钟排上了，用户到点却什么也听不到，而且没有任何线索。
            // 现在失败会留痕，诊断页直接能看到原因。
            let alarmTitle = task.title
            Task {
                do {
                    _ = try await AlarmManager.shared.schedule(id: task.uuid, configuration: configuration)
                    DispatchQueue.main.async { lastScheduleError = nil }
                } catch {
                    // 排程失败就把「已排」的记录撤掉，下一次对账会重试；
                    // 不然 App 会一直以为这一条已经排上了。
                    forgetArmed(task.uuid)
                    let message = "\(alarmTitle)：\(error.localizedDescription)"
                    CrashLog.step("全屏闹钟排程失败 \(message)")
                    DispatchQueue.main.async { lastScheduleError = message }
                }
            }
            return true
        }
        #endif

        return false
    }

    static func cancel(for task: TaskItem) {
        cancel(id: task.uuid)
        forgetArmed(task.uuid)
    }

    static func cancel(id: UUID) {
        #if canImport(AlarmKit)
        if #available(iOS 26.0, *) {
            try? AlarmManager.shared.cancel(id: id)
        }
        #endif
    }

    // MARK: - 全量对账

    /// 「本机已经排上的闹钟」记录：[任务 uuid 字符串 : 触发时刻]。
    ///
    /// 只存这一份轻量记录，不读系统的闹钟列表 —— 有了它才能做到「排过就跳过」：
    /// 每次都先撤再排，会在闹钟正响的那一下把它掐掉，而且回一次前台就抖一次。
    private static let armedKey = "urgentAlarm.armed.v1"

    private static var armedStamps: [String: Double] {
        get {
            guard let raw = UserDefaults.standard.dictionary(forKey: armedKey) else { return [:] }
            // 值取出来是 NSNumber，显式转一次，别指望 `[String: Any] as? [String: Double]` 每次都成。
            var result: [String: Double] = [:]
            for (key, value) in raw {
                if let number = value as? NSNumber { result[key] = number.doubleValue }
            }
            return result
        }
        set { UserDefaults.standard.set(newValue, forKey: armedKey) }
    }

    /// 诊断页用：本机现在挂着几条全屏闹钟。
    static var armedCount: Int { armedStamps.count }

    /// 这条任务在本机有没有挂着全屏闹钟。
    static func isArmed(_ uuid: UUID) -> Bool { armedStamps[uuid.uuidString] != nil }

    private static func forgetArmed(_ uuid: UUID) {
        var stamps = armedStamps
        guard stamps.removeValue(forKey: uuid.uuidString) != nil else { return }
        armedStamps = stamps
    }

    /// 把「紧急 + 开着提醒 + 还没到点」的任务在**本机**排成闹钟，其余撤掉。
    ///
    /// 为什么必须有这一层：`schedule(for:)` 只在用户自己动手时被调用（新建、改期、
    /// 勾上紧急、撤销完成）。**从系统提醒事项拉进来的任务不走这些动作** ——
    /// 比如共享清单里 A 建的那一条，在 B 的手机上是 `SyncService.apply(reminders:)`
    /// 直接写进数据库的，那条路径从来没调过 `schedule`。
    /// 结果就是用户遇到的现象：B 看到它是紧急（有 ‼️）、也收到普通通知，
    /// 但等到点没有全屏闹钟。
    ///
    /// 顺带说清一件事：**全屏闹钟是每台设备各自排的**，它不走 iCloud、也不跟着
    /// 提醒事项一起同步。A 排好的闹钟只响在 A 的手机上，B 必须自己排一条。
    /// 跨设备的只有「这条任务紧急」这个标记（我们把它写在备注的 `[紧急]` 里），
    /// 所以 B 那边只要把标记读出来、再在本机排一次闹钟，两边就一致了。
    static func reconcile(tasks: [TaskItem]) {
        let now = Date()
        let calendar = Calendar.current

        var wanted: [String: (task: TaskItem, fire: Date)] = [:]
        for task in tasks {
            guard task.isUrgent, task.reminderEnabled, !task.isCompleted,
                  let due = task.dueDate, due > now else { continue }
            let fire = calendar.date(
                byAdding: .minute,
                value: -task.reminderMinutesBefore,
                to: due
            ) ?? due
            guard fire > now else { continue }
            wanted[task.uuid.uuidString] = (task, fire)
        }

        var stamps = armedStamps

        // 1. 该撤的：库里已经不紧急 / 已完成 / 关了提醒 / 时间已过，本机却还挂着。
        // 遍历快照：一边遍历一边改字典会撞上「集合在遍历时被修改」。
        for id in Array(stamps.keys) where wanted[id] == nil {
            if let uuid = UUID(uuidString: id) { cancel(id: uuid) }
            stamps[id] = nil
        }

        // 没拿到闹钟权限时只做「撤」，不排：排了也是失败，还会在诊断页刷一串误导性的错。
        // 授权弹窗在启动后 0.9 秒才出现，之后 RootView 会再对一次账。
        guard isAuthorized else {
            armedStamps = stamps
            return
        }

        // 2. 该排的：触发时刻没变就跳过（幂等）。
        for (id, entry) in wanted {
            if let stamp = stamps[id], abs(stamp - entry.fire.timeIntervalSince1970) < 1 {
                continue
            }
            // 先撤再排：同一个 id 不能同时挂两条；改期之后旧的那条也必须撤掉。
            if let uuid = UUID(uuidString: id) { cancel(id: uuid) }
            if schedule(for: entry.task) {
                stamps[id] = entry.fire.timeIntervalSince1970
            }
        }

        armedStamps = stamps
    }

    static func reconcile(context: ModelContext) {
        let tasks = (try? context.fetch(FetchDescriptor<TaskItem>())) ?? []
        reconcile(tasks: tasks)
    }

    // MARK: - 纪念日紧急闹钟

    @discardableResult
    static func scheduleAnniversaryAlarm(_ item: Anniversary) -> Bool {
        guard item.reminderEnabled, item.reminderIsUrgent,
              let fire = item.nextReminderFireDate else { return false }

        #if canImport(AlarmKit)
        if #available(iOS 26.0, *) {
            let stopButton = AlarmButton(
                text: LocalizedStringResource(stringLiteral: "停止"),
                textColor: .white,
                systemImageName: "stop.circle.fill"
            )
            let alert = AlarmPresentation.Alert(
                title: LocalizedStringResource(stringLiteral: "纪念日：\(item.title)"),
                stopButton: stopButton,
                secondaryButton: nil,
                secondaryButtonBehavior: nil
            )
            let presentation = AlarmPresentation(alert: alert, countdown: nil, paused: nil)
            let attributes = AlarmAttributes<FlowTaskAlarmMetadata>(
                presentation: presentation,
                metadata: FlowTaskAlarmMetadata(taskID: item.uuid.uuidString),
                tintColor: .orange
            )
            let configuration: AlarmManager.AlarmConfiguration<FlowTaskAlarmMetadata> = .alarm(
                schedule: .fixed(fire),
                attributes: attributes,
                stopIntent: nil,
                secondaryIntent: nil,
                sound: .default
            )

            Task {
                _ = try? await AlarmManager.shared.schedule(id: item.uuid, configuration: configuration)
            }
            return true
        }
        #endif

        return false
    }

    static func cancelAnniversaryAlarm(_ item: Anniversary) {
        #if canImport(AlarmKit)
        if #available(iOS 26.0, *) {
            try? AlarmManager.shared.cancel(id: item.uuid)
        }
        #endif
    }
}
