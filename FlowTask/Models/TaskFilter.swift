import Foundation
import SwiftUI

/// 智能清单与自定义清单的统一筛选描述
enum TaskFilter: Hashable, Identifiable {
    case inbox
    case today
    case urgent
    case upcoming
    case all
    case completed
    case flagged
    case list(UUID)
    /// iOS「提醒事项」里的某个系统清单（共享清单也算一个）。
    ///
    /// 任务本来就会同步到系统清单，但以前在 App 里看不到「按系统清单分」这一层：
    /// 共享清单里别人建的任务、用户自己在提醒事项里挪过清单的任务，全都混在智能清单里。
    /// 现在左上角菜单直接把系统的清单列出来，点进去只看这个清单里的任务（只读视图，
    /// 不改归属，也不会因为切清单而把任务搬走）。
    case reminderList(identifier: String, name: String)

    var id: String {
        switch self {
        case .inbox: return "inbox"
        case .today: return "today"
        case .urgent: return "urgent"
        case .upcoming: return "upcoming"
        case .all: return "all"
        case .completed: return "completed"
        case .flagged: return "flagged"
        case .list(let uuid): return "list-\(uuid.uuidString)"
        case .reminderList(let identifier, let name): return "reminder-\(identifier.isEmpty ? name : identifier)"
        }
    }

    var title: String {
        switch self {
        case .inbox: return "收集箱"
        case .today: return "今天"
        case .urgent: return "紧急"
        case .upcoming: return "接下来"
        case .all: return "所有任务"
        case .completed: return "已完成"
        case .flagged: return "已标记"
        case .list: return "清单"
        case .reminderList(_, let name): return name
        }
    }

    var systemImage: String {
        switch self {
        case .inbox: return "tray"
        case .today: return "sun.max"
        case .urgent: return "bolt.fill"
        case .upcoming: return "calendar"
        case .all: return "checklist"
        case .completed: return "checkmark.circle"
        case .flagged: return "flag.fill"
        case .list: return "list.bullet"
        case .reminderList: return "checklist"
        }
    }

    var tint: Color {
        switch self {
        case .inbox: return .blue
        case .today: return .orange
        case .urgent: return .red
        case .upcoming: return .purple
        case .all: return .primary
        case .completed: return .green
        case .flagged: return .red
        case .list: return .blue
        case .reminderList: return .pink
        }
    }

    /// 只做筛选（菜单里数条数用）。
    ///
    /// 清单菜单每打开一次要问 7 个智能清单 + 每个自定义清单各一次，`apply` 还带排序，
    /// 那就是十几次无谓的全量排序。数条数只需要过滤。
    func count(in tasks: [TaskItem]) -> Int {
        filtered(from: tasks).count
    }

    private func filtered(from all: [TaskItem]) -> [TaskItem] {
        // 已经删掉（但可能还在 @Query 上一份快照里）的先摘掉：
        // 下面每个分支都会读 `isCompleted` / `dueDate`，读到已失效模型就是 SIGTRAP。
        let tasks = all.excludingDead()
        let calendar = Calendar.current
        let now = Date()
        let startOfToday = calendar.startOfDay(for: now)
        let endOfToday = calendar.date(byAdding: .day, value: 1, to: startOfToday) ?? now
        let upcomingLimit = calendar.date(byAdding: .day, value: 7, to: endOfToday) ?? now

        switch self {
        case .inbox:
            return tasks.filter { !$0.isCompleted && $0.list == nil }
        case .today:
            return tasks.filter { task in
                guard !task.isCompleted, let due = task.dueDate else { return false }
                return due < endOfToday
            }
        case .urgent:
            return tasks.filter { !$0.isCompleted && $0.isUrgent }
        case .upcoming:
            return tasks.filter { task in
                guard !task.isCompleted, let due = task.dueDate else { return false }
                return due >= endOfToday && due < upcomingLimit
            }
        case .all:
            return tasks.filter { !$0.isCompleted }
        case .completed:
            return tasks.filter { $0.isCompleted }
        case .flagged:
            return tasks.filter { $0.isFlagged }
        case .list(let id):
            return tasks.filter { !$0.isCompleted && $0.list?.uuid == id }
        case .reminderList(let identifier, let name):
            // 优先按 `calendarIdentifier` 精确命中（共享清单 / 同名清单必需）；
            // 老数据只记了名字，标识为空时退回按名字匹配。
            return tasks.filter { task in
                guard !task.isCompleted else { return false }
                if let source = task.sourceListIdentifier, !identifier.isEmpty {
                    return source == identifier
                }
                return task.sourceListName == name
            }
        }
    }

    /// 在内存中筛选 + 排序。对单用户任务量而言足够高效，也避免了动态 SwiftData 谓词的复杂性。
    func apply(to tasks: [TaskItem]) -> [TaskItem] {
        let calendar = Calendar.current
        let list = filtered(from: tasks)
        // 截止日先归一化到当天 0 点，比较时只比特时间戳。
        //
        // 以前比较器里每次都是 `calendar.isDate(_:inSameDayAs:)`：一次排序有 n·log n 次比较，
        // 每次比较两次日历运算 —— 几百条任务就是几千次，勾一条任务/切一次清单都要付一遍。
        // 这是「点一下整页慢半拍」里最实的一笔。
        let keyed = list.map { task -> (task: TaskItem, day: Date?) in
            (task, task.dueDate.map { calendar.startOfDay(for: $0) })
        }
        return keyed.sorted { lhs, rhs in
            let l = lhs.task
            let r = rhs.task
            if l.isCompleted != r.isCompleted { return !l.isCompleted }
            if l.isUrgent != r.isUrgent { return l.isUrgent }

            let lp = l.priority.rawValue
            let rp = r.priority.rawValue
            if lp != rp { return lp > rp }

            switch (lhs.day, rhs.day) {
            case let (ld?, rd?):
                if ld != rd { return ld < rd }
            case (.some, .none): return true
            case (.none, .some): return false
            case (.none, .none): break
            }

            return l.sortOrder < r.sortOrder
        }.map(\.task)
    }
}
