import SwiftUI
import SwiftData
import UIKit

/// 系统原生 `.contextMenu` 的任务操作项。
/// - UI：iOS 原生长按菜单（从手指位置弹出、系统毛玻璃、系统动画、不越界）。
/// - 内容与顺序：与 v1.10 自定义菜单完全一致。
struct TaskSystemMenuItems: View {
    @Environment(\.modelContext) private var context
    @EnvironmentObject private var notificationService: NotificationService
    @EnvironmentObject private var syncService: SyncService
    @EnvironmentObject private var taskMenu: TaskMenuCoordinator
    @Query(sort: \TaskList.sortOrder) private var localLists: [TaskList]

    let task: TaskItem
    let onEdit: () -> Void

    private var calendar: Calendar { Calendar.current }

    var body: some View {
        // 第 1 组：编辑 / 删除
        Button {
            onEdit()
        } label: {
            Label("编辑", systemImage: "square.and.pencil")
        }

        // 删除不直接执行：先弹确认框，防止误触丢任务。
        Button(role: .destructive) {
            taskMenu.requestDelete(task)
        } label: {
            Label("删除", systemImage: "trash")
        }

        // 第 2 组：提醒事项列表（v1.10 中位于编辑/删除之后）
        Section {
            Menu {
                ForEach(listOptions, id: \.title) { option in
                    Button {
                        TaskActions.assign(
                            listName: option.title, colorHex: option.colorHex,
                            sourceIdentifier: option.identifier, to: task,
                            context: context, existingLists: localLists
                        )
                    } label: {
                        Label {
                            Text(option.title)
                        } icon: {
                            // 系统菜单默认把图标染成纯色，颜色会「全白」。
                            // 用 alwaysOriginal 的位图才能保留每个清单自己的颜色。
                            Image(uiImage: Self.listDot(
                                hex: option.colorHex,
                                selected: task.sourceListName == option.title
                            ))
                        }
                    }
                }
            } label: {
                Label("提醒事项列表", systemImage: "list.bullet")
            }
        }

        // 第 3 组：完成 / 旗标 / 紧急
        Section {
            Button {
                TaskActions.toggleCompletion(
                    task, context: context,
                    notificationService: notificationService
                )
            } label: {
                Label(task.isCompleted ? "取消完成" : "完成",
                      systemImage: task.isCompleted ? "circle" : "checkmark.circle")
            }

            Button {
                TaskActions.toggleFlag(task, context: context)
            } label: {
                Label(task.isFlagged ? "取消旗标" : "旗标",
                      systemImage: task.isFlagged ? "flag.slash" : "flag")
            }

            Button {
                TaskActions.toggleUrgent(
                    task, context: context,
                    notificationService: notificationService
                )
            } label: {
                Label(task.isUrgent ? "取消紧急" : "紧急（全屏闹钟）",
                      systemImage: "bolt.fill")
            }
        }

        // 第 4 组：优先级 / 快速移动
        Section {
            Menu {
                ForEach(Priority.allCases, id: \.self) { level in
                    Button {
                        TaskActions.setPriority(level, for: task, context: context)
                    } label: {
                        Label(level.label,
                              systemImage: task.priority == level ? "checkmark" : "circle")
                    }
                }
            } label: {
                Label("优先级 · \(task.priority.label)", systemImage: "exclamationmark.3")
            }

            Menu {
                ForEach(moveOptions) { option in
                    Button {
                        TaskActions.move(
                            task, to: option.date, context: context,
                            notificationService: notificationService, calendar: calendar
                        )
                    } label: {
                        Label(option.label, systemImage: "calendar")
                    }
                }
            } label: {
                Label("快速移动", systemImage: "arrow.right.circle")
            }
        }

        // 第 5 组：跳过 / 复制
        Section {
            Button {
                TaskActions.skipOneDay(
                    task, context: context,
                    notificationService: notificationService
                )
            } label: {
                Label("跳过（顺延一天）", systemImage: "forward.fill")
            }

            Button {
                TaskActions.duplicate(
                    task, context: context,
                    notificationService: notificationService
                )
            } label: {
                Label("复制", systemImage: "doc.on.doc")
            }
        }
    }

    // MARK: - 选项数据

    /// 清单颜色圆点：直接画成彩色位图。
    /// 系统菜单默认把图标当模板染成单色，只有 alwaysOriginal 的位图才保得住颜色，
    /// 这正是之前「圆框全是空白/白色」的原因。
    static func listDot(hex: String, selected: Bool) -> UIImage {
        let size = CGSize(width: 18, height: 18)
        let renderer = UIGraphicsImageRenderer(size: size)
        let image = renderer.image { _ in
            let dot = CGRect(x: 3, y: 3, width: 12, height: 12)
            let path = UIBezierPath(ovalIn: dot)
            UIColor(hex: hex).setFill()
            path.fill()

            if selected {
                let configuration = UIImage.SymbolConfiguration(pointSize: 8, weight: .bold)
                if let check = UIImage(systemName: "checkmark", withConfiguration: configuration) {
                    let tinted = check.withTintColor(.white, renderingMode: .alwaysOriginal)
                    let side = tinted.size
                    tinted.draw(in: CGRect(
                        x: dot.midX - side.width / 2,
                        y: dot.midY - side.height / 2,
                        width: side.width,
                        height: side.height
                    ))
                }
            }
        }
        return image.withRenderingMode(.alwaysOriginal)
    }

    private struct MoveOption: Identifiable {
        let label: String
        let date: Date
        var id: TimeInterval { date.timeIntervalSince1970 }
    }

    private struct ListOption {
        let title: String
        let colorHex: String
        let identifier: String?
    }

    private var listOptions: [ListOption] {
        let options = syncService.availableLists(for: .reminder)
        if options.isEmpty {
            return localLists.map { ListOption(title: $0.name, colorHex: $0.colorHex, identifier: nil) }
        }
        return options.map {
            ListOption(title: $0.title, colorHex: $0.colorHex, identifier: $0.identifier)
        }
    }

    private var moveOptions: [MoveOption] {
        let today = calendar.startOfDay(for: Date())
        var result: [MoveOption] = [MoveOption(label: "今天", date: today)]
        let formatter = DateFormatter()
        formatter.locale = Date.chineseLocale
        formatter.dateFormat = "EEEE"
        for offset in 1...7 {
            guard let date = calendar.date(byAdding: .day, value: offset, to: today) else { continue }
            var label = formatter.string(from: date)
            if offset == 1 { label += "（明天）" }
            if offset == 7 { label += "（下周）" }
            result.append(MoveOption(label: label, date: date))
        }
        return result
    }
}
