import Foundation
import SwiftData

/// 首次启动时建立 3 个清单（工作 / 个人 / 学习）并写入几条示例任务。
///
/// 「是否首次」以库里到底有没有数据为准，而不是 UserDefaults 里的标记：
/// 换版本重装时 UserDefaults 有可能被清掉、SwiftData 里的清单却还在，
/// 只看标记就会再插一遍同样的清单和示例任务，装一次多一份。
/// 现在只要库里已经有清单或任务就完全跳过，并从不会重复。
enum SeedData {
    /// 仅作兼容保留（老版本写过这个键），不再作为播种依据。
    private static let seededKey = "flowtask.didSeed.v1"

    static func seedIfNeeded(context: ModelContext) {
        // 先把历史版本留下的重名清单合并、重复示例任务收成一条，
        // 再判断要不要播种，避免「越装越多」的清单一直留在库里。
        mergeDuplicateLists(context: context)
        removeDuplicatedDemoTasks(context: context)

        let listCount = (try? context.fetchCount(FetchDescriptor<TaskList>())) ?? 0
        let taskCount = (try? context.fetchCount(FetchDescriptor<TaskItem>())) ?? 0
        guard listCount == 0, taskCount == 0 else {
            UserDefaults.standard.set(true, forKey: seededKey)
            return
        }

        let work = TaskList(name: "工作", colorHex: "#4F8DF7", icon: "briefcase.fill", sortOrder: 0)
        let personal = TaskList(name: "个人", colorHex: "#FF9F0A", icon: "person.fill", sortOrder: 1)
        let study = TaskList(name: "学习", colorHex: "#BF5AF2", icon: "book.fill", sortOrder: 2)
        [work, personal, study].forEach { context.insert($0) }

        let urgent = Tag(name: "紧急", colorHex: "#FF453A")
        let focus = Tag(name: "专注", colorHex: "#30D158")
        [urgent, focus].forEach { context.insert($0) }

        let now = Date()
        let calendar = Calendar.current
        func at(_ days: Int, _ hour: Int) -> Date {
            let date = calendar.date(byAdding: .day, value: days, to: now) ?? now
            var components = calendar.dateComponents([.year, .month, .day], from: date)
            components.hour = hour
            components.minute = 0
            return calendar.date(from: components) ?? date
        }

        let tasks: [TaskItem] = [
            TaskItem(
                title: "整理本周工作周报",
                note: "汇总三个项目进展，周五同步给团队。",
                dueDate: at(0, 17),
                reminderEnabled: true,
                reminderMinutesBefore: 30,
                priority: .high,
                tags: [urgent],
                list: work,
                sortOrder: 0,
                isUrgent: true,
                sourceListName: "工作",
                sourceColorHex: "#4F8DF7"
            ),
            TaskItem(
                title: "回复客户邮件",
                dueDate: at(0, 11),
                priority: .medium,
                tags: [],
                list: work,
                sortOrder: 1
            ),
            TaskItem(
                title: "健身房力量训练",
                note: "胸 + 三头，45 分钟。",
                dueDate: at(1, 19),
                reminderEnabled: true,
                reminderMinutesBefore: 60,
                priority: .low,
                tags: [focus],
                list: personal,
                sortOrder: 2,
                sourceListName: "个人",
                sourceColorHex: "#FF9F0A"
            ),
            TaskItem(
                title: "阅读《深度工作》第 4 章",
                dueDate: at(2, 21),
                priority: .medium,
                tags: [focus],
                list: study,
                sortOrder: 3,
                estimatedMinutes: 45,
                sourceListName: "学习",
                sourceColorHex: "#BF5AF2"
            ),
            TaskItem(
                title: "晨间冥想 10 分钟",
                dueDate: at(0, 7),
                priority: .none,
                list: personal,
                recurrence: RecurrenceRule(frequency: .daily, interval: 1),
                sortOrder: 4
            )
        ]

        tasks[0].subtasks = [
            Subtask(title: "收集项目数据", sortOrder: 0),
            Subtask(title: "撰写摘要", sortOrder: 1)
        ]
        tasks[0].subtasks.forEach { context.insert($0) }
        tasks.forEach { context.insert($0) }

        UserDefaults.standard.set(true, forKey: seededKey)
    }

    // MARK: - 清理历史重复

    /// 同名清单（忽略首尾空格与大小写）只保留最早建的那一个，
    /// 其余清单里的任务先移动到保留的清单，再删掉重复清单。
    private static func mergeDuplicateLists(context: ModelContext) {
        let descriptor = FetchDescriptor<TaskList>(sortBy: [SortDescriptor(\.sortOrder)])
        guard let lists = try? context.fetch(descriptor), lists.count > 1 else { return }

        var keepers: [String: TaskList] = [:]
        var duplicates: [TaskList] = []
        for list in lists {
            let key = normalized(list.name)
            if let keeper = keepers[key] {
                for task in list.tasks ?? [] {
                    task.list = keeper
                }
                duplicates.append(list)
            } else {
                keepers[key] = list
            }
        }
        guard !duplicates.isEmpty else { return }
        // 先把任务挪到保留的清单并落盘，再删清单：
        // TaskList.tasks 是 cascade 删除，顺序反了会把并过去的任务一起删掉。
        try? context.save()
        // 清单是级联删除（连带它自己的任务），先登记再删，免得刷新窗口里被视图读到。
        duplicates.forEach { list in
            if let tasks = list.tasks { tasks.forEach { DeadModels.bury($0) } }
            DeadModels.bury(list)
            context.delete(list)
        }
        try? context.save()
    }

    /// 首启示例任务的名字是固定的；历史版本重复播种留下的同名任务
    /// （同一清单内）只保留最早创建的一条。
    private static let demoTaskTitles: Set<String> = [
        "整理本周工作周报",
        "回复客户邮件",
        "健身房力量训练",
        "阅读《深度工作》第 4 章",
        "晨间冥想 10 分钟"
    ]

    private static func removeDuplicatedDemoTasks(context: ModelContext) {
        let descriptor = FetchDescriptor<TaskItem>(sortBy: [SortDescriptor(\.createdDate)])
        guard let tasks = try? context.fetch(descriptor) else { return }

        var seen: Set<String> = []
        var didChange = false
        for task in tasks where demoTaskTitles.contains(task.title) {
            let key = normalized(task.list?.name ?? "") + "|" + task.title
            if seen.contains(key) {
                DeadModels.bury(task)
                context.delete(task)
                didChange = true
            } else {
                seen.insert(key)
            }
        }
        if didChange { try? context.save() }
    }

    private static func normalized(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}
