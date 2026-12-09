import SwiftUI
import SwiftData
import UIKit
import UniformTypeIdentifiers

// MARK: - 设置首页（一级）

/// 设置首页只放「目录」：每一项点进去才是真正的开关。
///
/// 以前所有开关都平铺在这一页上，要滚三四屏才能到底 —— 想改个底色得先找半天。
/// 现在按用途分成六个入口，每行右边顺带显示当前值，不点进去也能看到大概状况。
struct SettingsView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.colorScheme) private var colorScheme
    @EnvironmentObject private var notificationService: NotificationService
    @EnvironmentObject private var syncService: SyncService
    @EnvironmentObject private var cycleHealth: CycleHealthService

    @AppStorage(AppBackground.storageKey) private var backgroundRaw = ""
    @AppStorage(CycleSettings.enabledKey) private var cycleTrackingEnabled = true
    @AppStorage("appIconTitle") private var appIconTitle = "樱粉"
    /// 首页那一行也要显示「页面底图」当前的状态。
    @AppStorage(PageBackdropStore.enabledKey) private var backdropEnabled = false
    @AppStorage(PageBackdropStore.photoKey) private var backdropUsesPhoto = false
    @AppStorage(PageBackdropStore.presetKey) private var backdropPreset = BackdropPreset.none.rawValue

    @State private var showingAnniversaryManager = false

    /// 当前安装包的版本号（project.yml → Info.plist）。
    private var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.01"
    }

    var body: some View {
        NavigationStack {
            Form {
                // 数据库出过问题时把话说清楚：用户至少知道数据去哪了、备份在哪。
                if let issue = PersistenceController.shared.startupIssue {
                    Section {
                        Label {
                            Text(issue)
                                .font(.caption)
                                .foregroundStyle(.orange)
                        } icon: {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(.orange)
                        }
                    } header: {
                        Text("启动提示")
                    }
                }

                // 崩过之后把「崩在哪一步」摆出来：用户能直接说清楚，不用猜。
                if StartupGuard.previousRunCrashed {
                    Section {
                        Label {
                            Text("上次启动中途退出，中断在「\(StartupGuard.lastPhase ?? "未知阶段")」。自动同步已暂停，经期页里点「立即同步」可以手动跑一轮。")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        } icon: {
                            Image(systemName: "bolt.horizontal.circle.fill")
                                .foregroundStyle(.orange)
                        }
                    } header: {
                        Text("上次异常退出")
                    }
                }

                Section {
                    entry(
                        title: "外观与底色",
                        icon: "paintbrush.fill",
                        tint: .purple,
                        value: AppBackground.resolved(raw: backgroundRaw, scheme: colorScheme).title
                    ) {
                        AppearanceSettingsView()
                    }

                    entry(
                        title: "页面底图",
                        icon: "photo.on.rectangle.angled",
                        tint: .pink,
                        value: backdropTitle
                    ) {
                        PageBackdropSettingsView()
                    }

                    entry(
                        title: "App 图标",
                        icon: "app.badge.fill",
                        tint: .pink,
                        value: appIconTitle
                    ) {
                        AppIconSettingsView()
                    }

                    entry(
                        title: "通知与提醒音",
                        icon: "bell.badge.fill",
                        tint: .orange,
                        value: notificationService.authorizationGranted ? "已开启" : "未开启"
                    ) {
                        NotificationSettingsView()
                    }

                    entry(
                        title: "提醒事项与日历同步",
                        icon: "arrow.triangle.2.circlepath",
                        tint: .blue,
                        value: syncService.isEnabled ? "已开启" : "已关闭"
                    ) {
                        SyncSettingsView()
                    }

                    entry(
                        title: "Apple 健康",
                        icon: "heart.text.square.fill",
                        tint: CyclePalette.rose,
                        value: cycleTrackingEnabled ? cycleHealth.statusMessage : "已关闭"
                    ) {
                        HealthSettingsView()
                    }

                    entry(
                        title: "视图与操作",
                        icon: "rectangle.3.group.fill",
                        tint: .green,
                        value: nil
                    ) {
                        ViewSettingsView()
                    }

                    entry(
                        title: "数据",
                        icon: "externaldrive.fill",
                        tint: .gray,
                        value: nil
                    ) {
                        DataSettingsView()
                    }
                }

                Section {
                    Button {
                        showingAnniversaryManager = true
                    } label: {
                        Label {
                            Text("管理纪念日与倒计时日")
                        } icon: {
                            RWMarkIcon(size: 20)
                        }
                    }

                    NavigationLink {
                        DiagnosticsView()
                    } label: {
                        Label("运行诊断", systemImage: "stethoscope")
                    }

                    NavigationLink {
                        AboutSettingsView(version: currentVersion)
                    } label: {
                        LabeledContent {
                            Text(currentVersion)
                                .foregroundStyle(.secondary)
                        } label: {
                            Label("关于", systemImage: "info.circle.fill")
                        }
                    }
                } header: {
                    Text("更多")
                } footer: {
                    Text("App 出问题时来这里「运行诊断」，把内容复制发出来就能定位到具体哪一步。")
                }
            }
            .appPageBackground()
            .navigationTitle("设置")
            .sheet(isPresented: $showingAnniversaryManager) {
                AnniversaryManagementView()
            }
            .onAppear {
                notificationService.refreshAuthorization()
                if !cycleTrackingEnabled { cycleHealth.trackingDidDisable() }
                // 用户可能刚在系统设置里改过健康权限：进设置页时把状态和「只读」重新判一次。
                cycleHealth.refreshAuthorizationStatus()
            }
        }
    }

    /// 设置首页那一行右侧显示的值：没开就是「未开启」，开了显示是图片还是哪个图案。
    private var backdropTitle: String {
        guard backdropEnabled else { return "未开启" }
        if backdropUsesPhoto, PageBackdropStore.shared.image != nil { return "相册图片" }
        let preset = BackdropPreset(rawValue: backdropPreset) ?? .none
        return preset == .none ? "未开启" : preset.title
    }

    /// 一行入口：图标 + 标题 + 右侧当前值。
    private func entry<Destination: View>(
        title: String,
        icon: String,
        tint: Color,
        value: String?,
        @ViewBuilder destination: @escaping () -> Destination
    ) -> some View {
        NavigationLink {
            destination()
        } label: {
            LabeledContent {
                if let value {
                    Text(value)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            } label: {
                Label {
                    Text(title)
                } icon: {
                    Image(systemName: icon)
                        .foregroundStyle(tint)
                }
            }
        }
    }
}

