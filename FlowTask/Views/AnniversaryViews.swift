import SwiftUI
import SwiftData
import PhotosUI

// MARK: - 纪念日首页

/// 纪念日主页面：把重要的日子摆在最前面。
///
/// 第一张是「置顶」的大卡片 —— 大数字直接写「已经 / 还有 N 天」；
/// 下面一条条白卡：日期、农历、类型标签，右侧同样是「还有 / 已经 N 天」。
struct AnniversaryHomeView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.colorScheme) private var colorScheme
    @Query(sort: \Anniversary.sortOrder) private var items: [Anniversary]
    @AppStorage(AppBackground.storageKey) private var backgroundRaw = ""

    @State private var editing: Anniversary?
    @State private var showingEditor = false
    /// 详情页改成整页盖满屏幕（照片当背景），不再从导航栏 push。
    @State private var detail: Anniversary?
    /// 「从 Days Matter 导入」面板。
    @State private var showingImport = false
    /// 板块设置（顺序）：从右上角齿轮或长按板块标题进入。
    @State private var showingSettings = false

    private var background: AppBackground { AppBackground.resolved(raw: backgroundRaw, scheme: colorScheme) }
    private var cardColor: Color {
        colorScheme == .dark ? background.elevated : Color(uiColor: .secondarySystemGroupedBackground)
    }

    /// 置顶的日子：最近置顶的排最上面。
    private var pinnedItems: [Anniversary] {
        items
            .filter { $0.isPinned }
            .sorted { ($0.pinnedAt ?? .distantPast) > ($1.pinnedAt ?? .distantPast) }
    }

    /// 三个板块：生日 / 纪念日（在一起这类「纪念」）/ 倒计时日（上映、考试这类「倒数」）。
    ///
    /// 板块顺序由 `AnniversaryKind.orderKey` 决定，可以在右上角设置里调，也能长按标题挪。
    @AppStorage(AnniversaryKind.orderKey) private var sectionOrderRaw = AnniversaryKind.defaultOrder

    private var sectionOrder: [AnniversaryKind] {
        AnniversaryKind.order(from: sectionOrderRaw)
    }

    private func items(of kind: AnniversaryKind) -> [Anniversary] {
        // 先把「下次发生」算一遍再排序。
        // 以前比较器里直接写 `$0.nextOccurrence < $1.nextOccurrence`：一次排序有 n·log n 次
        // 比较，每次比较都要重新算一次发生日（农历的还得换算），条数一多，进这一页就发涩。
        // 每个条目只算一次的代价是 O(n)，排序阶段全是纯时间戳比较。
        items
            .filter { $0.kind == kind }
            .map { (item: $0, next: $0.nextOccurrence) }
            .sorted { $0.next < $1.next }
            .map(\.item)
    }

    private func moveSection(_ kind: AnniversaryKind, by offset: Int) {
        var list = sectionOrder
        guard let index = list.firstIndex(of: kind) else { return }
        let target = index + offset
        guard list.indices.contains(target) else { return }
        withAnimation(.easeInOut(duration: 0.22)) {
            list.swapAt(index, target)
            sectionOrderRaw = AnniversaryKind.raw(from: list)
        }
    }

    /// 板块内排序：置顶的排最前面（最近置顶的更靠前），其余按离今天远近。
    private func ordered(_ list: [Anniversary]) -> [Anniversary] {
        let pinned = list
            .filter { $0.isPinned }
            .sorted { ($0.pinnedAt ?? .distantPast) > ($1.pinnedAt ?? .distantPast) }
        let pinnedIDs = Set(pinned.map(\.uuid))
        return pinned + list.filter { !pinnedIDs.contains($0.uuid) }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if items.isEmpty {
                        emptyCard
                    } else {
                        ForEach(sectionOrder) { kind in
                            board(kind: kind, list: ordered(items(of: kind)))
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 6)
                .padding(.bottom, 30)
            }
            .background { AppBackgroundFill() }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                // 「我的日子」放进导航栏，和右上角「+」同一高度。
                // 原来它在正文里占 32pt 大字 + 一行副标题（约 60pt），
                // 顶端一整块空白，真正的内容要往下滚才看得到。
                ToolbarItem(placement: .principal) {
                    HStack(spacing: 6) {
                        Text("我的日子")
                            .font(.system(size: 17, weight: .semibold, design: .rounded))
                            .foregroundStyle(.primary)
                        if !pinnedItems.isEmpty {
                            Text("置顶 \(pinnedItems.count)")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.primary.opacity(0.08), in: Capsule())
                        }
                    }
                }
                // 左侧：从 Days Matter 导入（右上角那个「+」留给新建，不合并成菜单，
                // 免得每次新建都多一次点击）。
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        showingImport = true
                    } label: {
                        // 图标自己给一个正方形框：不给的话，系统按符号的固有宽高画那个圆形玻璃底，
                        // 而符号本身上下留白不对称，结果图标看起来偏在圆心的下方。
                        Image(systemName: "square.and.arrow.down")
                            .font(.system(size: 17, weight: .semibold))
                            .frame(width: 30, height: 30)
                            .contentShape(Circle())
                    }
                    .accessibilityLabel("从 Days Matter 导入")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showingSettings = true
                    } label: {
                        Image(systemName: "slider.horizontal.3")
                            .font(.system(size: 17, weight: .semibold))
                            .frame(width: 30, height: 30)
                            .contentShape(Circle())
                    }
                    .accessibilityLabel("板块设置")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        editing = nil
                        showingEditor = true
                    } label: {
                        Image(systemName: "plus")
                            .font(.system(size: 17, weight: .semibold))
                            .frame(width: 30, height: 30)
                            .contentShape(Circle())
                    }
                }
            }
            .sheet(isPresented: $showingEditor) {
                AnniversaryEditorView(item: nil)
            }
            .sheet(isPresented: $showingSettings) {
                AnniversaryBoardSettingsView()
            }
            .sheet(item: $editing) { item in
                AnniversaryEditorView(item: item)
            }
            .sheet(isPresented: $showingImport) {
                AnniversaryImportSheet()
            }
            .fullScreenCover(item: $detail) { item in
                AnniversaryDetailView(item: item)
            }
        }
    }

    // MARK: 顶部

    /// 一个板块：小标题 + 置顶的大卡片 + 其余的行。
    ///
    /// 置顶不是「再开一个分区」——那会让同一天在页面上出现两次。这里把置顶留在自己的板块里，
    /// 只是提到最前面、并换成大卡片，板块结构一眼就看得懂。
    @ViewBuilder
    private func board(kind: AnniversaryKind, list: [Anniversary]) -> some View {
        if !list.isEmpty {
            HStack(spacing: 7) {
                Image(systemName: kind.icon)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(tintColor(for: kind))
                Text(kind.title)
                    .font(.subheadline.weight(.semibold))
                Text("\(list.count)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
            }
            .padding(.top, 12)
            .padding(.leading, 2)
            .contentShape(Rectangle())
            // 长按标题就能挪这一块的位置：不用为了换个顺序专门跑一趟设置。
            .contextMenu {
                Button {
                    moveSection(kind, by: -1)
                } label: {
                    Label("上移一块", systemImage: "chevron.up")
                }
                Button {
                    moveSection(kind, by: 1)
                } label: {
                    Label("下移一块", systemImage: "chevron.down")
                }
                Button {
                    showingSettings = true
                } label: {
                    Label("板块设置…", systemImage: "slider.horizontal.3")
                }
            }

            ForEach(list) { item in
                if item.isPinned {
                    linked(item) { bigCard(item, showsPin: true) }
                } else {
                    rowWithPin(item)
                }
            }
        }
    }

    private func tintColor(for kind: AnniversaryKind) -> Color {
        switch kind {
        case .birthday: return .mint
        case .anniversary: return .pink
        case .countdown: return .orange
        }
    }

    /// 普通行 + 右下角一个「置顶」按钮。
    ///
    /// 按钮必须是 NavigationLink 的兄弟节点：套在 label 里点不到（点按会被行吞掉）。
    /// 位置选在右下角，是因为那里本来空着（天数在右上、标签在左下）。
    private func rowWithPin(_ item: Anniversary) -> some View {
        ZStack(alignment: .bottomTrailing) {
            linked(item) { rowCard(item) }

            Button {
                togglePin(item)
            } label: {
                Image(systemName: item.isPinned ? "pin.fill" : "pin")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(item.isPinned ? item.accentColor : Color.secondary)
                    .frame(width: 28, height: 28)
                    .background(cardColor, in: Circle())
                    .overlay {
                        Circle()
                            .strokeBorder(Color.secondary.opacity(0.14), lineWidth: 0.8)
                    }
            }
            .buttonStyle(.plain)
            .padding(.trailing, 12)
            .padding(.bottom, 12)
            .accessibilityLabel(item.isPinned ? "取消置顶" : "置顶")
        }
    }

    private var emptyCard: some View {
        VStack(spacing: 12) {
            RWMarkIcon(size: 40)
            Text("还没有纪念日")
                .font(.headline)
            Text("生日、在一起、考试倒计时……把重要的日子放进来，首页和周视图都会提醒你。")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button("添加纪念日") { showingEditor = true }
                .buttonStyle(.borderedProminent)
            Button("从 Days Matter 导入") { showingImport = true }
                .buttonStyle(.bordered)
                .font(.footnote)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 28)
        .padding(.horizontal, 16)
        .background(cardColor, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    /// 一行卡片 + 跳转 + 长按菜单。首页里每张卡都要套一遍，抽出来少写三份。
    ///
    /// 跳转用整页盖满屏幕（见下面的 `fullScreenCover`）：照片要铺到状态栏下面才有感觉，
    /// 导航栏里那种 push 会先削掉一截、再压一条标题栏，照片永远只能当「小缩略图」。
    private func linked<Content: View>(
        _ item: Anniversary,
        @ViewBuilder content: () -> Content
    ) -> some View {
        Button {
            detail = item
        } label: {
            content()
        }
        .buttonStyle(.plain)
        .contextMenu { menu(for: item) }
    }

    // MARK: 大卡片（置顶 / 最近）

    private func bigCard(_ item: Anniversary, showsPin: Bool) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: item.kind.icon)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(item.accentColor)
                Text(item.title)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                    .foregroundStyle(item.cardTextColor)
                Spacer(minLength: 0)
                Text(item.typeLabel)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(item.accentColor)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(item.accentColor.opacity(0.16), in: Capsule())
                if showsPin {
                    Image(systemName: "pin.fill")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(item.accentColor.opacity(0.85))
                }
            }

            Text(item.date.chineseFullDate)
                .font(.caption)
                .foregroundStyle(item.cardSubTextColor)

            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(item.displayPrefix)
                    .font(.system(size: 13))
                    .foregroundStyle(item.cardSubTextColor)
                Text("\(item.displayDays)")
                    .font(.system(size: 46, weight: .bold, design: .rounded))
                    .foregroundStyle(item.cardTextColor)
                    .contentTransition(.numericText())
                Text("天")
                    .font(.system(size: 13))
                    .foregroundStyle(item.cardSubTextColor)
                Spacer(minLength: 0)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            AnniversaryCardSurface(item: item)
        }
        .shadow(color: .black.opacity(item.hasCover ? 0.14 : 0.05), radius: 10, x: 0, y: 5)
    }

    // MARK: 列表卡片

    private func rowCard(_ item: Anniversary) -> some View {
        HStack(alignment: .top, spacing: 12) {
            AnniversaryThumbnail(item: item, size: 38)

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 5) {
                    Text(item.title)
                        .font(.body.weight(.medium))
                        .lineLimit(1)
                    if item.isPinned {
                        Image(systemName: "pin.fill")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(item.accentColor)
                    }
                }
                Text(item.date.chineseFullDate)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                HStack(spacing: 6) {
                    tag(item.typeLabel, color: item.accentColor)
                    if item.repeatsYearly {
                        tag("每年", color: .secondary)
                    } else if item.isElapsedCounting {
                        tag("正计时", color: .secondary)
                    }
                }
            }

            Spacer(minLength: 6)

            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(item.displayPrefix)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                Text("\(item.displayDays)")
                    .font(.system(size: 22, weight: .bold, design: .rounded))
                    .foregroundStyle(item.accentColor)
                    .contentTransition(.numericText())
                Text("天")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            }
            .padding(.top, 2)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(cardColor, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private func tag(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.system(size: 9, weight: .semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(color.opacity(0.13), in: Capsule())
    }


    // MARK: 长按菜单

    @ViewBuilder
    private func menu(for item: Anniversary) -> some View {
        Button {
            togglePin(item)
        } label: {
            Label(item.isPinned ? "取消置顶" : "置顶", systemImage: item.isPinned ? "pin.slash" : "pin")
        }
        Button {
            editing = item
        } label: {
            Label("编辑背景 / 提醒", systemImage: "pencil")
        }
        Button(role: .destructive) {
            AnniversaryReminderService.cancel(for: item)
            context.delete(item)
            try? context.save()
        } label: {
            Label("删除", systemImage: "trash")
        }
    }

    private func togglePin(_ item: Anniversary) {
        item.pinnedAt = item.isPinned ? nil : Date()
        try? context.save()
        SoundLibrary.impact(.light)
    }
}

// MARK: - 纪念日详情

/// 单个纪念日的整页详情。
///
/// 版式参考常见的「日子」类 App：**一张大圆角封面卡打头**（照片或主题渐变都铺在卡里），
/// 往下是朴素的「起始日期 / 农历 / 重复」行，再往下列里程碑和提醒。点封面卡可以全屏看图。
///
/// 为什么不再把照片铺满整屏 —— 1.55 的写法里照片是整页背景，下面每一行字都得压在图上，
/// 只能靠磨砂卡片兜底。磨砂卡片一旦压在照片上，宽度、层级、滚动重绘全都变得不可控：
/// 加完照片之后信息行只显示标题，值被挤出屏幕，卡片右边缘也一起跑出屏幕（真机截图复现）。
/// 现在照片被钉在一个固定尺寸的盒子里（`frame(width:height:)` + `clipped()`），
/// 文字区域永远落在干净的底色上，两边互不干扰；照片的氛围感用一层模糊暗底补回来。
struct AnniversaryDetailView: View {
    let item: Anniversary

    @Environment(\.modelContext) private var context
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dismiss) private var dismiss
    @AppStorage(AppBackground.storageKey) private var backgroundRaw = ""

    @State private var editing = false
    /// 背景图直接在这一页选，不用绕进「编辑」表单里找。
    @State private var pickedPhoto: PhotosPickerItem?
    /// 点封面卡 → 全屏看图。
    @State private var showingPhoto = false
    /// 正在为哪一个里程碑挑提醒方式（非空 = 弹菜单）。
    @State private var milestonePrompt: AnniversaryMilestone?

    private var background: AppBackground { AppBackground.resolved(raw: backgroundRaw, scheme: colorScheme) }
    private var cardColor: Color {
        colorScheme == .dark ? background.elevated : Color(uiColor: .secondarySystemGroupedBackground)
    }
    private var accent: Color { item.accentColor }
    private var tintColor: Color { Color(hex: item.colorHex) }
    private var milestones: [AnniversaryMilestone] { AnniversaryMilestone.build(for: item) }

    /// 封面卡上的主文字色：压照片一律白字；浅色主题底用暖墨；其余（深色底 + 用户色）也白字。
    private var heroInk: Color {
        if item.hasCover { return .white }
        return item.theme == nil ? .white : AnniversaryInk.primary
    }

    private var heroSubInk: Color {
        if item.hasCover { return Color.white.opacity(0.86) }
        return item.theme == nil ? Color.white.opacity(0.86) : AnniversaryInk.secondary
    }

    /// 照片、以及「只有用户色」的深底，都需要一层上亮下暗的罩子把字托出来；
    /// 浅色主题本身就是浅底，再压黑罩会脏。
    private var needsScrim: Bool { item.hasCover || item.theme == nil }

    var body: some View {
        GeometryReader { proxy in
            // 宽度**钉死**：以前这一列宽度是「被内容撑出来的」，一张照片就能把整列推宽，
            // 卡片右边缘和信息行的值一起跑到屏幕外。现在先算好值，谁也别想撑宽。
            let contentWidth = max(proxy.size.width - 32, 260)
            let heroHeight = min(max(proxy.size.height * 0.40, 288), 372)

            ZStack(alignment: .top) {
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 16) {
                        coverCard(width: contentWidth, height: heroHeight)
                        coverActions
                        infoSection
                        if !milestones.isEmpty { milestoneSection }
                        reminderSection
                    }
                    .frame(width: contentWidth, alignment: .leading)
                    .padding(.top, 54)
                    .padding(.bottom, 48)
                }
                .frame(maxWidth: .infinity)

                topBar
            }
            // 整个容器也钉死：页面上任何一个字、任何一张照片都别想把这一页撑宽。
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
        // 背景必须是 `.background`，不能当 ZStack 的兄弟。
        //
        // 当兄弟时它是一个 `ignoresSafeArea()` 的整屏图层：照片一进来，这一层就把容器往
        // 安全区外面撑，ZStack 于是整体被上移（顶部三个按钮压到状态栏「20:04」上、点不动）。
        // 没有照片时这一层不存在，所以只有「加照片之后」才坏。放进 background 之后，
        // 它只负责画，不参与任何布局。
        .background { pageBackground.ignoresSafeArea().allowsHitTesting(false) }
        .onChange(of: pickedPhoto) { newItem in
            guard let newItem else { return }
            Task {
                if let data = try? await newItem.loadTransferable(type: Data.self) {
                    item.coverImageData = ImageCompressor.compress(data)
                    try? context.save()
                    SoundLibrary.impact(.light)
                }
                pickedPhoto = nil
            }
        }
        .sheet(isPresented: $editing) {
            AnniversaryEditorView(item: item)
        }
        .fullScreenCover(isPresented: $showingPhoto) {
            AnniversaryPhotoViewer(item: item)
        }
        // 里程碑提醒：点一行（或那一行的铃铛）就弹这个菜单，选「当天 / 提前 N 天」。
        //
        // 以前只有一个 12pt 的小铃铛，点一下是直接开关、没有任何菜单：
        // 用户既不知道能点，也不知道提前量是多少（录屏里点半天什么都没出来）。
        .confirmationDialog(
            Text(milestonePrompt.map { "\($0.title) · \($0.date.chineseFullDate)" } ?? "里程碑提醒"),
            isPresented: Binding(
                get: { milestonePrompt != nil },
                set: { if !$0 { milestonePrompt = nil } }
            ),
            titleVisibility: .visible,
            presenting: milestonePrompt
        ) { milestone in
            ForEach(Self.milestoneLeadChoices, id: \.self) { lead in
                let isCurrent = item.milestoneReminderSteps.contains(milestone.id)
                    && item.milestoneLead(for: milestone.id) == lead
                Button(isCurrent ? "\(Self.milestoneLeadLabel(lead))（当前）" : Self.milestoneLeadLabel(lead)) {
                    setMilestoneReminder(milestone, lead: lead)
                }
            }
            if item.milestoneReminderSteps.contains(milestone.id) {
                Button("关闭这条提醒", role: .destructive) {
                    clearMilestoneReminder(milestone)
                }
            }
            Button("取消", role: .cancel) {}
        } message: { _ in
            Text("提醒时刻 \(Self.clockText(hour: item.reminderHour, minute: item.reminderMinute))，可在「编辑」里改。")
        }
    }

    // MARK: 页面底

    /// 页面底色：主题背景 + 一层模糊的照片氛围。
    ///
    /// 每一层都用 `Color.clear` 撑满给它的空间，照片只画在里面、`clipped()` 裁掉多余部分 ——
    /// 这样「照片多大」永远不会变成「页面多大」。它只出现在 `.background` 里，不参与布局。
    @ViewBuilder
    private var pageBackground: some View {
        ZStack {
            AppBackgroundFill()

            if let cover = item.coverImage {
                Color.clear
                    .overlay {
                        Image(uiImage: cover)
                            .resizable()
                            .scaledToFill()
                    }
                    .clipped()
                    .blur(radius: 34)
                    .opacity(0.26)
                    .overlay {
                        LinearGradient(
                            colors: [Color.black.opacity(0.05), Color.black.opacity(0.35)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    }
            }
        }
    }

    // MARK: 顶部按钮

    private var topBar: some View {
        HStack(spacing: 10) {
            circleButton("xmark") { dismiss() }
                .accessibilityLabel("关闭")
            Spacer(minLength: 0)
            circleButton(item.isPinned ? "pin.fill" : "pin") { togglePin() }
                .accessibilityLabel(item.isPinned ? "取消置顶" : "置顶")
            circleButton("square.and.pencil") { editing = true }
                .accessibilityLabel("编辑")
        }
        .padding(.horizontal, 16)
        .padding(.top, 6)
    }

    private func circleButton(_ name: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: name)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Color.primary)
                .frame(width: 38, height: 38)
                // 底色：磨砂 + 一层薄黑罩。只靠磨砂的话，压在亮天空 / 白墙的照片上
                // 白色图标会糊成一片，看不清也点不准。
                .background {
                    Circle().fill(.ultraThinMaterial)
                    Circle().fill(Color.black.opacity(0.20))
                }
                .overlay {
                    Circle().strokeBorder(Color.white.opacity(0.14), lineWidth: 0.8)
                }
                .contentShape(Circle())
                // 视觉 38pt，热区按 HIG 补到 44pt。
                .frame(width: 44, height: 44)
        }
        .buttonStyle(.plain)
    }

    // MARK: 封面卡

    private func coverCard(width: CGFloat, height: CGFloat) -> some View {
        ZStack(alignment: .bottomLeading) {
            coverFill(width: width, height: height)

            if needsScrim {
                LinearGradient(
                    stops: [
                        .init(color: .black.opacity(0.06), location: 0.00),
                        .init(color: .black.opacity(0.20), location: 0.44),
                        .init(color: .black.opacity(0.62), location: 1.00)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            }

            VStack(alignment: .leading, spacing: 0) {
                typeChip

                Text(item.title)
                    .font(.system(size: 27, weight: .bold, design: .rounded))
                    .foregroundStyle(heroInk)
                    .lineLimit(2)
                    .minimumScaleFactor(0.7)
                    .padding(.top, 10)

                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(item.displayPrefix)
                        .font(.system(size: 15))
                        .foregroundStyle(heroSubInk)
                    Text("\(item.displayDays)")
                        .font(.system(size: 76, weight: .bold, design: .rounded))
                        .foregroundStyle(heroInk)
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                        .contentTransition(.numericText())
                    Text("天")
                        .font(.system(size: 15))
                        .foregroundStyle(heroSubInk)
                    Spacer(minLength: 0)
                }
                .padding(.top, 2)

                HStack(spacing: 8) {
                    Text(item.date.chineseFullDate)
                    if !item.date.lunarText.isEmpty {
                        Text("农历 \(item.date.lunarText)")
                    }
                    Spacer(minLength: 0)
                }
                .font(.system(size: 12))
                .foregroundStyle(heroSubInk)
                .padding(.top, 6)
            }
            .padding(.horizontal, 18)
            .padding(.top, 16)
            .padding(.bottom, 18)
        }
        .frame(width: width, height: height, alignment: .bottomLeading)
        .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 26, style: .continuous)
                .strokeBorder(Color.white.opacity(item.hasCover ? 0.16 : 0.10), lineWidth: 0.8)
        }
        .shadow(color: .black.opacity(0.16), radius: 14, x: 0, y: 8)
        .contentShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
        .onTapGesture {
            guard item.hasCover else { return }
            showingPhoto = true
        }
    }

    /// 封面卡的底：照片 > 主题渐变 > 用户色渐变。
    ///
    /// 三条分支都把尺寸钉在 `width × height` 上，`scaledToFill` 撑出去的部分由 `clipped()` 裁掉 ——
    /// 这是这一页最关键的一处约束：照片再怎么长，也顶不动外面的列宽。
    @ViewBuilder
    private func coverFill(width: CGFloat, height: CGFloat) -> some View {
        if let cover = item.coverImage {
            Image(uiImage: cover)
                .resizable()
                .scaledToFill()
                .frame(width: width, height: height)
                .clipped()
        } else if let theme = item.theme {
            theme.gradient
        } else {
            LinearGradient(
                colors: [tintColor, tintColor.opacity(0.62)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        }
    }

    private var typeChip: some View {
        HStack(spacing: 8) {
            HStack(spacing: 5) {
                Image(systemName: item.kind.icon)
                    .font(.system(size: 11, weight: .semibold))
                Text(item.typeLabel)
                    .font(.system(size: 11, weight: .semibold))
            }
            .foregroundStyle(heroInk)
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(heroInk.opacity(0.16), in: Capsule())

            if item.isPinned {
                Image(systemName: "pin.fill")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(heroSubInk)
            }

            Spacer(minLength: 0)
        }
    }

    // MARK: 封面操作

    /// 封面入口：这一页最常做的事就是「给它配一张照片」，所以摆得离封面卡最近。
    private var coverActions: some View {
        HStack(spacing: 8) {
            PhotosPicker(selection: $pickedPhoto, matching: .images) {
                Label(item.hasCover ? "换一张封面" : "用照片做封面",
                      systemImage: item.hasCover ? "photo.stack" : "photo.badge.plus")
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(accent)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 6)
                    .background(accent.opacity(0.14), in: Capsule())
            }
            .buttonStyle(.plain)

            if item.hasCover {
                Button {
                    item.coverImageData = nil
                    try? context.save()
                    SoundLibrary.impact(.soft)
                } label: {
                    Text("移除封面")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 6)
                        .background(Color.primary.opacity(0.08), in: Capsule())
                }
                .buttonStyle(.plain)

                Button {
                    showingPhoto = true
                } label: {
                    Label("看大图", systemImage: "arrow.up.left.and.arrow.down.right")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }

            Spacer(minLength: 0)
        }
    }

    // MARK: 信息行

    /// 参考示例的做法：不用卡片，就是几行「标签 →」的形式，中间一根细线。
    private var infoSection: some View {
        VStack(spacing: 0) {
            infoRow("起始日期", item.date.chineseFullDate)
            rowDivider
            infoRow("农历", LunarCalendar.fullText(of: item.date))
            rowDivider
            infoRow("重复", item.repeatsYearly ? (item.isLunar ? "每年 · 按农历" : "每年") : "不重复")
            if item.repeatsYearly {
                rowDivider
                infoRow("下一次", item.nextOccurrence.chineseFullDate)
            }
            if item.reminderEnabled || !item.milestoneReminderSteps.isEmpty {
                rowDivider
                infoRow("提醒", reminderSummary)
            }
            if !item.note.isEmpty {
                rowDivider
                infoRow("备注", item.note)
            }
        }
    }

    /// 「当日提醒 · 里程碑 777 / 1077」这样的摘要。
    private var reminderSummary: String {
        var parts: [String] = []
        if item.reminderEnabled { parts.append("当日提醒") }
        if !item.milestoneReminderSteps.isEmpty {
            let leads = item.milestoneLeadDays
            let steps = item.milestoneReminderSteps.sorted().map { step -> String in
                let lead = leads[step] ?? 0
                return lead == 0 ? String(step) : "\(step)（提前 \(lead) 天）"
            }.joined(separator: " / ")
            parts.append("里程碑 \(steps)")
        }
        return parts.joined(separator: "、")
    }

    private var rowDivider: some View {
        Rectangle()
            .fill(Color.primary.opacity(colorScheme == .dark ? 0.09 : 0.10))
            .frame(height: 0.7)
    }

    private func infoRow(_ title: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 14) {
            Text(title)
                .font(.system(size: 14))
                .foregroundStyle(.secondary)
                .frame(width: 62, alignment: .leading)
            Text(value)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(.primary)
                .multilineTextAlignment(.trailing)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(.vertical, 11)
    }

    // MARK: 里程碑

    private var milestoneSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Text("里程碑")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
                Text("点一行加提醒")
                    .font(.caption2)
                    .foregroundStyle(.secondary.opacity(0.8))
            }
            .padding(.horizontal, 4)

            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(milestones.enumerated()), id: \.element.id) { index, milestone in
                    milestoneRow(milestone, isLast: index == milestones.count - 1)
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(cardColor, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        }
    }

    /// 里程碑可选的提醒提前量（天）。
    private static let milestoneLeadChoices = [0, 1, 3, 7]

    private static func milestoneLeadLabel(_ lead: Int) -> String {
        lead == 0 ? "当天提醒" : "提前 \(lead) 天提醒"
    }

    private static func clockText(hour: Int, minute: Int) -> String {
        String(format: "%02d:%02d", hour, minute)
    }

    private func milestoneRow(_ milestone: AnniversaryMilestone, isLast: Bool) -> some View {
        let reminderOn = item.milestoneReminderSteps.contains(milestone.id)
        let lead = item.milestoneLead(for: milestone.id)

        // 整行都是热区：以前只有 12pt 的小铃铛能点，用户根本找不到入口。
        return Button {
            milestonePrompt = milestone
        } label: {
            HStack(alignment: .top, spacing: 12) {
                VStack(spacing: 0) {
                    ZStack {
                        Circle()
                            .fill(milestone.reached ? accent : Color.clear)
                            .frame(width: 15, height: 15)
                        Circle()
                            .strokeBorder(milestone.reached ? Color.clear : Color.primary.opacity(0.26), lineWidth: 1.4)
                            .frame(width: 15, height: 15)
                        if milestone.reached {
                            Image(systemName: "checkmark")
                                .font(.system(size: 8, weight: .bold))
                                .foregroundStyle(.white)
                        }
                    }
                    if !isLast {
                        Rectangle()
                            .fill(Color.primary.opacity(0.14))
                            .frame(width: 1.2)
                            .frame(minHeight: 24)
                    }
                }

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(milestone.title)
                            .font(.subheadline.weight(milestone.isNext ? .semibold : .regular))
                            .foregroundStyle(.primary)
                        if milestone.isNext {
                            Text("下一个")
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundStyle(accent)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(accent.opacity(0.14), in: Capsule())
                        }
                    }
                    Text(milestone.date.chineseFullDate)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                .padding(.bottom, isLast ? 0 : 10)

                Spacer(minLength: 6)

                VStack(alignment: .trailing, spacing: 3) {
                    Text(milestone.reached ? "已达成" : (milestone.isNext ? "还有 \(milestone.daysAway) 天" : "待达成"))
                        .font(.caption)
                        .foregroundStyle(milestone.isNext ? accent : Color.secondary)

                    // 已达成的不再给提醒入口：那天已经过去了，排了也不会响。
                    if !milestone.reached {
                        HStack(spacing: 4) {
                            if reminderOn {
                                Text(lead == 0 ? "当天" : "\(lead) 天前")
                                    .font(.system(size: 9, weight: .medium))
                                    .foregroundStyle(accent.opacity(0.9))
                            }
                            Image(systemName: reminderOn ? "bell.fill" : "bell")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(reminderOn ? accent : Color.secondary.opacity(0.75))
                        }
                        .frame(height: 18)
                    }
                }
                .padding(.top, 1)
            }
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .allowsHitTesting(!milestone.reached)
        .accessibilityLabel(
            reminderOn
                ? "\(milestone.title)，\(lead == 0 ? "当天" : "提前 \(lead) 天")提醒，轻点修改"
                : "\(milestone.title)，为这一天加提醒"
        )
    }

    private func setMilestoneReminder(_ milestone: AnniversaryMilestone, lead: Int) {
        var steps = item.milestoneReminderSteps
        steps.insert(milestone.id)
        item.milestoneReminderSteps = steps

        var leads = item.milestoneLeadDays
        leads[milestone.id] = lead
        item.milestoneLeadDays = leads

        try? context.save()
        // 第一次用提醒的人还没被问过通知权限：这里补一次系统授权框，
        // 否则提醒排进去了、到点却一声不响（看起来就是「提醒不生效」）。
        NotificationService.requestAuthorizationIfNeeded()
        AnniversaryReminderService.scheduleMilestones(for: item)
        SoundLibrary.impact(.light)
    }

    private func clearMilestoneReminder(_ milestone: AnniversaryMilestone) {
        var steps = item.milestoneReminderSteps
        steps.remove(milestone.id)
        item.milestoneReminderSteps = steps

        var leads = item.milestoneLeadDays
        leads[milestone.id] = nil
        item.milestoneLeadDays = leads

        try? context.save()
        AnniversaryReminderService.scheduleMilestones(for: item)
        SoundLibrary.impact(.light)
    }

    // MARK: 提醒

    private var reminderSection: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: item.reminderEnabled ? "bell.fill" : "bell.slash")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(item.reminderEnabled ? accent : Color.secondary)
                .padding(.top, 1)

            VStack(alignment: .leading, spacing: 4) {
                Text(item.reminderEnabled ? "已开启提醒" : "没有提醒")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.primary)
                if item.reminderEnabled {
                    Text("提前 \(item.remindDaysBefore) 天 · \(String(format: "%02d:%02d", item.reminderHour, item.reminderMinute))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(item.reminderIsUrgent ? "到点会全屏响铃（旧系统用普通通知）。" : "到点发一条普通通知。")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                } else {
                    Text("在「编辑」里可以开启提醒，支持提前 1 / 2 / 3 / 7 / 15 / 30 天。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .fixedSize(horizontal: false, vertical: true)

            Spacer(minLength: 8)

            Button("编辑") { editing = true }
                .font(.caption.weight(.medium))
                .foregroundStyle(accent)
                .buttonStyle(.plain)
                .padding(.top, 1)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(cardColor, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    private func togglePin() {
        item.pinnedAt = item.isPinned ? nil : Date()
        try? context.save()
        SoundLibrary.impact(.light)
    }
}

// MARK: - 全屏看图

/// 点封面卡之后的全屏大图：只放照片本身，点一下（或右上角 ×）退出。
///
/// 单独一个视图是为了让「看大图」这件事和详情页的版式彻底解耦 ——
/// 详情页要的是稳定的排版，这里要的是照片铺满、没有一行字抢戏。
struct AnniversaryPhotoViewer: View {
    let item: Anniversary

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            if let cover = item.coverImage {
                // `scaledToFit` 只会「往小里收」，永远不会把容器撑出屏幕；
                // 不再自己量尺寸，也就没有把安全区边距算丢的机会。
                Image(uiImage: cover)
                    .resizable()
                    .scaledToFit()
            }

            VStack {
                HStack {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 38, height: 38)
                            .background(.ultraThinMaterial, in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("关闭")

                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)

                Spacer(minLength: 0)

                VStack(spacing: 4) {
                    Text(item.title)
                        .font(.headline)
                        .foregroundStyle(.white)
                    Text(item.date.chineseFullDate)
                        .font(.caption)
                        .foregroundStyle(Color.white.opacity(0.7))
                }
                .padding(.bottom, 24)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { dismiss() }
    }
}

// MARK: - 里程碑

struct AnniversaryMilestone: Identifiable {
    let id: Int
    let title: String
    let date: Date
    let reached: Bool
    let isNext: Bool
    let daysAway: Int

    /// 天数清单统一放在 `AnniversaryMilestoneSteps`：提醒服务要用同一份去取消旧提醒。
    static let steps: [Int] = AnniversaryMilestoneSteps.all

    /// 只给「正计时」（过去的一次性日子）算里程碑；倒计时不需要。
    static func build(for item: Anniversary, calendar: Calendar = .current) -> [AnniversaryMilestone] {
        guard item.isElapsedCounting else { return [] }
        let start = calendar.startOfDay(for: item.date)
        let today = calendar.startOfDay(for: Date())

        var result: [AnniversaryMilestone] = []
        var nextAssigned = false
        for step in steps {
            guard let date = calendar.date(byAdding: .day, value: step, to: start) else { continue }
            let reached = date <= today
            var title = "\(step) 天"
            if step % 365 == 0, step >= 365 {
                title = "\(step) 天 · \(step / 365) 周年"
            }
            let isNext = !reached && !nextAssigned
            if isNext { nextAssigned = true }
            let away = calendar.dateComponents([.day], from: today, to: date).day ?? 0
            result.append(
                AnniversaryMilestone(
                    id: step,
                    title: title,
                    date: date,
                    reached: reached,
                    isNext: isNext,
                    daysAway: max(0, away)
                )
            )
        }

        // 已达成的只留最近 3 个，太长没必要；未达成的多给一个，
        // 这样「下一个」和后面两个 77 天节点都排得出来。
        let reachedItems = result.filter(\.reached).suffix(3)
        let upcoming = result.filter { !$0.reached }.prefix(4)
        return Array(reachedItems) + Array(upcoming)
    }
}



/// 纪念日 / 倒计时日管理，可从周视图左上角或设置进入。
struct AnniversaryManagementView: View {
    @Environment(\.modelContext) private var context
    @Query(sort: \Anniversary.sortOrder) private var items: [Anniversary]

    @State private var editing: Anniversary?
    @State private var showingEditor = false

    var body: some View {
        NavigationStack {
            Group {
                if items.isEmpty {
                    ContentUnavailableView {
                        Label {
                            Text("还没有纪念日")
                        } icon: {
                            RWMarkIcon(size: 42)
                        }
                    } description: {
                        Text("添加一个纪念日或倒计时日，它会显示在周视图左上角。")
                    }
                } else {
                    List {
                        Section("\(items.count) 项") {
                            ForEach(items) { item in
                                Button {
                                    editing = item
                                } label: {
                                    HStack(spacing: 10) {
                                        Circle()
                                            .fill(Color(hex: item.colorHex))
                                            .frame(width: 10, height: 10)
                                        VStack(alignment: .leading, spacing: 3) {
                                            Text(item.title)
                                                .font(.body)
                                                .foregroundStyle(.primary)
                                            Text("\(item.typeLabel) · \(item.nextOccurrence.friendlyDescription)")
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                        }
                                        Spacer()
                                        Text(item.countdownText(from: Date()))
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(Color(hex: item.colorHex))
                                    }
                                }
                                .buttonStyle(.plain)
                            }
                            .onDelete { offsets in
                                for index in offsets { context.delete(items[index]) }
                                try? context.save()
                            }
                        }
                    }
                    .appPageBackground()
                    .listStyle(.insetGrouped)
                }
            }
            .navigationTitle("纪念日与倒计时")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        editing = nil
                        showingEditor = true
                    } label: {
                        Image(systemName: "plus")
                    }
                }
            }
            .sheet(isPresented: $showingEditor) {
                AnniversaryEditorView(item: nil)
            }
            .sheet(item: $editing) { item in
                AnniversaryEditorView(item: item)
            }
        }
    }
}

