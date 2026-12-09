import SwiftUI
import UIKit

/// 参考滴答清单式任务行：空心圆复选框 + 大标题 + 灰色副标题（清单名 / 时间），
/// 再补充备注预览与一整行状态信息，信息密度更高但层级依旧清晰。
struct TaskRowView: View {
    @AppStorage("strikethroughCompleted") private var strikethroughCompleted = true
    @Environment(\.modelContext) private var context
    @EnvironmentObject private var notificationService: NotificationService
    @EnvironmentObject private var taskMenu: TaskMenuCoordinator

    let task: TaskItem
    let onToggle: () -> Void
    let onFlag: () -> Void

    /// 批量多选：整行点击变成「切换选中」，行内勾选 / 旗标按钮让位给选择样式。
    var selectMode: Bool = false
    var isSelected: Bool = false
    var onSelectToggle: (() -> Void)? = nil

    var body: some View {
        // 这条任务可能已经被删掉了（同步里镜像删除、日历页的删除动画、别处批量删除…）。
        // 已经渲染出来的行在退场动画 / 列表刷新时还会被求值一次 body，
        // 那时读 `task.title` 之类就是 SwiftData 的 `_assertionFailure` —— 直接 SIGTRAP。
        // `isDead` 只比指针，不读任何属性，所以这个判断本身是安全的。
        if DeadModels.isDead(task) {
            EmptyView()
        } else {
            content
        }
    }

    @ViewBuilder
    private var content: some View {
        let meta = metadata
        if selectMode {
            // 多选：整行点击只切换选中，不弹菜单、不进详情。
            Button {
                onSelectToggle?()
            } label: {
                rowContent(meta)
            }
            .buttonStyle(.plain)
            .contentShape(Rectangle())
        } else {
            Button {
                // 只有「点按」才进详情：长按交给系统的 .contextMenu，不会再误跳详情。
                taskMenu.edit(task)
            } label: {
                rowContent(meta)
            }
            .buttonStyle(.plain)
            .contentShape(Rectangle())
            .contextMenu {
                TaskSystemMenuItems(task: task) {
                    taskMenu.edit(task)
                }
            }
        }
    }

    @ViewBuilder
    private func rowContent(_ meta: [MetaItem]) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Button {
                if selectMode {
                    onSelectToggle?()
                } else {
                    onToggle()
                }
            } label: {
                checkIcon
            }
            .buttonStyle(.plain)
            .padding(.top, 1)

            VStack(alignment: .leading, spacing: 6) {
                Text(task.title)
                    .font(.body.weight(.medium))
                    .lineLimit(2)
                    .strikethrough(task.isCompleted && strikethroughCompleted, color: .secondary)
                    .foregroundStyle(task.isCompleted ? .secondary : .primary)
                    .fixedSize(horizontal: false, vertical: true)

                // 「收集箱 07:00」式副标题：清单名 + 完整时间 + 状态
                subtitleRow

                if !task.note.isEmpty {
                    Text(task.note)
                        .font(.caption)
                        .foregroundStyle(Color.secondary.opacity(0.75))
                        .lineLimit(2)
                }

                if !meta.isEmpty {
                    metadataRow(meta)
                }

                if !task.subtasks.isEmpty && task.subtaskProgress > 0 {
                    ProgressView(value: task.subtaskProgress)
                        .tint(sourceColor)
                        .frame(height: 3)
                        .padding(.top, 2)
                }
            }

            Spacer(minLength: 2)

