import SwiftUI
import SwiftData
import PhotosUI

private struct SubtaskDraft: Identifiable {
    let id = UUID()
    let existing: Subtask?
    var title: String
    var done: Bool
}

struct TaskEditorView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var notificationService: NotificationService
    @EnvironmentObject private var syncService: SyncService

    @Query(sort: \TaskList.sortOrder) private var lists: [TaskList]
    @Query(sort: \Tag.name) private var allTags: [Tag]

    let task: TaskItem?

    @State private var title = ""
    @State private var note = ""
    @State private var hasDueDate = false
    @State private var dueDate = Date()
    @State private var hasReminder = false
    @State private var reminderOffset = 0
    @State private var priority: Priority = .none
    @State private var selectedListID: UUID?
    @State private var selectedTags: Set<UUID> = []
    @State private var subtasks: [SubtaskDraft] = []
    @State private var newSubtaskTitle = ""
    @State private var newTagTitle = ""
    @State private var hasRecurrence = false
    @State private var frequency: RecurrenceFrequency = .daily
    @State private var interval = 1
    @State private var weekdays: Set<Int> = []
    @State private var dayOfMonth = 1
    @State private var isFlagged = false
    @State private var isUrgent = false
    @State private var externalSyncEnabled = true
    @State private var externalTarget: ExternalTarget = .reminder
    @State private var externalListName = "FlowTask"
    @State private var showingDeleteConfirm = false
    @State private var pendingTags: [Tag] = []

    // 附图
    @State private var selectedPhotos: [PhotosPickerItem] = []
    @State private var images: [Data] = []
    @State private var showingImageViewer = false
    @State private var viewerIndex = 0

    // 地址与地理围栏提醒
    @State private var addressInput = ""
    @State private var locationTitle = ""
    @State private var locationLatitude: Double?
    @State private var locationLongitude: Double?
    @State private var locationRadius = 200.0
    @State private var locationTrigger: LocationTrigger = .none
    @State private var isResolvingAddress = false
    @State private var addressError = ""

    private let reminderOptions: [(String, Int)] = [
        ("准时", 0), ("5 分钟前", 5), ("15 分钟前", 15),
        ("30 分钟前", 30), ("1 小时前", 60), ("1 天前", 1440)
    ]
    private let weekdaySymbols = ["日", "一", "二", "三", "四", "五", "六"]

    private var externalListOptions: [ExternalCalendarOption] {
        var options = syncService.availableLists(for: externalTarget)
        if !options.contains(where: { $0.title == externalListName }) {
            options.insert(
                ExternalCalendarOption(title: externalListName, colorHex: "#4F8DF7"),
                at: 0
            )
        }
        return options
    }

    private var displayTags: [Tag] {
        allTags + pendingTags.filter { pending in
            !allTags.contains { $0.uuid == pending.uuid }
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("任务") {
                    // 标题允许换行：以前是单行 TextField，长标题只会显示开头一截 +「…」，
                    // 用户根本看不到自己写的后半句。`axis: .vertical` 让它随内容长高，
                    // 最多 5 行（再长就自己滚，不会把整个表单顶下去）。
                    TextField("标题", text: $title, axis: .vertical)
                        .lineLimit(1...5)
                    TextEditor(text: $note)
                        .frame(minHeight: 80)
                        .overlay(alignment: .topLeading) {
                            if note.isEmpty {
                                Text("备注（可选，输入链接会自动识别）")
                                    .foregroundStyle(.secondary)
                                    .padding(.top, 8)
                                    .padding(.leading, 4)
                                    .allowsHitTesting(false)
                            }
                        }
                    if !note.detectedLinks.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(Array(note.detectedLinks.prefix(5)), id: \.self) { url in
                                Link(destination: url) {
                                    HStack(spacing: 6) {
                                        Image(systemName: "link")
                                        Text(url.absoluteString)
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                    }
                                    .font(.caption)
                                }
                            }
                        }
                    }
                }

                Section("图片") {
                    PhotosPicker(selection: $selectedPhotos, maxSelectionCount: 6, matching: .images) {
                        Label("添加图片", systemImage: "photo.on.rectangle.angled")
                    }
                    if !images.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 10) {
                                ForEach(images.indices, id: \.self) { index in
                                    if let image = UIImage(data: images[index]) {
                                        Button {
                                            viewerIndex = index
                                            showingImageViewer = true
                                        } label: {
                                            Image(uiImage: image)
                                                .resizable()
                                                .scaledToFill()
                                                .frame(width: 72, height: 72)
                                                .clipShape(RoundedRectangle(cornerRadius: 8))
                                        }
                                        .buttonStyle(.plain)
                                        .overlay(alignment: .topTrailing) {
                                            Button {
                                                images.remove(at: index)
                                            } label: {
                                                Image(systemName: "xmark.circle.fill")
                                                    .foregroundStyle(.white)
                                                    .shadow(radius: 2)
                                            }
                                            .buttonStyle(.plain)
                                        }
                                        .accessibilityLabel("查看第 \(index + 1) 张图片")
                                    }
                                }
                            }
                        }
                        .frame(height: 82)
                        Text("轻点图片可全屏查看")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                }

                Section("时间") {
                    Toggle("设置截止时间", isOn: $hasDueDate)
                    if hasDueDate {
                        DatePicker("日期与时间", selection: $dueDate)
                        Toggle("提醒我", isOn: $hasReminder)
                        if hasReminder {
                            Picker("提醒时间", selection: $reminderOffset) {
                                ForEach(reminderOptions.indices, id: \.self) { index in
                                    Text(reminderOptions[index].0).tag(reminderOptions[index].1)
                                }
                            }
                        }
                    }
                }

                Section("地址与位置提醒") {
                    HStack {
                        TextField("输入地址，例如：北京市朝阳区三里屯", text: $addressInput)
                        Button {
                            resolveAddress()
                        } label: {
                            if isResolvingAddress {
                                ProgressView()
                            } else {
                                Text("定位")
                            }
                        }
                        .disabled(addressInput.trimmingCharacters(in: .whitespaces).isEmpty || isResolvingAddress)
                    }
                    if !addressError.isEmpty {
                        Text(addressError)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                    if let latitude = locationLatitude, let longitude = locationLongitude {
                        HStack(spacing: 6) {
                            Image(systemName: "mappin.and.ellipse")
                                .foregroundStyle(.blue)
                            Text(locationTitle.isEmpty ? addressInput : locationTitle)
                                .font(.subheadline)
                                .lineLimit(1)
                            Spacer()
                            Button("清除") { clearLocation() }
                                .font(.caption)
                        }
                        Text("坐标：\(String(format: "%.5f", latitude)), \(String(format: "%.5f", longitude))")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        Stepper("提醒范围：\(Int(locationRadius)) 米", value: $locationRadius, in: 100...2000, step: 50)
                        Picker("提醒方式", selection: $locationTrigger) {
                            ForEach(LocationTrigger.allCases) { item in
                                Label(item.label, systemImage: item.systemImage).tag(item)
                            }
                        }
                    }
                }

                Section("组织") {
                    Picker("优先级", selection: $priority) {
                        ForEach(Priority.allCases) { level in
                            Text("\(level.symbol) \(level.label)").tag(level)
                        }
                    }
                    Picker("所属清单", selection: $selectedListID) {
                        Text("无（收集箱）").tag(nil as UUID?)
                        ForEach(lists) { list in
                            Text(list.name).tag(list.uuid as UUID?)
                        }
                    }
                    Toggle("标记星标", isOn: $isFlagged)
                    Toggle("紧急任务", isOn: $isUrgent)
                    if isUrgent {
                        Text("iOS 26 会在到期时显示全屏紧急闹钟；旧系统使用普通通知。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Section("同步目标") {
                    Picker("写入位置", selection: $externalTarget) {
                        ForEach(ExternalTarget.allCases) { item in
                            Label(item.label, systemImage: item.systemImage).tag(item)
                        }
                    }
                    .pickerStyle(.segmented)
                    .onChange(of: externalTarget) { newTarget in
                        externalListName = syncService.defaultListTitle(for: newTarget)
                            ?? externalListOptions.first?.title
                            ?? "FlowTask"
                    }
                    Picker("系统清单", selection: $externalListName) {
                        ForEach(externalListOptions) { option in
                            HStack {
                                Circle().fill(Color(hex: option.colorHex)).frame(width: 8, height: 8)
                                Text(option.title)
                            }
                            .tag(option.title)
                        }
                    }
                    .pickerStyle(.menu)
                    Toggle("同步到外部应用", isOn: $externalSyncEnabled)
                }

                Section("标签") {
                    ForEach(displayTags, id: \.uuid) { tag in
                        Button {
                            if selectedTags.contains(tag.uuid) {
                                selectedTags.remove(tag.uuid)
                            } else {
                                selectedTags.insert(tag.uuid)
                            }
                        } label: {
                            HStack {
                                Image(systemName: selectedTags.contains(tag.uuid)
                                      ? "checkmark.circle.fill" : "circle")
                                Circle()
                                    .fill(Color(hex: tag.colorHex))
                                    .frame(width: 10, height: 10)
                                Text(tag.name)
                            }
                            .foregroundStyle(.primary)
                        }
                    }
                    HStack {
                        TextField("新标签名称", text: $newTagTitle)
                        Button("添加") { addTag() }
                            .disabled(newTagTitle.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }

                Section("子任务") {
                    ForEach(subtasks) { draft in
                        HStack {
                            Button {
                                if let index = subtasks.firstIndex(where: { $0.id == draft.id }) {
                                    subtasks[index].done.toggle()
                                }
                            } label: {
                                Image(systemName: draft.done ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(draft.done ? .green : .secondary)
                            }
                            .buttonStyle(.plain)
                            TextField("子任务", text: binding(for: draft.id))
                        }
                    }
                    .onDelete { offsets in
                        subtasks.remove(atOffsets: offsets)
                    }
                    HStack {
                        TextField("添加子任务", text: $newSubtaskTitle)
                        Button("添加") { addSubtask() }
                            .disabled(newSubtaskTitle.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }

                Section("重复") {
                    Toggle("重复任务", isOn: $hasRecurrence)
                    if hasRecurrence {
                        Picker("频率", selection: $frequency) {
                            ForEach(RecurrenceFrequency.allCases) { item in
                                Text(item.label).tag(item)
                            }
                        }
                        Stepper("每 \(interval) \(frequency.unitLabel)", value: $interval, in: 1...99)
                        if frequency == .weekly {
                            HStack(spacing: 8) {
                                ForEach(1...7, id: \.self) { day in
                                    Button {
                                        if weekdays.contains(day) { weekdays.remove(day) }
                                        else { weekdays.insert(day) }
                                    } label: {
                                        Text(weekdaySymbols[day - 1])
                                            .font(.caption.weight(.semibold))
                                            .frame(width: 28, height: 28)
                                            .background(weekdays.contains(day)
                                                        ? Color.blue : Color.secondary.opacity(0.15),
                                                        in: Circle())
                                            .foregroundStyle(weekdays.contains(day) ? .white : .primary)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                        if frequency == .monthly {
                            Stepper("每月第 \(dayOfMonth) 天", value: $dayOfMonth, in: 1...31)
                        }
                    }
                }

                if task != nil {
                    Section {
                        Button("删除任务", role: .destructive) {
                            showingDeleteConfirm = true
                        }
                    }
                }
            }
            .appPageBackground()
            .navigationTitle(task == nil ? "新建任务" : "编辑任务")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { save() }
                        .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .onAppear(perform: load)
            .onChange(of: selectedPhotos) { newItems in
                guard !newItems.isEmpty else { return }
                Task {
                    for item in newItems {
                        if let data = try? await item.loadTransferable(type: Data.self),
                           !images.contains(data) {
                            images.append(ImageCompressor.compress(data))
                        }
                    }
                    selectedPhotos = []
                }
            }
            .alert("删除任务", isPresented: $showingDeleteConfirm) {
                Button("取消", role: .cancel) {}
                Button("删除", role: .destructive) { deleteTask() }
            } message: {
                Text("删除后无法恢复，任务提醒也会一并取消。")
            }
            .fullScreenCover(isPresented: $showingImageViewer) {
                ImageViewerPager(images: images, index: $viewerIndex)
            }
        }
    }

    // MARK: - 交互

    private func binding(for id: UUID) -> Binding<String> {
        Binding(
            get: { subtasks.first { $0.id == id }?.title ?? "" },
            set: { value in
                if let index = subtasks.firstIndex(where: { $0.id == id }) {
                    subtasks[index].title = value
                }
            }
        )
    }

    private func addSubtask() {
        let name = newSubtaskTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        subtasks.append(SubtaskDraft(existing: nil, title: name, done: false))
        newSubtaskTitle = ""
    }

    private func addTag() {
        let name = newTagTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        let tag = Tag(name: name)
        context.insert(tag)
        pendingTags.append(tag)
        selectedTags.insert(tag.uuid)
        newTagTitle = ""
        try? context.save()
    }

    private func load() {
        guard let task else {
            externalTarget = .reminder
            externalListName = syncService.defaultListTitle(for: .reminder) ?? "FlowTask"
            return
        }
        title = task.title
        note = task.note
        images = task.imageData
        locationTitle = task.locationTitle ?? ""
        addressInput = task.locationTitle ?? ""
        locationLatitude = task.locationLatitude
        locationLongitude = task.locationLongitude
        locationRadius = task.locationRadius
        locationTrigger = task.locationTrigger
        hasDueDate = task.dueDate != nil
        dueDate = task.dueDate ?? Date()
        hasReminder = task.reminderEnabled
        reminderOffset = task.reminderMinutesBefore
        priority = task.priority
        selectedListID = task.list?.uuid
        selectedTags = Set(task.tags.map { $0.uuid })
        isFlagged = task.isFlagged
        isUrgent = task.isUrgent
        externalSyncEnabled = task.externalSyncEnabled
        externalTarget = task.externalTarget
        externalListName = task.sourceListName
            ?? syncService.defaultListTitle(for: externalTarget)
            ?? "FlowTask"

        subtasks = task.subtasks
            .sorted { $0.sortOrder < $1.sortOrder }
            .map { SubtaskDraft(existing: $0, title: $0.title, done: $0.isCompleted) }

        if let rule = task.recurrence {
            hasRecurrence = true
            frequency = rule.frequency
            interval = rule.interval
            weekdays = Set(rule.weekdays)
            dayOfMonth = rule.dayOfMonth
        }
    }

    private func save() {
        let target: TaskItem
        if let task {
            target = task
        } else {
            target = TaskItem()
            context.insert(target)
        }

        target.title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        target.note = note
        target.imageData = images
        target.locationTitle = locationTitle.isEmpty ? nil : locationTitle
        target.locationLatitude = locationTrigger == .none ? nil : locationLatitude
        target.locationLongitude = locationTrigger == .none ? nil : locationLongitude
        target.locationRadius = locationRadius
        target.locationTrigger = locationTrigger
        target.dueDate = hasDueDate ? dueDate : nil
        // 紧急任务必须有提醒：全屏闹钟依赖「提醒开着 + 有截止时间」，
        // 否则用户勾了紧急却什么都不会响。
        target.reminderEnabled = hasDueDate && (hasReminder || isUrgent)
        target.reminderMinutesBefore = reminderOffset
        target.priority = priority
        var resolvedList = lists.first { $0.uuid == selectedListID }
        if resolvedList == nil {
            let option = externalListOptions.first { $0.title == externalListName }
            let created = TaskList(
                name: externalListName,
                colorHex: option?.colorHex ?? "#4F8DF7",
                icon: externalTarget == .calendar ? "calendar" : "list.bullet",
                sortOrder: 50
            )
            context.insert(created)
            resolvedList = created
        }
        target.list = resolvedList
        target.tags = displayTags.filter { selectedTags.contains($0.uuid) }
        target.isFlagged = isFlagged
        target.isUrgent = isUrgent
        target.externalSyncEnabled = externalSyncEnabled
        target.externalTarget = externalTarget
        target.sourceListName = externalListName
        if let option = externalListOptions.first(where: { $0.title == externalListName }) {
            target.sourceColorHex = option.colorHex
            // 同名清单 / 共享清单靠这个标识精确写回；只存名字会写错清单。
            target.sourceListIdentifier = option.identifier
            resolvedList?.colorHex = option.colorHex
        } else {
            target.sourceListIdentifier = nil
        }
        target.needsExternalSync = true

        var updatedSubtasks: [Subtask] = []
        for draft in subtasks where !draft.title.trimmingCharacters(in: .whitespaces).isEmpty {
            let item = draft.existing ?? Subtask()
            if item.modelContext == nil { context.insert(item) }
            item.title = draft.title
            item.isCompleted = draft.done
            item.sortOrder = updatedSubtasks.count
            updatedSubtasks.append(item)
        }
        let keptIDs = Set(updatedSubtasks.map { $0.persistentModelID })
        for old in target.subtasks where !keptIDs.contains(old.persistentModelID) {
            context.delete(old)
        }
        target.subtasks = updatedSubtasks

        if hasRecurrence {
            let rule = target.recurrence ?? RecurrenceRule()
            if rule.modelContext == nil { context.insert(rule) }
            rule.frequency = frequency
            rule.interval = max(1, interval)
            rule.weekdays = weekdays.sorted()
            rule.dayOfMonth = dayOfMonth
            target.recurrence = rule
        } else {
            if let old = target.recurrence { context.delete(old) }
            target.recurrence = nil
        }

        try? context.save()
        TaskActions.refreshReminder(target, notificationService: notificationService)
        // 改期也要让**整个窗口**重算一遍，不能只排自己那一条：
        // 系统只留最近 64 条待发通知，把任务改到更远的日子时，它会被后面的一批挤掉，
        // 客户端毫无感知 —— 现象就是「改到 12 月 2 日，到点一声不响」。
        // 和拖拽改期（`TaskActions.move`）走同一条：force = false，只有真超预算才动全窗口。
        // `notificationService` 是 `@EnvironmentObject`（非可选），这里不能写 `?.`。
        notificationService.rescheduleWindow(context: context, force: false)
        NotificationCenter.default.post(name: .flowTaskDataDidChange, object: nil)
        dismiss()
    }

    private func resolveAddress() {
        let query = addressInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return }
        isResolvingAddress = true
        addressError = ""
        LocationReminderService.requestAuthorizationIfNeeded()
        Task {
            if let result = await LocationReminderService.geocode(query) {
                locationTitle = result.title
                addressInput = result.title
                locationLatitude = result.latitude
                locationLongitude = result.longitude
                if locationTrigger == .none { locationTrigger = .arrive }
            } else {
                addressError = "没有找到这个地址，请换个描述再试。"
            }
            isResolvingAddress = false
        }
    }

    private func clearLocation() {
        locationTitle = ""
        addressInput = ""
        locationLatitude = nil
        locationLongitude = nil
        locationTrigger = .none
        addressError = ""
    }

    private func deleteTask() {
        guard let task else { return }
        TaskActions.delete(task, context: context, notificationService: notificationService)
        dismiss()
    }
}

// MARK: - 全屏图片查看器

/// 多张图片横滑 + 双指缩放 + 双击缩放。
private struct ImageViewerPager: View {
    @Environment(\.dismiss) private var dismiss

    let images: [Data]
    @Binding var index: Int

    var body: some View {
        NavigationStack {
            TabView(selection: $index) {
                ForEach(images.indices, id: \.self) { i in
                    ZoomableImage(data: images[i])
                        .tag(i)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: images.count > 1 ? .automatic : .never))
            .background(Color.black.ignoresSafeArea())
            .navigationTitle("\(min(index, images.count - 1) + 1) / \(images.count)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
        }
        .preferredColorScheme(.dark)
    }
}

private struct ZoomableImage: View {
    let data: Data

    /// 解码一次就存住：`UIImage(data:)` 拿到的是懒解码，
    /// 每次 body 重算都重新解析一张 2400pt 的图，滑动和缩放会一卡一卡。
    @State private var image: UIImage?
    @State private var scale: CGFloat = 1
    @State private var steadyScale: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var steadyOffset: CGSize = .zero

    private var isZoomed: Bool { scale > 1.01 }

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Color.clear

                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFit()
                        .frame(width: geo.size.width, height: geo.size.height)
                        .scaleEffect(scale)
                        .offset(offset)
                } else {
                    ProgressView().tint(.white)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .clipped()
            // 放大时允许拖动看局部；没放大时拖拽应该交给 TabView 翻页。
            .contentShape(Rectangle())
            .task {
                if image == nil { image = UIImage(data: data) }
            }
            .simultaneousGesture(magnification)
            // 这里的关键是 `including:` —— 没放大时用 `.none` 把手势整个关掉，
            // 否则挂在页面上的 DragGesture 会吃掉横向拖动，TabView 永远翻不了页
            //（之前的表现就是「多张图之间滑不动，只能关掉再点下一张缩略图」）。
            .gesture(pan(in: geo.size), including: isZoomed ? .all : .none)
            .onTapGesture(count: 2) { toggleZoom() }
        }
    }

    private var magnification: some Gesture {
        MagnificationGesture()
            .onChanged { value in
                scale = min(6, max(1, steadyScale * value))
            }
            .onEnded { _ in
                steadyScale = scale
                if scale <= 1.02 { reset() }
            }
    }

    private func pan(in size: CGSize) -> some Gesture {
        DragGesture()
            .onChanged { value in
                let proposed = CGSize(
                    width: steadyOffset.width + value.translation.width,
                    height: steadyOffset.height + value.translation.height
                )
                offset = clamped(proposed, in: size)
            }
            .onEnded { _ in steadyOffset = offset }
    }

    /// 放大后拖动不要把图拖出屏幕：按「放大后多出来的那部分 / 2」限位。
    private func clamped(_ proposed: CGSize, in size: CGSize) -> CGSize {
        let maxX = max(0, (size.width * scale - size.width) / 2)
        let maxY = max(0, (size.height * scale - size.height) / 2)
        return CGSize(
            width: min(max(proposed.width, -maxX), maxX),
            height: min(max(proposed.height, -maxY), maxY)
        )
    }

    private func toggleZoom() {
        withAnimation(.spring(response: 0.32, dampingFraction: 0.82)) {
            if isZoomed {
                scale = 1; steadyScale = 1
                offset = .zero; steadyOffset = .zero
            } else {
                scale = 2.4; steadyScale = 2.4
            }
        }
    }

    private func reset() {
        withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
            scale = 1; steadyScale = 1
            offset = .zero; steadyOffset = .zero
        }
    }
}