// MARK: - 外观与底色

struct AppearanceSettingsView: View {
    @AppStorage("appearance") private var appearance = 0
    @AppStorage("globalFontScale") private var globalFontScale = 1
    @AppStorage(AppBackground.storageKey) private var backgroundRaw = ""
    /// 首页那一行要显示「页面底图」当前是什么，所以这里也读一下这两个键。
    @AppStorage(PageBackdropStore.enabledKey) private var backdropEnabled = false
    @AppStorage(PageBackdropStore.photoKey) private var backdropUsesPhoto = false
    @AppStorage(PageBackdropStore.presetKey) private var backdropPreset = BackdropPreset.none.rawValue

    var body: some View {
        Form {
            Section("外观") {
                Picker("主题", selection: $appearance) {
                    Text("跟随系统").tag(0)
                    Text("浅色").tag(1)
                    Text("深色").tag(2)
                }
                Picker("全局字体大小", selection: $globalFontScale) {
                    Text("小").tag(0)
                    Text("标准").tag(1)
                    Text("大").tag(2)
                    Text("特大").tag(3)
                    Text("超大").tag(4)
                }
            }

            Section {
                AppBackgroundPicker()
            } header: {
                Text("页面底色")
            } footer: {
                Text("深色那一行配合深色外观使用；浅色那一行（樱粉 / 肉色 / 雾紫 / 奶油 / 薄荷 / 雾蓝 / 月白）会把 App 切到浅色外观，卡片变白底、文字转深。任务、周视图、日历、纪念日、设置会同时换色，面板与标签栏跟着一起调。")
            }

            Section {
                NavigationLink {
                    PageBackdropSettingsView()
                } label: {
                    LabeledContent {
                        Text(backdropSummary)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    } label: {
                        Label {
                            Text("页面底图")
                        } icon: {
                            Image(systemName: "photo.on.rectangle.angled")
                                .foregroundStyle(.pink)
                        }
                    }
                }
            } footer: {
                Text("可以传一张自己的图，也可以用内置的星空 / 小雏菊 / 云朵 / 圆点。卡片与列表行保持实色，字不会看不清。")
            }
        }
        .appPageBackground()
        .navigationTitle("外观与底色")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var backdropSummary: String {
        guard backdropEnabled else { return "未开启" }
        if backdropUsesPhoto, PageBackdropStore.shared.image != nil { return "相册图片" }
        return (BackdropPreset(rawValue: backdropPreset) ?? .none).title
    }
}

// MARK: - 通知与提醒音

struct NotificationSettingsView: View {
    @EnvironmentObject private var notificationService: NotificationService
    @ObservedObject private var sounds = SoundLibrary.shared

