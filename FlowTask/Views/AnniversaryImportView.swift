import SwiftUI
import SwiftData
import UniformTypeIdentifiers

// MARK: - 导入面板

/// 「把 Days Matter 的日子搬过来」。
///
/// 三步：选来源 → （选日历）→ 预览勾选 → 写入。
/// 预览这一步不能省：Days Matter 导出的条目里常混着别人分享的模板、已经过期的行程，
/// 一次性灌进来再删反而更累。
struct AnniversaryImportSheet: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Query(sort: \Anniversary.sortOrder) private var existing: [Anniversary]

    private enum Step {
        case choose
        case calendars
        case appFiles
        case preview
    }

    @State private var step: Step = .choose
    @State private var calendars: [AnniversaryImporter.CalendarCandidate] = []
    @State private var items: [AnniversaryImportItem] = []
    @State private var selected: Set<String> = []
    @State private var busy = false
    @State private var statusText = ""
    @State private var errorText: String?
    /// 同一个面板里只挂**一个**文件选择器：两个 `.fileImporter` 挂在同一个视图上会互相抢呈现。
    /// 选什么文件由进来的入口决定（备份 / .ics），不靠扩展名猜。
    private enum PickKind {
        case ics
        case backup
    }

    @State private var pickKind: PickKind = .ics
    @State private var showingPicker = false
    /// 「App 文件夹」里扫到的候选（用户自己拷进来的备份）。
    @State private var localFiles: [AnniversaryImporter.LocalBackupFile] = []

    // 加密备份：先把文件留在内存里，问用户要口令，输入后原地重试。
    @State private var pendingArchive: Data?
    @State private var showingPasscodePrompt = false
    @State private var enteredCode = ""
    @State private var passcodeError: String?

    var body: some View {
        NavigationStack {
            content
                .background { AppBackgroundFill() }
                .navigationTitle(titleText)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(step == .choose ? "取消" : "返回") {
                            if step == .choose {
                                dismiss()
                            } else {
                                items = []
                                selected = []
                                calendars = []
                                step = .choose
                            }
                        }
                        .disabled(busy)
                    }
                    if step == .preview {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("导入 \(selected.count) 项") { performImport() }
                                .fontWeight(.semibold)
                                .disabled(selected.isEmpty)
                        }
                    }
                }
        }
        // 选择器不再用 SwiftUI 的 `.fileImporter`：它对「包」（Days Matter 的 .dmbaks
        // 就是带目录和图标缩略图的包）是禁选的，点上去毫无反应。换成自己包的
        // UIDocumentPicker（导入语义 + 类型放开），见 DocumentFilePicker.swift。
        .sheet(isPresented: $showingPicker) {
            DocumentFilePicker(
                contentTypes: pickerTypes,
                onPick: { url in
                    showingPicker = false
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                        if pickKind == .backup { loadBackup(url) } else { loadICS(url) }
                    }
                },
                onCancel: { showingPicker = false }
            )
            .ignoresSafeArea()
        }
        .alert("没能读出来", isPresented: Binding(
            get: { errorText != nil },
            set: { if !$0 { errorText = nil } }
        )) {
            Button("好", role: .cancel) { errorText = nil }
        } message: {
            Text(errorText ?? "")
        }
        // 加密备份：有些版本把备份做成了加了口令的 ZIP，只能问用户要口令。
        .alert("这个备份是加密的", isPresented: $showingPasscodePrompt) {
            TextField("备份口令", text: $enteredCode)
            Button("取消", role: .cancel) {
                pendingArchive = nil
                passcodeError = nil
                enteredCode = ""
            }
            Button("打开") { retryEncryptedArchive() }
        } message: {
            Text(passcodeError ?? "这个备份外面套了一层加密 ZIP，需要口令才能读。如果 Days Matter 导出时没让你设过口令，关掉这个提示，把文件发给开发者。")
        }
    }

    // MARK: 内容

    @ViewBuilder
    private var content: some View {
        switch step {
        case .choose:
            chooseView
        case .calendars:
            calendarView
        case .appFiles:
            appFilesView
        case .preview:
            previewView
        }
    }

    private var titleText: String {
        switch step {
        case .choose: return "导入日子"
        case .calendars: return "选一本日历"
        case .appFiles: return "App 文件夹里的文件"
        case .preview: return "确认要导入的"
        }
    }

    /// 三条来源都摆出来，顺便把「能拿到什么、拿不到什么」讲清楚。
    /// 这类说明放在用户第一次看到的地方，比藏在设置里的帮助页有用。
    private var chooseView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("Days Matter 没有开放接口，能用的出口就这么几条，按「信息完整度」从高到低排。备份选不动时，往下走第二条。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 4)

                sourceCard(
                    icon: "archivebox",
                    tint: .blue,
                    title: "从备份文件导入（最准）",
                    detail: "Days Matter → 设置 → 数据导出 → 备份到本机，把生成的 .dmbak / .dmbaks 文件存到「文件」再选进来。农历、每年重复、分类、置顶都是原样的，不用猜。",
                    action: "选择备份文件"
                ) {
                    presentPicker(.backup)
                }

                sourceCard(
                    icon: "folder",
                    tint: .teal,
                    title: "从 App 文件夹导入（选不动时走这条）",
                    detail: "Days Matter 的备份其实是个「包」，系统文件选择器有时不让点。这时在「文件」里长按备份 → 拷贝，进「我的 iPhone → FlowTask」→ 粘贴，再点这里直接读，不经过系统选择器。",
                    action: "扫描 App 文件夹"
                ) {
                    scanLocalFiles()
                }

                sourceCard(
                    icon: "calendar",
                    tint: .orange,
                    title: "从系统日历导入",
                    detail: "在 Days Matter 里打开「日历同步」，然后在这里选那本日历。不用传文件，但只读全天事件，也拿不到原始起始年。",
                    action: "选择日历"
                ) {
                    Task { @MainActor in
                        busy = true
                        statusText = "正在确认日历权限…"
                        let granted = await AnniversaryImporter.ensureEventAccess()
                        busy = false
                        guard granted else {
                            errorText = "没有日历读取权限。到「设置 → FlowTask → 日历」里改成「完全访问」后再试。"
                            return
                        }
                        calendars = AnniversaryImporter.eventCalendars()
                        step = .calendars
                    }
                }

                sourceCard(
                    icon: "doc.text",
                    tint: .pink,
                    title: "从 .ics 文件导入",
                    detail: "设置 → 数据导出 → 导出为 iCal，把发到邮箱里的 .ics 存到「文件」再选进来。老版本才有这个选项，新版本可能已经取消。",
                    action: "选择文件"
                ) {
                    presentPicker(.ics)
                }

                limitsCard

                if busy {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text(statusText)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.top, 8)
                }
            }
            .padding(16)
        }
    }

    /// 整张卡就是按钮。
    ///
    /// 之前只有末尾那颗小胶囊能点，点在标题或说明上一律没反应 —— 用户很容易
    /// 以为「选择文件这个入口点不动」。现在卡片任意位置都能点，胶囊只当视觉提示。
    private func sourceCard(
        icon: String,
        tint: Color,
        title: String,
        detail: String,
        action: String,
        tap: @escaping () -> Void
    ) -> some View {
        Button(action: tap) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: icon)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(tint)
                    Text(title)
                        .font(.subheadline.weight(.semibold))
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.tertiary)
                }
                Text(detail)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .multilineTextAlignment(.leading)
                Text(action)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(tint)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(tint.opacity(0.14), in: Capsule())
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(busy)
    }

    private var limitsCard: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text("导入时的处理")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            bullet("农历：备份文件里自带「农历」标记，直接按农历收；.ics 和系统日历没有这个标记，只能靠「每年落在不同公历天、农历月日一致」反推。")
            bullet("一次性又还在未来的日子（考试、上映）放进「倒计时日」，其余进「纪念日」。")
            bullet("颜色按 Days Matter 的分类上色（生日/节日/纪念日/工作/恋爱/其他）；封面传不过来，导入后可在编辑里改。")
            bullet("置顶只在备份文件里有，会一起带过来；.ics 和系统日历拿不到。")
            bullet("重复导入不会叠：同一个名字 + 同一天视为同一条，只更新日期和标题。先导过 .ics 再导备份，也不会变成两套。")
            bullet("起始年份：备份文件就是原来那条；.ics 按导出里最早的那条；系统日历只能按窗口内最早那次。")
            bullet("备份可能是个「包」（带扩展名、看起来像文件，其实是目录）。这种情况会自己进去找真正的数据文件，跳过说明和封面图。")
            bullet("导入不打开任何提醒，避免一次进来几十条通知。")
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func bullet(_ text: String) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Text("·")
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(text)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: 选日历

    private var calendarView: some View {
        Group {
            if calendars.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "calendar.badge.exclamationmark")
                        .font(.system(size: 26))
                        .foregroundStyle(.secondary)
                    Text("没有可读的日历")
                        .font(.subheadline)
                    Text("确认系统日历里至少有一本日历，并给了 FlowTask 完全访问权限。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 30)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(calendars) { candidate in
                    Button {
                        loadCalendar(candidate)
                    } label: {
                        HStack(spacing: 10) {
                            Circle()
                                .fill(Color(hex: candidate.colorHex))
                                .frame(width: 9, height: 9)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(candidate.title)
                                    .font(.subheadline)
                                    .foregroundStyle(.primary)
                                if !candidate.account.isEmpty {
                                    Text(candidate.account)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            Spacer(minLength: 0)
                            if candidate.isReadOnly {
                                Image(systemName: "lock")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(busy)
                }
                .scrollContentBackground(.hidden)
                .listStyle(.plain)
            }
        }
        .overlay {
            if busy {
                VStack(spacing: 10) {
                    ProgressView()
                    Text(statusText)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .padding(20)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
        }
    }

    // MARK: App 文件夹

    /// 用户自己拷进「我的 iPhone → FlowTask」的备份。
    ///
    /// 这条路的用处：系统文件选择器对「包」是禁选的，而这条完全不经过选择器 ——
    /// 沙盒里的文件由 App 自己遍历，读多少、读哪个都由自己决定。
    private var appFilesView: some View {
        List {
            Section {
                ForEach(localFiles) { file in
                    Button {
                        loadBackup(file.url)
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: file.isDirectory ? "shippingbox" : "doc")
                                .font(.system(size: 15))
                                .foregroundStyle(.teal)
                                .frame(width: 22)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(file.name)
                                    .font(.subheadline)
                                    .foregroundStyle(.primary)
                                    .lineLimit(2)
                                    .multilineTextAlignment(.leading)
                                Text(file.detailText)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 0)
                            Image(systemName: "chevron.right")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(.tertiary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(busy)
                }
            } header: {
                Text("点一项开始读")
            } footer: {
                Text("读不到就回到「文件」确认拷进来的是 Days Matter 导出的备份，而不是快捷指令或截图。")
                    .font(.caption2)
            }
        }
        .scrollContentBackground(.hidden)
        .listStyle(.plain)
        .overlay {
            if busy {
                VStack(spacing: 10) {
                    ProgressView()
                    Text(statusText)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .padding(20)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
        }
    }

    // MARK: 预览

    private var previewView: some View {
        List {
            Section {
                HStack(spacing: 8) {
                    Text("共 \(items.count) 条，已选 \(selected.count) 条")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    Button(selected.isEmpty ? "全选" : "全不选") {
                        selected = selected.isEmpty
                            ? Set(items.map(\.sourceKey))
                            : []
                    }
                    .font(.caption.weight(.semibold))
                }
            }

            Section {
                ForEach(items) { item in
                    row(item)
                }
            } footer: {
                Text("标「已存在」的是库里已经有同一条，勾上会按新数据更新它，不会变成两条。")
                    .font(.caption2)
            }
        }
        .scrollContentBackground(.hidden)
        .listStyle(.plain)
    }

    private func row(_ item: AnniversaryImportItem) -> some View {
        Toggle(isOn: Binding(
            get: { selected.contains(item.sourceKey) },
            set: { isOn in
                if isOn { selected.insert(item.sourceKey) } else { selected.remove(item.sourceKey) }
            }
        )) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(item.title)
                        .font(.subheadline)
                        .lineLimit(2)
                    if item.isLunar {
                        chip("农历", color: .pink)
                    }
                    if item.isExisting {
                        chip("已存在", color: .orange)
                    }
                }
                HStack(spacing: 8) {
                    Text(item.date.chineseFullDate)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if item.repeatsYearly {
                        Text("每年")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    if item.mergedCount > 1 {
                        Text("合并 \(item.mergedCount) 条")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    if item.yearMayBeClipped {
                        Text("起始年可能更早")
                            .font(.caption2)
                            .foregroundStyle(.orange)
                    }
                }
            }
        }
        .tint(Color(hex: item.colorHex))
    }

    private func chip(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.system(size: 9, weight: .semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 5)
            .padding(.vertical, 1.5)
            .background(color.opacity(0.14), in: Capsule())
    }

    // MARK: 呈现选择器

    /// 起一次文件选择器。
    ///
    /// 取消之后 `isPresented` 偶尔会停在 true（系统没来得及落回去），
    /// 这时再设 true 是空操作 —— 表现就是「第二次点选择文件没反应」。
    /// 所以先落下去、隔一帧再起，并且把这一趟要选什么一起带进去。
    private func presentPicker(_ kind: PickKind) {
        guard !busy else { return }
        if showingPicker {
            showingPicker = false
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                pickKind = kind
                showingPicker = true
            }
        } else {
            pickKind = kind
            showingPicker = true
        }
    }

    // MARK: 扫描 App 文件夹

    /// 扫一遍本 App 的 Documents（就是「文件」App 里的「我的 iPhone → FlowTask」），
    /// 顺便看 Inbox。拷进来的备份不用经过系统选择器，也就绕开了「包不能选」这个问题。
    private func scanLocalFiles() {
        guard !busy else { return }
        let found = AnniversaryImporter.localBackupFiles()
        localFiles = found
        errorText = nil
        if found.isEmpty {
            errorText = """
            App 文件夹里还没有备份。在「文件」App 里：
            ① 找到 DaysMatter 的备份文件，长按 → 拷贝
            ② 进「我的 iPhone → FlowTask」→ 粘贴
            ③ 回到这里再点一次「扫描 App 文件夹」
            """
            return
        }
        step = .appFiles
    }

    // MARK: 读取

    private var icsTypes: [UTType] {
        var types: [UTType] = []
        if let type = UTType(filenameExtension: "ics") { types.append(type) }
        if let type = UTType("com.apple.ical.ics") { types.append(type) }
        // 有的导出把 .ics 存成了 .txt，或者被别的客户端改成纯文本类型。
        types.append(.text)
        types.append(.data)
        return types
    }

    /// 这一趟要放开的类型。
    ///
    /// 备份一律放开到「任何文件 + 任何目录 + 任何包」：
    /// - `.item` 覆盖普通文件，包括扩展名没被系统声明过的「动态类型」；
    /// - `.folder`（`public.folder`）覆盖普通目录 —— Days Matter 的备份在有些版本里
    ///   就是个带扩展名的目录，只给 `.item` 时系统既不让选中、也不让点进去；
    /// - `com.apple.package` 覆盖「包」 —— 它和 `public.folder` 是兄弟关系，都挂在
    ///   `public.directory` 下面，只给 `.folder` 是盖不住包的。这一条正是
    ///   `.dmbaks` 那种「带图标缩略图、点上去纹丝不动」的东西。
    ///
    /// `.ics` 那条只放开到 `.item`：那是普通文件，不该引导用户去选目录或包。
    private var pickerTypes: [UTType] {
        switch pickKind {
        case .backup:
            var types: [UTType] = [.item, .folder]
            if let package = UTType("com.apple.package") { types.append(package) }
            return types
        case .ics:
            return [.item]
        }
    }

    /// 备份的扩展名一家一个样（.dmbak / .dmbaks / .idmbak / .idmbaks / .dmabak…），
    /// 而且有的版本备份出来是个「包」。所以不靠扩展名分批，类型只在 `pickerTypes` 里定。
    private func loadBackup(_ url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }

        let manager = FileManager.default
        var isDirectory: ObjCBool = false
        guard manager.fileExists(atPath: url.path, isDirectory: &isDirectory) else {
            errorText = "这个位置读不到文件。把它先存到「我的 iPhone → 文件」里，再从这里选一次。"
            return
        }

        // 备份是个包时，真正的数据藏在里面：把候选文件按「像不像备份」排一下，逐个试。
        let candidates = isDirectory.boolValue
            ? AnniversaryImporter.backupCandidates(in: url)
            : [url]

        guard !candidates.isEmpty else {
            errorText = "这个包里没有可读的文件。"
            return
        }

        var firstFailure: Error?
        for candidate in candidates.prefix(12) {
            let inner = candidate.startAccessingSecurityScopedResource()
            defer { if inner { candidate.stopAccessingSecurityScopedResource() } }
            do {
                let data = try Data(contentsOf: candidate)
                let parsed = try AnniversaryImporter.items(fromBackup: data)
                stage(parsed)
                return
            } catch AnniversaryImporter.BackupError.passwordRequired {
                // 加密备份：先把文件留在内存里，问用户要口令，输入后原地重试。
                if let data = try? Data(contentsOf: candidate) {
                    pendingArchive = data
                    enteredCode = ""
                    passcodeError = nil
                    showingPasscodePrompt = true
                    return
                }
                if firstFailure == nil { firstFailure = AnniversaryImporter.BackupError.passwordRequired }
            } catch {
                if firstFailure == nil { firstFailure = error }
            }
        }
        errorText = firstFailure?.localizedDescription
            ?? "包里这些文件都不是日子数据。确认导出的是「备份 / 数据导出」，不是截图或日志。"
    }

    /// 用户填了口令之后再来一次。不对就保留弹窗，并提示口令不对。
    private func retryEncryptedArchive() {
        guard let data = pendingArchive else { return }
        do {
            let parsed = try AnniversaryImporter.items(fromBackup: data, password: enteredCode)
            pendingArchive = nil
            showingPasscodePrompt = false
            stage(parsed)
        } catch {
            passcodeError = "这个口令打不开。Days Matter 导出时如果没让你设过口令，那说明它用的是内置的，把这个文件发给开发者更靠谱。"
        }
    }

    private func loadICS(_ url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }

        do {
            let data = try Data(contentsOf: url)
            // 导出文件可能是 UTF-8，也可能被别的客户端写成 UTF-16 / Latin-1。
            let text = String(data: data, encoding: .utf8)
                ?? String(data: data, encoding: .utf16)
                ?? String(data: data, encoding: .isoLatin1)
            guard let text else {
                errorText = "这个文件读不出文字，可能不是 .ics。"
                return
            }
            let parsed = AnniversaryImporter.items(fromICS: text)
            guard !parsed.isEmpty else {
                errorText = "文件里没有找到日程（0 条 VEVENT）。确认导出时选的是「iCal(.ics)格式」。"
                return
            }
            stage(parsed)
        } catch {
            errorText = error.localizedDescription
        }
    }

    private func loadCalendar(_ candidate: AnniversaryImporter.CalendarCandidate) {
        Task { @MainActor in
            busy = true
            statusText = "正在读「\(candidate.title)」…"
            let parsed = await AnniversaryImporter.items(fromCalendar: candidate.id)
            busy = false
            guard !parsed.isEmpty else {
                errorText = "这本日历里没找到全天事件。Days Matter 同步过来的日子都是全天事件；如果你的日历里都是带时间的会议，就改用备份文件那条。"
                return
            }
            stage(parsed)
        }
    }

    /// 算出哪些「库里已经有了」，默认只勾新的。
    private func stage(_ parsed: [AnniversaryImportItem]) {
        var byKey: [String: UUID] = [:]
        for item in existing where !item.sourceKey.isEmpty {
            byKey[item.sourceKey] = item.uuid
        }
        items = parsed.map { item in
            var copy = item
            copy.existingUUID = byKey[item.sourceKey]
            return copy
        }
        selected = Set(items.filter { !$0.isExisting }.map(\.sourceKey))
        step = .preview
    }

    // MARK: 写入

    private func performImport() {
        let chosen = items.filter { selected.contains($0.sourceKey) }
        guard !chosen.isEmpty else { return }

        var order = existing.map(\.sortOrder).max() ?? 0
        var byKey: [String: Anniversary] = [:]
        for item in existing where !item.sourceKey.isEmpty {
            byKey[item.sourceKey] = item
        }

        for item in chosen {
            let isNew = byKey[item.sourceKey] == nil
            let target: Anniversary
            if let found = byKey[item.sourceKey] {
                target = found
            } else {
                target = Anniversary()
                context.insert(target)
                order += 1
                target.sortOrder = order
                byKey[item.sourceKey] = target
            }

            target.title = item.title
            target.date = item.date
            target.repeatsYearly = item.repeatsYearly
            target.isLunar = item.isLunar
            target.isCountdown = item.isCountdown
            target.sourceKey = item.sourceKey
            if isNew { target.colorHex = item.colorHex }
            if target.note.isEmpty, !item.note.isEmpty { target.note = item.note }
            // 备份文件里标了置顶的日子，搬过来还是置顶。
            if item.isPinned, target.pinnedAt == nil { target.pinnedAt = Date() }
        }

        try? context.save()
        SoundLibrary.impact(.light)
        dismiss()
    }
}
