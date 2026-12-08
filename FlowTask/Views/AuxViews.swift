import SwiftUI
import SwiftData

// MARK: - 搜索结果

struct SearchResultsView: View {
    @Environment(\.modelContext) private var context
    @EnvironmentObject private var notificationService: NotificationService
    @EnvironmentObject private var taskMenu: TaskMenuCoordinator

    let results: [TaskItem]

    var body: some View {
        Group {
            if results.isEmpty {
                ContentUnavailableView.search
            } else {
                List {
                    Section("\(results.count) 条结果") {
                        ForEach(results) { task in
                            TaskRowView(
                                task: task,
                                onToggle: {
                                    TaskActions.toggleCompletion(
                                        task,
                                        context: context,
                                        notificationService: notificationService
                                    )
                                },
                                onFlag: {
                                    TaskActions.toggleFlag(task, context: context)
                                }
                            )
                            .swipeActions(edge: .leading, allowsFullSwipe: true) {
                                Button {
                                    TaskActions.toggleUrgent(
                                        task,
                                        context: context,
                                        notificationService: notificationService
                                    )
                                } label: {
                                    Label(task.isUrgent ? "取消紧急" : "紧急", systemImage: "bolt.fill")
                                }
                                .tint(.red)
                            }
                            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                Button {
                                    TaskActions.toggleFlag(task, context: context)
                                } label: {
                                    Label(task.isFlagged ? "取消标记" : "标记", systemImage: "flag.fill")
                                }
                                .tint(.orange)

                                Button(role: .destructive) {
                                    TaskActions.delete(
                                        task,
                                        context: context,
                                        notificationService: notificationService
                                    )
                                } label: {
                                    Label("删除", systemImage: "trash")
                                }
                            }
                        }
                    }
                }
                .appPageBackground()
                .listStyle(.insetGrouped)
            }
        }
        .navigationTitle("搜索结果")
    }
}

// MARK: - 新建清单

struct ListEditorView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss

    @State private var name = ""
    @State private var colorHex = "#4F8DF7"
    @State private var icon = "list.bullet"

    private let colors = ["#4F8DF7", "#FF453A", "#FF9F0A", "#30D158", "#BF5AF2", "#64D2FF", "#8E8E93"]
    private let icons = ["list.bullet", "briefcase.fill", "person.fill", "book.fill", "house.fill", "figure.walk", "heart.fill", "star.fill"]

    var body: some View {
        NavigationStack {
            Form {
                Section("清单信息") {
                    TextField("清单名称", text: $name)
                    Label("图标", systemImage: icon)
                }

                Section("图标") {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 4), spacing: 12) {
                        ForEach(icons, id: \.self) { item in
                            Button {
                                icon = item
                            } label: {
                                Image(systemName: item)
                                    .font(.title3)
                                    .frame(width: 44, height: 44)
                                    .background(icon == item ? Color.blue.opacity(0.18) : Color.secondary.opacity(0.08),
                                                in: RoundedRectangle(cornerRadius: 10))
                                    .foregroundStyle(icon == item ? .blue : .primary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 4)
                }

                Section("颜色") {
                    HStack(spacing: 14) {
                        ForEach(colors, id: \.self) { color in
                            Circle()
                                .fill(Color(hex: color))
                                .frame(width: 28, height: 28)
                                .overlay {
                                    if colorHex == color {
                                        Image(systemName: "checkmark")
                                            .font(.caption.weight(.bold))
                                            .foregroundStyle(.white)
                                    }
                                }
                                .onTapGesture { colorHex = color }
                        }
                    }
                }
            }
            .appPageBackground()
            .navigationTitle("新建清单")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("创建") { create() }
                        .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
    }

    private func create() {
        let list = TaskList(
            name: name.trimmingCharacters(in: .whitespacesAndNewlines),
            colorHex: colorHex,
            icon: icon,
            sortOrder: 100
        )
        context.insert(list)
        try? context.save()
        dismiss()
    }
}

// MARK: - 长按任务快捷菜单

/// 所有任务行与周视图任务卡共用：删除、标记、紧急全屏闹钟。
struct TaskQuickActionsMenu: View {
    @Environment(\.modelContext) private var context
    @EnvironmentObject private var notificationService: NotificationService

    let task: TaskItem

    var body: some View {
        Button {
            TaskActions.toggleCompletion(
                task,
                context: context,
                notificationService: notificationService
            )
        } label: {
            Label(
                task.isCompleted ? "取消完成" : "标记完成",
                systemImage: task.isCompleted ? "circle" : "checkmark.circle"
            )
        }

        Button {
            TaskActions.toggleFlag(task, context: context)
        } label: {
            Label(
                task.isFlagged ? "取消标记" : "标记",
                systemImage: task.isFlagged ? "flag.slash" : "flag.fill"
            )
        }

        Button {
            TaskActions.toggleUrgent(
                task,
                context: context,
                notificationService: notificationService
            )
        } label: {
            Label(
                task.isUrgent ? "取消紧急" : "紧急（全屏闹钟）",
                systemImage: "bolt.fill"
            )
        }

        Divider()

        Button(role: .destructive) {
            // 带上事务：被删的任务从列表里收起、下面的行上移才有动画，
            // 否则会「啪」一下消失，看起来像卡住后突然跳过一帧。
            withAnimation(.easeInOut(duration: 0.22)) {
                TaskActions.delete(
                    task,
                    context: context,
                    notificationService: notificationService
                )
            }
        } label: {
            Label("删除", systemImage: "trash")
        }
    }
}