    @State private var alarmStatus = "检查中…"
    @State private var showingSoundImporter = false
    @State private var soundImportError = ""

    var body: some View {
        Form {
            Section("通知与紧急闹钟") {
                LabeledContent(
                    "通知权限",
                    value: notificationService.authorizationGranted ? "已开启" : "未开启"
                )
                Button("前往系统设置") { openSystemSettings() }
                Button("重新申请权限") {
                    notificationService.requestAuthorization()
                }
                LabeledContent("iOS 26 紧急全屏闹钟", value: alarmStatus)
                Button("申请紧急闹钟权限") {
                    Task {
                        await UrgentAlarmService.requestAuthorizationIfNeeded()
                        alarmStatus = await UrgentAlarmService.statusDescription()
                    }
                }
            }

            Section {
                Picker("提醒音", selection: $sounds.selectedKind) {
                    Text("系统默认").tag("system")
                    Text("无声音").tag("none")
                    Text("自选音频").tag("custom")
                }
                .pickerStyle(.menu)

                if sounds.selectedKind == "custom" {
                    if sounds.sounds.isEmpty {
                        Text("还没有导入音频，先点下面的「导入自选音频」。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(sounds.sounds) { sound in
                            Button {
                                sounds.selectedSoundName = sound.fileName
                                sounds.selectedKind = "custom"
                            } label: {
                                HStack {
                                    Image(systemName: sounds.selectedSoundName == sound.fileName
                                          ? "checkmark.circle.fill" : "circle")
                                    Text(sound.displayName)
                                    Spacer()
                                }
                                .foregroundStyle(.primary)
                            }
                        }
                        Button("删除当前音频", role: .destructive) {
                            if let current = sounds.sounds.first(where: { $0.fileName == sounds.selectedSoundName }) {
                                sounds.deleteSound(current)
                            }
                        }
                    }
                }

                Button("导入自选音频") { showingSoundImporter = true }
                Toggle("通知震动 / 触感反馈", isOn: $sounds.hapticsEnabled)
                if !soundImportError.isEmpty {
                    Text(soundImportError)
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            } header: {
                Text("提醒声音与震动")
            } footer: {
                Text("自选音频会转码保存到本机，作为普通任务、地理提醒和稍后提醒的声音；锁屏状态下的震动由 iOS 通知设置决定。")
            }
        }
        .appPageBackground()
        .navigationTitle("通知与提醒音")
        .navigationBarTitleDisplayMode(.inline)
        .fileImporter(
            isPresented: $showingSoundImporter,
            allowedContentTypes: [UTType.audio],
            allowsMultipleSelection: false
        ) { result in
            Task {
                switch result {
                case .success(let urls):
                    if let url = urls.first {
                        let imported = await sounds.importSound(from: url)
                        soundImportError = imported == nil ? "这个音频格式无法导入，请换一个文件。" : ""
                    }
                case .failure:
                    soundImportError = "导入失败，请重试。"
                }
            }
        }
        .onAppear { refreshAlarmStatus() }
    }

    private func refreshAlarmStatus() {
        Task { alarmStatus = await UrgentAlarmService.statusDescription() }
    }

    private func openSystemSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
    }
}

// MARK: - 同步

struct SyncSettingsView: View {
    @Environment(\.modelContext) private var context
    @EnvironmentObject private var syncService: SyncService