            if !selectMode {
                Button(action: onFlag) {
                    Image(systemName: task.isFlagged ? "flag.fill" : "flag")
                        .font(.subheadline)
                        .foregroundStyle(task.isFlagged ? .orange : Color.secondary.opacity(0.5))
                }
                .buttonStyle(.plain)
                .padding(.top, 3)
            }
        }
        .padding(.vertical, 10)
        .opacity(task.isCompleted ? 0.72 : 1)
    }

    // MARK: - 副标题

    /// 截止时间一行要用的三样东西（文案 / 颜色 / 是否过期），**一次算好**。
    ///
    /// 以前正文里分别调 `due.friendlyDescription`、`dueColor(due)`，颜色里又各调
    /// `isOverdue` / `isToday`：同一行每帧要跑四五次日历运算，一屏十来行、
    /// 一次滑动就是每秒几千次。合成一次之后，这几个判断共用同一份年月日。
    private struct DueMeta {
        let text: String
        let color: Color
    }

    private func dueMeta(_ date: Date) -> DueMeta {
        let calendar = Calendar.current
        let parts = calendar.dateComponents([.hour, .minute, .second, .year, .month, .day], from: date)
        let isDateOnly = (parts.hour ?? 0) == 0 && (parts.minute ?? 0) == 0 && (parts.second ?? 0) == 0
        let time = isDateOnly ? "" : " \(date.chineseTime)"

        // 和「今天 0 点」差几天：跨月、跨年、夏令时都由日历负责，别自己除 86400。
        let startSelf = calendar.startOfDay(for: date)
        let startNow = calendar.startOfDay(for: Date())
        let delta = calendar.dateComponents([.day], from: startNow, to: startSelf).day ?? 0

        let text: String
        switch delta {
        case 0: text = "今天\(time)"
        case 1: text = "明天\(time)"
        default:
            let sameYear = parts.year == calendar.component(.year, from: startNow)
            text = sameYear
                ? "\(date.chineseShortMonthDay)\(time)"
                : "\(date.chineseYearMonthDay)\(time)"
        }

        let color: Color
        if task.isCompleted {
            color = .secondary
        } else if date < Date() {
            color = .red
        } else if delta == 0 {
            color = .orange
        } else {
            color = .secondary
        }
        return DueMeta(text: text, color: color)
    }

    private var subtitleRow: some View {
        let due = task.dueDate
        let meta = due.map { dueMeta($0) }

        return HStack(alignment: .firstTextBaseline, spacing: 8) {
            HStack(spacing: 4) {
                Circle()
                    .fill(sourceColor)
                    .frame(width: 6, height: 6)
                Text(listName)
                    .font(.footnote)
                    .lineLimit(1)
            }

            if let meta {
                Text(meta.text)
                    .font(.footnote.monospacedDigit())
                    .foregroundStyle(meta.color)
                    .lineLimit(1)
            } else {
                Text("未排期")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            if task.reminderEnabled {
                Image(systemName: "bell.fill")
                    .font(.caption2)
                    .foregroundStyle(.secondary.opacity(0.7))
            }
            if task.hasLocation {
                Image(systemName: "mappin.circle.fill")
                    .font(.caption2)
                    .foregroundStyle(.blue.opacity(0.8))
            }
        }
        .foregroundStyle(.secondary)
    }

    // MARK: - 状态信息

    private struct MetaItem: Identifiable {
        let id: String
        let icon: String
        let text: String
        let tint: Color
    }

    private var metadata: [MetaItem] {
        var items: [MetaItem] = []
        if task.isUrgent {
            items.append(MetaItem(id: "urgent", icon: "bolt.fill", text: "紧急", tint: .red))
        }
        if task.priority != .none {
            items.append(MetaItem(
                id: "priority",
                icon: "exclamationmark",
                text: "优先级\(task.priority.label)",
                tint: task.priority == .high ? .red : (task.priority == .medium ? .orange : .blue)
            ))
        }
        if let recurrence = task.recurrence {
            items.append(MetaItem(
                id: "recurrence",
                icon: "repeat",
                text: recurrence.frequency.label,
                tint: .purple
            ))
        }
        if !task.subtasks.isEmpty {
            items.append(MetaItem(
                id: "subtasks",
                icon: "checklist",
                text: "\(task.subtasks.count - task.incompleteSubtaskCount)/\(task.subtasks.count)",
                tint: .secondary
            ))
        }
        if !task.imageData.isEmpty {
            items.append(MetaItem(
                id: "images",
                icon: "photo",
                text: "\(task.imageData.count)",
                tint: .secondary
            ))
        }
        if task.hasLocation {
            items.append(MetaItem(
                id: "location",
                icon: "mappin.and.ellipse",
                text: task.locationTrigger.label,
                tint: .blue
            ))
        }
        for tag in task.tags.prefix(2) {
            items.append(MetaItem(
                id: "tag-\(tag.uuid)",
                icon: "number",
                text: tag.name,
                tint: Color(hex: tag.colorHex)
            ))
        }
        return items
    }

    private func metadataRow(_ items: [MetaItem]) -> some View {
        HStack(spacing: 10) {
            ForEach(items) { item in
                HStack(spacing: 3) {
                    Image(systemName: item.icon)
                        .font(.caption2)
                    Text(item.text)
                        .font(.caption2)
                        .lineLimit(1)
                }
                .foregroundStyle(item.tint.opacity(0.9))
            }
        }
        .lineLimit(1)
    }

    // MARK: - 辅助

    /// 多选时圆圈表示「是否被选中」，平时表示「是否完成」。
    ///
    /// 完成态不再固定用系统绿，而是「清单色压暗一档」的实心圆 + 白对勾：
    /// 保留清单识别度，同时把视觉权重降下来，和已完成该有的存在感一致。
    @ViewBuilder
    private var checkIcon: some View {
        if selectMode {
            Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                .font(.system(size: 23, weight: .light))
                .foregroundStyle(isSelected ? Color.accentColor : Color.secondary.opacity(0.45))
        } else if task.isCompleted {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 23, weight: .light))
                .symbolRenderingMode(.palette)
                .foregroundStyle(
                    Color.white.opacity(0.92),
                    sourceColor.dimmed(brightness: 0.62)
                )
        } else {
            Image(systemName: "circle")
                .font(.system(size: 23, weight: .light))
                .foregroundStyle(sourceColor.opacity(0.8))
        }
    }

    private var listName: String {
        if let name = task.sourceListName, !name.isEmpty { return name }
        if let name = task.list?.name, !name.isEmpty { return name }
        return "收集箱"
    }

    private var sourceColor: Color {
        if let hex = task.sourceColorHex, !hex.isEmpty { return Color(hex: hex) }
        if let list = task.list { return Color(hex: list.colorHex) }
        return task.priority == .high ? .red : Color.accentColor
    }
}
