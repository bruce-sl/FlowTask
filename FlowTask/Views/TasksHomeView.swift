import SwiftUI
import SwiftData

/// 任务首页。
///
/// 1.76 之前这里是 `NavigationSplitView`：一进来先看到「智能清单 / 我的清单」的侧边栏，
/// 点一下才进到任务列表 —— 每次切个清单都要「返回 → 再点」，手机上多一层。
/// 现在改成参考的那种做法：页面直接就是当前清单，标题就是清单名，
/// 左上角一个按钮把清单列表弹出来，选完立刻换。
struct TasksHomeView: View {
    @Environment(\.modelContext) private var context
    @Query(sort: \TaskList.sortOrder) private var lists: [TaskList]
    @Query private var allTasks: [TaskItem]
    @EnvironmentObject private var batchSelection: BatchSelectionCoordinator

    @State private var selection: TaskFilter = .today
    @State private var searchText = ""
    @State private var showingNewList = false
    @State private var showingListManager = false

    private let smartFilters: [TaskFilter] = [.today, .urgent, .upcoming, .inbox, .all, .flagged, .completed]

    var body: some View {
        NavigationStack {
            Group {
                if searchText.trimmingCharacters(in: .whitespaces).isEmpty {
                    TaskListView(filter: selection)
                } else {
                    SearchResultsView(results: searchResults)
                }
            }
            .navigationTitle(searchText.isEmpty ? currentTitle : "搜索")
            .navigationBarTitleDisplayMode(.large)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    filterMenu
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showingNewList = true
                    } label: {
                        Image(systemName: "plus")
                    }
                    .accessibilityLabel("新建清单")
                }
            }
        }
        .searchable(text: $searchText, prompt: "搜索任务、备注或标签")
        .sheet(isPresented: $showingNewList) {
            ListEditorView()
        }
        .sheet(isPresented: $showingListManager) {
            ListManagerView()
        }
        .overlay(alignment: .bottomTrailing) {
            // 多选时底部换成批量操作栏，悬浮加号让位，避免和操作栏叠在一起。
            if !batchSelection.isActive {
                QuickTaskLauncher(initialDate: nil)
            }
        }
    }

    // MARK: 清单切换

    /// 左上角那颗按钮：一个菜单里装下全部清单。
    ///
    /// 用 `Menu` 而不是自绘弹层：菜单自带滚动、分组、勾选态，深色浅色都不用另调。
    private var filterMenu: some View {
        Menu {
            Section("智能清单") {
                ForEach(smartFilters) { filter in
                    Button {
                        selection = filter
                    } label: {
                        Label {
                            Text("\(filter.title)   \(count(for: filter))")
                        } icon: {
                            Image(systemName: filter.systemImage)
                        }
                    }
                }
            }

            if !lists.isEmpty {
                Section("我的清单") {
                    ForEach(lists) { list in
                        Button {
                            selection = .list(list.uuid)
                        } label: {
                            Label {
                                Text("\(list.name)   \(count(for: .list(list.uuid)))")
                            } icon: {
                                Image(systemName: list.icon)
                            }
                        }
                    }
                }
            }

            Section {
                Button {
                    showingNewList = true
                } label: {
                    Label("新建清单", systemImage: "plus.circle")
                }
                Button {
                    showingListManager = true
                } label: {
                    Label("管理清单", systemImage: "slider.horizontal.3")
                }
            }
        } label: {
            Image(systemName: "line.3.horizontal")
                .font(.system(size: 16, weight: .semibold))
        }
        .accessibilityLabel("切换清单")
    }

    private var currentTitle: String {
        if case .list(let uuid) = selection,
           let list = lists.first(where: { $0.uuid == uuid }) {
            return list.name
        }
        return selection.title
    }

    private func count(for filter: TaskFilter) -> Int {
        // 只要条数，不走完整排序（菜单一打开会问十几次，排序完全是浪费）。
        filter.count(in: allTasks)
    }

    private var searchResults: [TaskItem] {
        let key = searchText.trimmingCharacters(in: .whitespaces).lowercased()
        guard !key.isEmpty else { return [] }
        return allTasks.filter { task in
            task.title.lowercased().contains(key)
                || task.note.lowercased().contains(key)
                || task.tags.contains { $0.name.lowercased().contains(key) }
        }
    }
}

// MARK: - 清单管理

/// 侧边栏拆掉之后，清单的删除总得有个地方 —— 放进这个表里，左滑删除。
struct ListManagerView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Query(sort: \TaskList.sortOrder) private var lists: [TaskList]

    @State private var showingNew = false

    var body: some View {
        NavigationStack {
            List {
                ForEach(lists) { list in
                    HStack(spacing: 12) {
                        Image(systemName: list.icon)
                            .foregroundStyle(Color(hex: list.colorHex))
                            .frame(width: 24)
                        Text(list.name)
                        Spacer(minLength: 0)
                        Text("\(list.tasks?.count ?? 0)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .onDelete { offsets in
                    for index in offsets {
                        let list = lists[index]
                        for task in list.tasks ?? [] {
                            let ids = DeletedTaskExternalIDs(
                                reminderID: task.reminderIdentifier,
                                eventID: task.calendarEventIdentifier
                            )
                            NotificationCenter.default.post(name: .flowTaskTaskDidDelete, object: ids)
                        }
                        context.delete(list)
                    }
                    try? context.save()
                }

                Button {
                    showingNew = true
                } label: {
                    Label("新建清单", systemImage: "plus.circle")
                }
            }
            .appPageBackground()
            .navigationTitle("我的清单")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .sheet(isPresented: $showingNew) {
                ListEditorView()
            }
        }
    }
}