    var body: some View {
        Form {
            Section {
                Toggle("双向同步", isOn: Binding(
                    get: { syncService.isEnabled },
                    set: { newValue in
                        Task {
                            await syncService.setEnabled(newValue, context: context)
                        }
                    }
                ))
                LabeledContent("状态", value: syncService.statusMessage)
                LabeledContent("提醒事项权限", value: syncService.remindersGranted ? "已授权" : "未授权")
                LabeledContent("日历权限", value: syncService.calendarGranted ? "已授权" : "未授权")
                Button("立即同步") {
                    syncService.syncIfNeeded(context: context)
                }
                .disabled(!syncService.isEnabled)
            } header: {
                Text("提醒事项与日历同步")
            } footer: {
                Text("首次在系统弹窗里允许权限后会自动开启，不需要再手动打开这个开关；开关只用来随时关闭同步。")
            }

            Section {
                Text("开启后会读取所有提醒事项清单并按清单颜色区分任务；新任务默认写入系统提醒事项的默认清单，也可在快速创建时选择日历或具体清单。在系统提醒事项/日历里删除的任务，App 内会自动移除。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text("关于旗标与紧急：Apple 未开放 EventKit 写入旗标 / iOS 26.2 Urgent 的接口，因此 App 会把旗标写成备注标记 + 中优先级、把紧急写成最高优先级 + 到点闹钟；系统里手动打的旗标会尽力读取回来。这两项无法变成系统提醒事项里的原生旗标 / 紧急开关。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .appPageBackground()
        .navigationTitle("提醒事项与日历同步")
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - Apple 健康

struct HealthSettingsView: View {
    @Environment(\.modelContext) private var context
    @EnvironmentObject private var cycleHealth: CycleHealthService
    @AppStorage(CycleSettings.enabledKey) private var cycleTrackingEnabled = true
    @AppStorage(CycleSettings.manualCycleLengthKey) private var manualCycleLength = 0

    var body: some View {
        Form {
            Section {
                Toggle(isOn: $cycleTrackingEnabled) {
                    Label {
                        Text("记录经期")
                    } icon: {
                        Image(systemName: "heart.text.square.fill")
                            .foregroundStyle(CyclePalette.rose)
                    }
                }
                .tint(CyclePalette.rose)

                if cycleTrackingEnabled {
                    NavigationLink {
                        CycleView()
                    } label: {
                        Label {
                            Text("经期跟踪")
                        } icon: {
                            Image(systemName: "calendar.badge.clock")
                                .foregroundStyle(CyclePalette.rose)
                        }
                    }
                    LabeledContent("健康权限", value: cycleHealth.statusMessage)
                    Button(cycleHealth.lastSyncDate == nil ? "连接「健康」" : "立即同步经期") {
                        Task {
                            if !cycleHealth.isAuthorized {
                                _ = await cycleHealth.requestAuthorization()
                            }
                            await cycleHealth.sync(context: context, manual: true)
                        }
                    }
                    if cycleHealth.autoSyncPaused {
                        Button("恢复自动同步") {
                            cycleHealth.resumeAutoSync()
                            Task { await cycleHealth.sync(context: context, manual: true) }
                        }
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(CyclePalette.rose)
                    }
                    if let problem = cycleHealth.problemMessage {
                        Text(problem)
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }

                    NavigationLink {
                        CyclePredictionSettingsView()
                    } label: {
                        LabeledContent("预测口径") {
                            Text(manualCycleLength == 0 ? "自动" : "固定 \(manualCycleLength) 天")
                                .foregroundStyle(.secondary)
                        }
                    }
                } else {
                    Text("已关闭：不读取也不写入「健康」，日历上不再标记经期。本机已有的经期记录会保留。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text("Apple 健康")
            } footer: {
                Text("与「健康 → 经期跟踪」双向同步，连「月经量」也按天对齐：健康里新增、改日期、删掉一次经期，App 都会跟着更新；App 内记的每一天也会写回健康。关掉上面的开关可以在不想记录 / 只想测试任务功能时彻底断开健康。Apple 的预测数据不对外开放，这里用你自己的平均周期在本地推算。\n记错了某一天（比如想记 4 日、点成 3 日）：进「经期跟踪」，直接在月历上把那一天再点一下就能取消；整次记错就长按历史记录里的那一条删掉。")
            }
        }
        .appPageBackground()
        .navigationTitle("Apple 健康")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: cycleTrackingEnabled) { enabled in
            if enabled {
                Task { await cycleHealth.trackingDidEnable(context: context) }
            } else {
                cycleHealth.trackingDidDisable()
            }
        }
    }
}

// MARK: - 经期预测口径

/// 「预测下次经期」用哪个周期长度。
///
/// HealthKit 只提供**已经发生**的经期样本，苹果健康里那句「预计 12月7日」是它自己模型算的，
/// 第三方 App 读不到。所以这里只能本地推算：默认按记录加权平均，
/// 想和健康里看到的日期完全一致时，直接把周期长度钉住即可。
struct CyclePredictionSettingsView: View {
    @Query(sort: \CycleRecord.startDate) private var records: [CycleRecord]
    @AppStorage(CycleSettings.manualCycleLengthKey) private var manualLength = 0

    private var stats: CycleStats {
        CycleMath.stats(records: records.filter { $0.isAlive })
    }

    var body: some View {
        Form {
            Section {
                Picker("周期长度", selection: $manualLength) {
                    Text("自动（按记录推算）").tag(0)
                    ForEach(Array(21...35), id: \.self) { days in
                        Text("固定 \(days) 天").tag(days)
                    }
                }
                .pickerStyle(.navigationLink)
            } header: {
                Text("预测")
            } footer: {
                Text("「自动」会把最近几次周期的间隔做加权平均（越近的权重越大）。如果和「健康 → 经期跟踪」里的预测日差个一两天，把这里改成和健康相同的周期长度，日期就会对齐。")
            }

            if stats.recordedCount > 0 {
                Section {
                    LabeledContent("上次开始", value: stats.lastStart.map(CycleFormat.monthDay) ?? "—")
                    LabeledContent("参与平均的周期", value: "\(stats.cycleSampleCount) 个")
                    if !stats.isLengthManual {
                        LabeledContent("加权平均周期", value: "\(stats.averageCycleLength) 天")
                    }
                    LabeledContent("平均经期", value: "\(stats.averagePeriodLength) 天")
                    if let next = stats.nextStart {
                        LabeledContent("预计下次开始", value: CycleFormat.monthDayWeekday(next))
                    }
                } header: {
                    Text("当前依据")
                }
            }
        }
        .appPageBackground()
        .navigationTitle("预测口径")
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - 视图与操作

struct ViewSettingsView: View {
    @AppStorage("strikethroughCompleted") private var strikethroughCompleted = true
    @AppStorage("weekStartHour") private var weekStartHour = 7
    @AppStorage("weekStartsOnMonday") private var weekStartsOnMonday = true
    @AppStorage(CalendarWeekStart.storageKey) private var calendarMondayFirst = false

    var body: some View {
        Form {
            Section {
                Toggle("已完成任务显示删除线", isOn: $strikethroughCompleted)
                NavigationLink {
                    CalendarSettingsView()
                } label: {
                    LabeledContent("日历设置") {
                        Text(calendarMondayFirst ? "周一起始" : "周日起始")
                            .foregroundStyle(.secondary)
                    }
                }
                Toggle("周视图以周一为起始日", isOn: $weekStartsOnMonday)
                Stepper("周视图起始时间：\(weekStartHour):00", value: $weekStartHour, in: 0...20)
            } header: {
                Text("视图")
            } footer: {
                Text("日历设置里可以选「日历／经期日历」每周从周日还是周一开始；周视图的起始日在这里单独调。周视图的字号、行数、阴影与配色在周视图工具栏的 Aa 里单独调。")
            }
        }
        .appPageBackground()
        .navigationTitle("视图与操作")
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - 日历设置

/// 日历的显示偏好。从日历页右上角的滑杆按钮直接打开，也可以从「设置 → 视图与操作」进来。
struct CalendarSettingsView: View {
    @AppStorage(CalendarWeekStart.storageKey) private var mondayFirst = false
    @AppStorage(CalendarDaySize.storageKey) private var daySizeIndex = 1
    @AppStorage(CalendarTodayPalette.storageKey) private var todayPaletteRaw = CalendarTodayPalette.lilac.rawValue
    /// 经期日又正好是今天时，「今天」那个环要不要换一套单独的颜色。
    /// 关掉 = 跟随上面选的那六套今日环配色；打开 = 用下面选的白色 / 深粉 / 浅灰。
    @AppStorage(CycleTodayRingStyle.enabledKey) private var separateCycleRing = true
    @AppStorage(CycleTodayRingStyle.styleKey) private var cycleRingStyleRaw = CycleTodayRingStyle.fallback.rawValue
    // 日历页下半部分两个模块的显隐与顺序（和日历页共用同一份存储键）。
    @AppStorage(CalendarModule.orderKey) private var moduleOrderRaw = CalendarModule.defaultOrder
    @AppStorage(CalendarModule.showsAnniversaryKey) private var showsAnniversaryModule = true
    @AppStorage(CalendarModule.showsTasksKey) private var showsTasksModule = true
    @Environment(\.colorScheme) private var colorScheme

    private var modules: [CalendarModule] { CalendarModule.order(from: moduleOrderRaw) }

    private func move(_ module: CalendarModule, by offset: Int) {
        var list = modules
        guard let index = list.firstIndex(of: module) else { return }
        let target = index + offset
        guard list.indices.contains(target) else { return }
        // 交换要带上来才会「滑一下」，否则两行是硬切，看不出发生了什么。
        withAnimation(.snappy(duration: 0.28)) {
            list.swapAt(index, target)
            moduleOrderRaw = CalendarModule.raw(from: list)
        }
        SoundLibrary.impact(.light)
    }

    private var dayFontSize: CGFloat { CalendarDaySize.size(for: daySizeIndex) }
    private var dayCircleSize: CGFloat { dayFontSize + 12 }

    private var todayPalette: CalendarTodayPalette {
        CalendarTodayPalette(rawValue: todayPaletteRaw) ?? .lilac
    }

    /// 经期日遇上今天时选中的那套单独环色（存坏了就回默认深粉）。
    private var cycleRingStyle: CycleTodayRingStyle {
        CycleTodayRingStyle(rawValue: cycleRingStyleRaw) ?? .fallback
    }

    var body: some View {
        Form {
            Section {
                Picker("每周第一天", selection: $mondayFirst) {
                    Text("周日").tag(false)
                    Text("周一").tag(true)
                }
                .pickerStyle(.segmented)
            } header: {
                Text("日历")
            } footer: {
                Text("同时作用于日历月历和经期日历的表头；日期会跟着整列移动，记录本身不变。")
            }

            Section {
                Picker("日期字号", selection: $daySizeIndex) {
                    ForEach(CalendarDaySize.options.indices, id: \.self) { index in
                        Text(CalendarDaySize.options[index].title).tag(index)
                    }
                }
                .pickerStyle(.segmented)
            } footer: {
                Text("只影响日历月历里的日期数字大小，格子高度会跟着一起调整。")
            }

            Section {
                // 六套配色一行排开：每格是一个「今日环 + 数字」的真实样子，
                // 选中那格外面再套一个系统勾选环，不靠颜色深浅判断（色盲也能看清）。
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 10) {
                    ForEach(CalendarTodayPalette.allCases) { palette in
                        Button {
                            todayPaletteRaw = palette.rawValue
                        } label: {
                            VStack(spacing: 6) {
                                ZStack {
                                    Circle()
                                        .strokeBorder(palette.ring(for: colorScheme), lineWidth: 1.8)
                                        .frame(width: 34, height: 34)
                                    Text("7")
                                        .font(.system(size: 15, weight: .bold, design: .rounded))
                                        .foregroundStyle(palette.text(for: colorScheme))
                                }
                                Text(palette.title)
                                    .font(.caption)
                                    .foregroundStyle(.primary)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                            .background {
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .fill(Color.primary.opacity(0.05))
                            }
                            .overlay {
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .strokeBorder(
                                        palette == todayPalette ? Color.primary.opacity(0.55) : Color.clear,
                                        lineWidth: 1.4
                                    )
                            }
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("今日环配色：\(palette.title)")
                        .accessibilityAddTraits(palette == todayPalette ? [.isSelected] : [])
                    }
                }
                .padding(.vertical, 4)
            } header: {
                Text("今日环配色")
            } footer: {
                Text("月历和吸顶周条上「今天」那个空心环与数字的颜色。浅色、深色外观各有一套色值，跟随系统自动切换。经期跟踪页的今日环也用这一套。")
            }

            Section {
                Toggle(isOn: $separateCycleRing) {
                    Label("经期日遇上今天时用单独颜色", systemImage: "circle.dashed")
                }

                if separateCycleRing {
                    // 三选一：每格画的是「玫红实心盘 + 外面那个环」的真实样子，
                    // 直接看环压在粉盘上够不够分得开，不用回日历里试。
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 10) {
                        ForEach(CycleTodayRingStyle.allCases) { style in
                            Button {
                                cycleRingStyleRaw = style.rawValue
                            } label: {
                                VStack(spacing: 6) {
                                    ZStack {
                                        Circle()
                                            .fill(CyclePalette.rose)
                                            .frame(width: 26, height: 26)
                                        Circle()
                                            .strokeBorder(style.color(for: colorScheme), lineWidth: 1.8)
                                            .frame(width: 34, height: 34)
                                    }
                                    .frame(width: 38, height: 38)
                                    Text(style.title)
                                        .font(.caption)
                                        .foregroundStyle(.primary)
                                }
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 8)
                                .background {
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .fill(Color.primary.opacity(0.05))
                                }
                                .overlay {
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .strokeBorder(
                                            style == cycleRingStyle ? Color.primary.opacity(0.55) : Color.clear,
                                            lineWidth: 1.4
                                        )
                                }
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("经期日今日环：\(style.title)")
                            .accessibilityAddTraits(style == cycleRingStyle ? [.isSelected] : [])
                        }
                    }
                    .padding(.vertical, 4)
                } else {
                    // 关掉单独颜色时，把「跟随」的样子直接画出来：当前配色的环压在粉盘上。
                    HStack(spacing: 12) {
                        ZStack {
                            Circle()
                                .fill(CyclePalette.rose)
                                .frame(width: 26, height: 26)
                            Circle()
                                .strokeBorder(todayPalette.ring(for: colorScheme), lineWidth: 1.8)
                                .frame(width: 34, height: 34)
                        }
                        .frame(width: 38, height: 38)
                        Text("跟随今日环配色：\(todayPalette.title)")
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 2)
                }
            } header: {
                Text("经期日遇上今天")
            } footer: {
                Text("关掉就沿用上面那六套今日环配色；打开可以单独指定——白色干净、深粉色和经期粉分得最开、浅灰色最不抢眼。这一项同时作用于日历月历、吸顶周条和经期跟踪页。")
            }

            Section {
                Toggle(isOn: $showsAnniversaryModule) {
                    Label("纪念日模块", systemImage: "calendar.badge.clock")
                }
                Toggle(isOn: $showsTasksModule) {
                    Label("当天任务模块", systemImage: "checklist")
                }
            } header: {
                Text("显示哪些模块")
            } footer: {
                Text("只影响日历页下半部分显示什么，两个都关掉就只看月历。任务和纪念日本身不会被删。")
            }

            Section {
                ForEach(Array(modules.enumerated()), id: \.element.id) { index, module in
                    HStack(spacing: 12) {
                        Image(systemName: module.icon)
                            .foregroundStyle(.secondary)
                            .frame(width: 22)
                        Text(module.title)
                        Spacer(minLength: 0)
                        Button {
                            move(module, by: -1)
                        } label: {
                            Image(systemName: "chevron.up")
                                .font(.footnote.weight(.semibold))
                        }
                        .buttonStyle(.borderless)
                        .disabled(index == 0)

                        Button {
                            move(module, by: 1)
                        } label: {
                            Image(systemName: "chevron.down")
                                .font(.footnote.weight(.semibold))
                        }
                        .buttonStyle(.borderless)
                        .disabled(index == modules.count - 1)
                    }
                }
                // 顺序变化时让两行自己滑过去，而不是瞬间对调。
                .animation(.snappy(duration: 0.28), value: moduleOrderRaw)
            } header: {
                Text("上下顺序")
            } footer: {
                Text("排在前面的模块显示在上面。纪念日在上面时，滑进日历第一眼看到的是日子；任务在上面时，第一眼看到的是今天要做什么。")
            }

            Section {
                HStack(spacing: 2) {
                    ForEach(CalendarWeekStart.symbols, id: \.self) { symbol in
                        Text(symbol)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity)
                    }
                }
                .padding(.vertical, 6)

                // 字号预览：和月历里同一套圆 + 同一个字号，调完不用退出去看效果。
                // 第 7 格就是「今天」：空心环 + 今日色数字，和月历里长得一样。
                HStack(spacing: 2) {
                    ForEach(previewDays, id: \.self) { day in
                        Text("\(day)")
                            .font(.system(
                                size: dayFontSize,
                                weight: day == 7 ? .bold : .regular,
                                design: .rounded
                            ))
                            .foregroundStyle(day == 7 ? todayPalette.text(for: colorScheme) : Color.primary)
                            .frame(width: dayCircleSize, height: dayCircleSize)
                            .overlay {
                                if day == 7 {
                                    Circle()
                                        .strokeBorder(todayPalette.ring(for: colorScheme), lineWidth: 1.6)
                                        .frame(width: dayCircleSize + 6, height: dayCircleSize + 6)
                                }
                            }
                            .frame(maxWidth: .infinity)
                    }
                }
                .padding(.vertical, 4)
            } header: {
                Text("预览")
            } footer: {
                Text("第 7 格是「今天」的样子：空心环 + 今日色数字。")
            }
        }
        .navigationTitle("日历设置")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var previewDays: [Int] { [1, 2, 3, 4, 5, 6, 7] }
}

// MARK: - 数据

struct DataSettingsView: View {
    @Environment(\.modelContext) private var context
    @EnvironmentObject private var notificationService: NotificationService

    @Query private var tasks: [TaskItem]
    @Query private var lists: [TaskList]
    @Query private var tags: [Tag]

    @State private var showingClearConfirm = false

    var body: some View {
        Form {
            Section("数据") {
                LabeledContent("任务", value: "\(tasks.count) 条")
                LabeledContent("清单", value: "\(lists.count) 个")
                LabeledContent("标签", value: "\(tags.count) 个")
                Button("清除所有已完成任务", role: .destructive) {
                    showingClearConfirm = true
                }
                .disabled(!tasks.contains { $0.isCompleted })
            }

            if !listLegend.isEmpty {
                Section("提醒事项清单颜色") {
                    ForEach(listLegend) { item in
                        HStack {
                            Circle().fill(item.color).frame(width: 10, height: 10)
                            Text(item.name)
                            Spacer()
                            Text("\(item.count) 项")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
        .appPageBackground()
        .navigationTitle("数据")
        .navigationBarTitleDisplayMode(.inline)
        .alert("清除已完成任务", isPresented: $showingClearConfirm) {
            Button("取消", role: .cancel) {}
            Button("清除", role: .destructive) { clearCompleted() }
        } message: {
            Text("所有已完成任务将被永久删除。")
        }
    }

    private struct ListLegendItem: Identifiable {
        let name: String
        let color: Color
        let count: Int
        var id: String { name }
    }

    private var listLegend: [ListLegendItem] {
        var stats: [String: (color: Color, count: Int)] = [:]
        for task in tasks {
            guard let name = task.sourceListName, !name.isEmpty else { continue }
            let color: Color
            if let hex = task.sourceColorHex, !hex.isEmpty {
                color = Color(hex: hex)
            } else if let list = task.list {
                color = Color(hex: list.colorHex)
            } else {
                color = .accentColor
            }
            let existing = stats[name]
            stats[name] = (color, (existing?.count ?? 0) + 1)
        }
        return stats.map { ListLegendItem(name: $0.key, color: $0.value.color, count: $0.value.count) }
            .sorted { $0.name < $1.name }
    }

    private func clearCompleted() {
        for task in tasks where task.isCompleted {
            notificationService.cancel(for: task)
            let ids = DeletedTaskExternalIDs(
                reminderID: task.reminderIdentifier,
                eventID: task.calendarEventIdentifier
            )
            NotificationCenter.default.post(name: .flowTaskTaskDidDelete, object: ids)
            context.delete(task)
        }
        try? context.save()
        NotificationCenter.default.post(name: .flowTaskDataDidChange, object: nil)
    }
}

// MARK: - 关于

struct AboutSettingsView: View {
    let version: String

    var body: some View {
        Form {
            Section("关于") {
                LabeledContent("应用", value: "FlowTask")
                // 版本号由 project.yml 的 MARKETING_VERSION 注入 Info.plist，
                // 这里直接读取，避免设置页与安装包版本不一致。
                NavigationLink {
                    VersionHistoryView()
                } label: {
                    LabeledContent("版本", value: version)
                }
            }

            Section {
                Text("一款原创的 iOS 任务管理工具，支持智能清单、自然语义创建、提醒、重复任务、周视图与系统双向同步。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .appPageBackground()
        .navigationTitle("关于")
        .navigationBarTitleDisplayMode(.inline)
    }
}