struct AnniversaryEditorView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss

    let item: Anniversary?

    @State private var title = ""
    @State private var date = Date()
    @State private var repeatsYearly = true
    @State private var isCountdown = false
    @State private var isBirthday = false
    @State private var note = ""
    @State private var colorHex = "#FF9F0A"
    @State private var showingDeleteConfirm = false

    // 置顶 / 背景
    @State private var pinned = false
    @State private var themeID: Int?
    @State private var coverData: Data?
    @State private var pickedPhoto: PhotosPickerItem?

    // 提醒
    @State private var reminderEnabled = false
    @State private var reminderTime = Calendar.current.date(
        bySettingHour: 9, minute: 0, second: 0, of: Date()
    ) ?? Date()
    @State private var remindDaysBefore = 0
    @State private var reminderIsUrgent = false

    // 农历
    @State private var useLunar = false
    @State private var lunarMonth = 1
    @State private var lunarDay = 1
    @State private var showingDateSheet = false

    /// 三种类型在模型里是三个 Bool（为了老数据能直接读），这里合成一个枚举给顶部分段用。
    private var kindBinding: Binding<AnniversaryKind> {
        Binding(
            get: {
                if isBirthday { return .birthday }
                if isCountdown { return .countdown }
                return .anniversary
            },
            set: { kind in
                isBirthday = kind == .birthday
                isCountdown = kind == .countdown
                // 生日每年都会到，默认开「每年」；倒计时日是一次性的，默认不重复。
                if kind == .birthday {
                    repeatsYearly = true
                } else if kind == .countdown {
                    repeatsYearly = false
                }
            }
        )
    }

    private var kindFooter: String {
        switch kindBinding.wrappedValue {
        case .birthday:
            return "生日单独一栏，按「还有几天」排；想按农历过就把下面的「按农历记录」打开。"
        case .anniversary:
            return "已经过去的日子显示「已经多少天」，还没到的显示「还有多少天」。"
        case .countdown:
            return "一次性的日子（上映、考试、出行），过完就不再占用首页。"
        }
    }

    private let colors = ["#FF9F0A", "#FF453A", "#30D158", "#4F8DF7", "#BF5AF2", "#64D2FF"]
    private let advanceOptions: [(String, Int)] = [
        ("当天", 0), ("提前 1 天", 1), ("提前 2 天", 2), ("提前 3 天", 3),
        ("提前 7 天", 7), ("提前 15 天", 15), ("提前 30 天", 30)
    ]

    var body: some View {
        NavigationStack {
            Form {
                // 类型放在最上面：新建时第一件事就是「这是哪种日子」，
                // 它决定下面留哪些字段（生日自动每年重复、倒计时日默认不重复）。
                Section {
                    AnniversaryKindSegment(selection: kindBinding)
                }
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 2, leading: 12, bottom: 6, trailing: 12))

                Section {
                    TextField("标题", text: $title)
                    AnniversaryDateRow(date: date, isLunar: useLunar) {
                        showingDateSheet = true
                    }
                    .listRowSeparator(.hidden)
                } header: {
                    Text("标题与日期")
                } footer: {
                    Text(kindFooter)
                }

                Section {
                    Picker("重复", selection: $repeatsYearly) {
                        Text("不重复").tag(false)
                        Text("每年").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .onChange(of: repeatsYearly) { _, on in
                        if on && isCountdown { isCountdown = false }
                    }
                } header: {
                    Text("重复")
                } footer: {
                    Text(repeatsYearly
                         ? "每年到这一天自动顺延；过了这天，天数会重新从「还有」开始算。"
                         : "只记这一天，过完就不再提醒。生日、结婚纪念日这类建议开「每年」。")
                }

                Section {
                    Toggle("按农历记录", isOn: $useLunar)
                    if useLunar {
                        HStack {
                            Text("对应公历")
                                .foregroundStyle(.secondary)
                            Spacer()
                            Text(date.chineseFullDate)
                                .foregroundStyle(.primary)
                        }
                        .font(.subheadline)
                    }
                } header: {
                    Text("农历")
                } footer: {
                    Text(useLunar
                         ? "农历日子每年落在公历的不同天；开了「每年重复」会自动换算到当年对应的那一天。闰月按正常月计算。"
                         : "生日、忌日这类按农历过的日子，可以在这里改用农历日期。")
                }

                Section {
                    TextField("想记的话写在这里", text: $note, axis: .vertical)
                        .lineLimit(1...4)
                } header: {
                    Text("备注")
                }

                Section("提醒") {
                    Toggle("开启提醒", isOn: $reminderEnabled)
                    if reminderEnabled {
                        DatePicker("提醒时间", selection: $reminderTime, displayedComponents: .hourAndMinute)
                        Picker("提醒时机", selection: $remindDaysBefore) {
                            ForEach(advanceOptions, id: \.1) { option in
                                Text(option.0).tag(option.1)
                            }
                        }
                        Toggle("紧急提醒（全屏闹钟）", isOn: $reminderIsUrgent)
                        if reminderIsUrgent {
                            Text("iOS 26 会在提醒时刻全屏响铃；旧系统使用普通通知。")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                Section("颜色") {
                    HStack(spacing: 12) {
                        ForEach(colors, id: \.self) { color in
                            Circle()
                                .fill(Color(hex: color))
                                .frame(width: 26, height: 26)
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

                Section("置顶") {
                    Toggle("在首页置顶", isOn: $pinned)
                    Text("置顶的日子固定在首页最上面，可以同时置顶多个；最近置顶的排得更前。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Section("背景") {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 12) {
                            themeChip(nil, name: "跟随颜色")
                            ForEach(AnniversaryTheme.all) { theme in
                                themeChip(theme, name: theme.name)
                            }
                        }
                        .padding(.vertical, 6)
                        .padding(.horizontal, 2)
                    }

                    PhotosPicker(selection: $pickedPhoto, matching: .images) {
                        Label(coverData == nil ? "从相册选一张背景" : "换一张背景", systemImage: "photo.on.rectangle.angled")
                    }

                    if let coverData, let image = UIImage(data: coverData) {
                        HStack(spacing: 12) {
                            Image(uiImage: image)
                                .resizable()
                                .scaledToFill()
                                .frame(width: 74, height: 48)
                                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                            Text("已选背景")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                            Spacer(minLength: 0)
                            Button("移除", role: .destructive) { self.coverData = nil }
                                .font(.subheadline)
                        }
                    }

                    Text("自定义图片会压到最长边 1400 存在本机；照片上的文字自动转成白色。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                if item != nil {
                    Section {
                        Button("删除", role: .destructive) {
                            showingDeleteConfirm = true
                        }
                    }
                }
            }
            .appPageBackground()
            .navigationTitle(item == nil ? "新建纪念日" : "编辑纪念日")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { save() }
                        .disabled(title.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .sheet(isPresented: $showingDateSheet) {
                AnniversaryDateSheet(date: $date, isLunar: $useLunar)
            }
            .alert("删除纪念日", isPresented: $showingDeleteConfirm) {
                Button("取消", role: .cancel) {}
                Button("删除", role: .destructive) {
                    if let item {
                        AnniversaryReminderService.cancel(for: item)
                        context.delete(item)
                    }
                    try? context.save()
                    dismiss()
                }
            } message: {
                Text("删除后提醒也会一并取消。")
            }
            .onAppear {
                guard let item else { return }
                title = item.title
                date = item.date
                repeatsYearly = item.repeatsYearly
                isCountdown = item.isCountdown
                isBirthday = item.isBirthday
                note = item.note
                colorHex = item.colorHex
                pinned = item.isPinned
                themeID = item.themeRaw
                coverData = item.coverImageData
                reminderEnabled = item.reminderEnabled
                remindDaysBefore = item.remindDaysBefore
                reminderIsUrgent = item.reminderIsUrgent
                useLunar = item.isLunar
                syncLunarFromDate()
                reminderTime = Calendar.current.date(
                    bySettingHour: item.reminderHour,
                    minute: item.reminderMinute,
                    second: 0,
                    of: Date()
                ) ?? Date()
            }
            .onChange(of: useLunar) { newValue in
                // 打开时把当前公历日期反解成农历月 / 日；关掉就保留换算好的公历日期。
                if newValue { syncLunarFromDate() }
            }
            .onChange(of: lunarMonth) { _ in if useLunar { applyLunarToDate() } }
            .onChange(of: lunarDay) { _ in if useLunar { applyLunarToDate() } }
            .onChange(of: pickedPhoto) { newItem in
                guard let newItem else { return }
                Task {
                    if let data = try? await newItem.loadTransferable(type: Data.self) {
                        coverData = ImageCompressor.compress(data)
                    }
                    pickedPhoto = nil
                }
            }
        }
    }

    /// 主题色卡
    @ViewBuilder
    private func themeChip(_ theme: AnniversaryTheme?, name: String) -> some View {
        let selected = themeID == theme?.id
        Button {
            themeID = theme?.id
            SoundLibrary.impact(.light)
        } label: {
            VStack(spacing: 5) {
                ZStack {
                    if let theme { theme.gradient }
                    else { Color(uiColor: .tertiarySystemFill) }
                    if selected {
                        Image(systemName: "checkmark")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(theme?.accent ?? Color.secondary)
                    }
                }
                .frame(width: 50, height: 34)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(selected ? Color.accentColor : Color.clear, lineWidth: 1.6)
                }
                Text(name)
                    .font(.system(size: 10))
                    .foregroundStyle(selected ? Color.primary : Color.secondary)
            }
        }
        .buttonStyle(.plain)
    }

    // MARK: 农历换算

    /// 把当前公历日期反解成农历月 / 日（打开「按农历记录」时用）。
    private func syncLunarFromDate() {
        let value = LunarCalendar.components(of: date)
        lunarMonth = value.month
        lunarDay = value.day
    }

    /// 选了农历月 / 日后，换算成「同一公历年里对应的那一天」。
    private func applyLunarToDate() {
        let calendar = Calendar.current
        let year = calendar.component(.year, from: date)
        var components = DateComponents()
        components.year = year
        components.month = 1
        components.day = 1
        guard let start = calendar.date(from: components) else { return }
        if let solar = LunarCalendar.date(
            lunarMonth: lunarMonth,
            lunarDay: lunarDay,
            onOrAfter: start
        ) {
            date = solar
        }
    }

    private func save() {
        let target = item ?? Anniversary()
        if target.modelContext == nil { context.insert(target) }
        target.title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        target.date = date
        target.repeatsYearly = repeatsYearly
        target.isLunar = useLunar
        target.isCountdown = isCountdown
        target.isBirthday = isBirthday
        target.note = note
        target.colorHex = colorHex
        // 只在首次置顶时打时间戳，避免反复编辑把置顶顺序顶乱
        target.pinnedAt = pinned ? (item?.pinnedAt ?? Date()) : nil
        target.themeRaw = themeID
        target.coverImageData = coverData
        if item == nil { target.sortOrder = 50 }

        let components = Calendar.current.dateComponents([.hour, .minute], from: reminderTime)
        target.reminderEnabled = reminderEnabled
        target.reminderHour = components.hour ?? 9
        target.reminderMinute = components.minute ?? 0
        target.remindDaysBefore = remindDaysBefore
        target.reminderIsUrgent = reminderIsUrgent

        try? context.save()
        if reminderEnabled {
            AnniversaryReminderService.schedule(for: target)
        } else {
            AnniversaryReminderService.cancel(for: target)
            // 主提醒关掉不代表里程碑提醒也关：它们各有各的开关。
            AnniversaryReminderService.scheduleMilestones(for: target)
        }
        dismiss()
    }
}

// MARK: - 板块设置

/// 「我的日子」右上角齿轮打开的设置：调生日 / 纪念日 / 倒计时日三块的上下顺序。
///
/// 顺序存在 `AnniversaryKind.orderKey`，页面上长按板块标题也能挪 —— 两处写的是同一份值。
struct AnniversaryBoardSettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage(AnniversaryKind.orderKey) private var orderRaw = AnniversaryKind.defaultOrder

    private var order: [AnniversaryKind] { AnniversaryKind.order(from: orderRaw) }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    ForEach(Array(order.enumerated()), id: \.element.id) { index, kind in
                        HStack(spacing: 12) {
                            Image(systemName: kind.icon)
                                .foregroundStyle(tint(kind))
                                .frame(width: 22)
                            Text(kind.title)
                            Spacer(minLength: 0)
                            Button {
                                move(kind, by: -1)
                            } label: {
                                Image(systemName: "chevron.up")
                                    .font(.footnote.weight(.semibold))
                            }
                            .buttonStyle(.borderless)
                            .disabled(index == 0)

                            Button {
                                move(kind, by: 1)
                            } label: {
                                Image(systemName: "chevron.down")
                                    .font(.footnote.weight(.semibold))
                            }
                            .buttonStyle(.borderless)
                            .disabled(index == order.count - 1)
                        }
                    }
                } header: {
                    Text("板块顺序")
                } footer: {
                    Text("排在前面的显示在上面。也可以直接在「我的日子」里长按板块标题，上下挪一块。")
                }

                Section {
                    Text("生日单独一栏，是按「还有几天」排的；纪念日看的是已经过了多久；倒计时日是一次性或还没到的日子。类型在每条记录的编辑页里切换。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("板块设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                        .fontWeight(.semibold)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func move(_ kind: AnniversaryKind, by offset: Int) {
        var list = order
        guard let index = list.firstIndex(of: kind) else { return }
        let target = index + offset
        guard list.indices.contains(target) else { return }
        withAnimation(.easeInOut(duration: 0.2)) {
            list.swapAt(index, target)
            orderRaw = AnniversaryKind.raw(from: list)
        }
    }

    private func tint(_ kind: AnniversaryKind) -> Color {
        switch kind {
        case .birthday: return .mint
        case .anniversary: return .pink
        case .countdown: return .orange
        }
    }
}
