import SwiftUI
import SwiftData
import PhotosUI
import UIKit

// MARK: - 全局快捷创建协调器

/// 所有页面（任务 / 周视图 / 日历 / 某个日期格子）共用的创建面板状态。
final class QuickCreateCoordinator: ObservableObject {
    /// 是否可见（驱动面板自己的淡出动画）
    @Published var isPresented = false
    /// 是否还挂在视图树上（动画跑完才卸载，避免 overlay transition 与键盘动画抢帧）
    @Published var isMounted = false
    @Published var date: Date? = nil
    /// 打开面板时的默认写入清单（用户在任务页选了某个「提醒事项」系统清单时带上）。
    @Published var externalList: ExternalCalendarOption? = nil
    /// 每次打开都换一个标识，强制面板用全新状态重建，杜绝上一次输入残留 / 重复创建。
    @Published var session = UUID()

    func present(date: Date? = nil, list: ExternalCalendarOption? = nil) {
        self.date = date
        self.externalList = list
        session = UUID()
        isMounted = true
        isPresented = true
    }

    func dismiss() {
        guard isPresented else { return }
        isPresented = false
        let token = session
        // 退场动画由面板自己按显式 `withAnimation` 跑（0.25s 整块落出屏幕），
        // 跑完再卸载。0.32s 卸载：动画已经结束，卸掉时屏幕上什么都看不见；
        // 留 70ms 余量是为了个别机型主线程抖动时也不会切在动画中间。
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.32) { [weak self] in
            guard let self, !self.isPresented, self.session == token else { return }
            self.isMounted = false
        }
    }
}

// MARK: - 键盘高度（只做一次偏移，避免与系统避让叠加）

final class KeyboardHeight: ObservableObject {
    /// 上一次键盘高度存在这里，下次打开面板时先按它站位（面板见面就能立刻起步，
    /// 不必等系统把最终高度报过来 —— 录屏里那 0.3 秒的空等就是等这个）。
    static let storageKey = "composer.lastKeyboardHeight"

    @Published private(set) var height: CGFloat = 0
    /// 键盘自己的动画时长与曲线：面板必须跟着它走，否则会出现「键盘已落位、面板还在飘」。
    @Published private(set) var animation: Animation = .easeInOut(duration: 0.25)
    /// 键盘是否已收起：避免 keyboardWillChangeFrame 在隐藏后仍带回旧高度。
    private var keyboardHidden = true

    /// 上一次真实出现过的键盘高度（200…520pt 之间才算数，异常值丢弃）。
    static var rememberedHeight: CGFloat {
        let value = UserDefaults.standard.double(forKey: storageKey)
        return (200...520).contains(value) ? CGFloat(value) : 0
    }

    /// 面板入场时用的估位高度。
    ///
    /// 第一次打开还不知道这台设备 / 这套输入法的键盘多高，按屏幕高度取一个接近的值
    /// （iPhone 竖屏中文键盘含候选栏大约占屏高 44%）。真实高度一到就纠正，并且记下来，
    /// 之后每次打开都是准的。
    static var estimatedHeight: CGFloat {
        let remembered = rememberedHeight
        if remembered > 0 { return remembered }
        let screen = UIScreen.main.bounds.height
        return min(max((screen * 0.44).rounded(), 260), 460)
    }

    init() {
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(update(_:)),
            name: UIResponder.keyboardWillShowNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(update(_:)),
            name: UIResponder.keyboardWillChangeFrameNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(update(_:)),
            name: UIResponder.keyboardWillHideNotification,
            object: nil
        )
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    @objc private func update(_ notification: Notification) {
        let name = notification.name
        let duration = notification.userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? Double
        let curve = notification.userInfo?[UIResponder.keyboardAnimationCurveUserInfoKey] as? Int
        if let duration, duration > 0 {
            animation = Self.animation(duration: duration, curve: curve ?? 7)
        }
        if name == UIResponder.keyboardWillHideNotification {
            keyboardHidden = true
            // 同步归零：之前用 DispatchQueue.main.async 延迟赋值，键盘已经收起但
            // height 还是旧值，面板会悬在原处好几秒（录屏 6.5s~8.5s 的卡顿）。
            height = 0
            return
        }
        if name == UIResponder.keyboardWillShowNotification { keyboardHidden = false }
        guard !keyboardHidden,
              let frame = notification.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect
        else { return }
        let overlap = frame.intersection(UIScreen.main.bounds)
        let value = (overlap.isNull || overlap.isEmpty) ? 0 : overlap.height
        // 键盘高度也会变（切输入法、外接键盘、分屏）：只记 200…520 这个正常区间，
        // 中间那些候选栏 / 工具栏的临时小高度不写，免得下次拿它站位把面板摆歪。
        if (200...520).contains(value) {
            UserDefaults.standard.set(Double(value), forKey: Self.storageKey)
        }
        // 通知本来就在主线程，直接同步赋值；动画曲线由上面的 animation 与键盘保持一致。
        height = min(max(value, 0), 480)
    }

    /// 系统键盘的曲线 7 是私有的「键盘缓动」：起步快、收尾慢，接近 easeOut。
    /// 以前把它映射成 easeInOut，面板前半程慢吞吞、后半程才追上来，观感就是
    /// 「面板比键盘慢半拍」。这里按 easeOut 走，面板才和键盘同步起落。
    private static func animation(duration: Double, curve: Int) -> Animation {
        let safeDuration = min(max(duration, 0.08), 0.6)
        switch UIView.AnimationCurve(rawValue: curve) {
        case .easeIn: return .easeIn(duration: safeDuration)
        case .easeOut: return .easeOut(duration: safeDuration)
        case .linear: return .linear(duration: safeDuration)
        default: return .easeOut(duration: safeDuration)
        }
    }
}

// MARK: - 全局创建面板容器

/// 面板底部两角往键盘里补的高度 = 系统键盘顶部圆角半径。
///
/// 按录屏逐像素量出来的：iOS 26 键盘顶部圆角半径约 30pt（屏幕边缘处的黑色缺口
/// 一直延伸到面板下沿之下约 24pt 才收口）。取 36 留余量，多一点只是面板色压在
/// 键盘自己身上，看不出来；少一点就会重新露出黑边。
/// 这是**设备常量**，跟键盘高度无关 —— 以前按 `min(keyboard.height, 34)` 算，
/// 键盘还没升起的那几帧里它是 0，补片等于没画。
private let composerCornerSkirt: CGFloat = 36

/// 面板底下再往下铺多长的一段同色。
///
/// 这一段是**看不见**的：它整个躲在键盘后面（键盘是独立窗口，永远压在本 App 之上）。
/// 存在的意义是两个：
/// 1. 键盘顶部左右两个圆角外侧的缺口，会被这块面板色填满 —— 以前只在面板自己身上补
///    那么一小块，尺寸一不对就露黑边；
/// 2. 面板比键盘先到位的那几帧，中间不会出现一条突兀的黑缝，看起来就是面板托着键盘。
private let composerBottomFiller: CGFloat = 520

/// 覆盖整个界面：遮罩 + 贴着键盘的底部面板；点击遮罩退出。
struct QuickCreatePanel: View {
    @EnvironmentObject private var quickCreate: QuickCreateCoordinator
    @StateObject private var keyboard = KeyboardHeight()

    /// 面板**唯一**的垂直位移真值。
    ///
    /// 这里刻意不用「从 `isPresented` / `keyboard.height` 现算出来的 offset + `.animation(value:)`」：
    /// 那样写有两个致命点 ——
    /// 1. 退场目标里带着 `panelHeight`，而面板高度是量出来的，测量值只要在退场过程里抖一次，
    ///    `offset` 就变一次，`.animation(value:)` 就会把动画**从当前位置重新起跑**，
    ///    表现就是面板不是「落下去」，而是以很慢的速度一路往下爬，还没爬出屏幕就被卸载一刀切掉；
    /// 2. 退场那一帧键盘高度同时归零，同一条曲线被两个变化源抢，谁也没跑完整。
    ///
    /// 现在只有一个 `@State`，只被**三**个地方显式写入，且每一处都是「一次写到终点」：
    /// - 入场：点击的那一刻就朝着「已知 / 估算的键盘高度」抬上去（不等系统报高度）；
    /// - 键盘高度真变了（切输入法 / 外接键盘）：做一次短修正；
    /// - 关闭时：一条 `withAnimation` 直接写到屏幕外。
    /// 其它任何重绘都不会再改写它，所以动画不会被打断，也不会被重复起跑。
    ///
    /// 初值必须是**屏幕外**：以前是 60（还在屏幕里），挂载后的第一帧会在底部露出半块面板，
    /// 紧接着又跳回屏幕外重新升一次 —— 那一帧就是弹入时「跳一下」的来源。
    ///
    /// 取 460 而不是「屏高 + 120」：面板最高也就 300 出头（三行标题 + 描述 + 图片 + 工具条），
    /// 460 一定在屏幕外；同时起跑距离不至于太长，动画前半程不会被压得太急。
    @State private var offsetY: CGFloat = 460
    /// 面板是否还「在位」：只用来决定方向键与遮罩，不参与位移计算。
    @State private var visible = false
    /// 遮罩浓度：和位移分开成两条独立曲线，短一点、先淡完。
    @State private var maskOpacity: Double = 0
    /// 面板自身高度（不含底部圆角补片）：退场时按它把面板整块推出屏幕。
    @State private var panelHeight: CGFloat = 0
    /// 面板当前对齐到的键盘高度（含估算值）。
    @State private var restingHeight: CGFloat = 0
    /// 已经为哪一次打开震过：onAppear 与 onChange 都可能触发，保证一次打开只震一下。
    @State private var hapticSession: UUID?

    var body: some View {
        ZStack(alignment: .bottom) {
            // 遮罩固定不动，不随面板位移。
            Color.black.opacity(maskOpacity)
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture { close() }

            // 面板做成整幅宽、顶部圆角、下沿直接落在键盘上（参考滴答清单的快捷窗口），
            // 所以这里不再留左右 / 底部边距。
            QuickTaskComposer(
                initialDate: quickCreate.date,
                preferredList: quickCreate.externalList,
                keyboard: keyboard
            ) { close() }
                .id(quickCreate.session)
                .background {
                    // 量一次面板高度，退场按它算「刚好走出屏幕」的距离。
                    GeometryReader { proxy in
                        Color.clear
                            .onAppear { panelHeight = proxy.size.height }
                            .onChange(of: proxy.size.height) { panelHeight = $0 }
                    }
                }
                .offset(y: offsetY)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        // overlay 完全忽略键盘安全区：键盘避让只由上面的 keyboard.height 做一次，
        // 否则系统会再抬一次，把面板推到屏幕顶部 / 关不掉。
        .ignoresSafeArea(.all)
        .allowsHitTesting(quickCreate.isPresented && visible)
        .onAppear {
            visible = true
            withAnimation(.easeOut(duration: 0.18)) { maskOpacity = 0.45 }
            // 轻震挪到入场之后：UIImpactFeedbackGenerator 第一次 prepare 要叫起 Taptic 引擎，
            // 和面板挂载、键盘升起挤在同一帧，正好把前几帧吃掉（录屏里开场有三帧是静止的）。
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.24) { fireOpenHaptic() }

            // 入场只做**一次**位移，而且从「点击的这一刻」就开始 ——
            // 目标高度先用上一回记住的键盘高度（第一次打开用估算值）。
            //
            // 以前这里等 `keyboard.height`：可键盘升起时会先报一个只有候选栏那么高的
            // 临时值，面板被它拽下去一截、等最终高度到了再抬一次，两段错开半拍，
            // 观感就是「点了 + 之后空一下，面板才追上来」。现在不等，直接起步。
            let target = keyboard.height > 0 ? keyboard.height : KeyboardHeight.estimatedHeight
            restingHeight = target
            // 隔一个 runloop 再改 offset：onAppear 里直接改，有时会被当成「初始布局」
            // 而整段吞掉动画（面板一下子出现在终点，没有升起的过程）。
            // 下一拍面板已经按 460 这个屏幕外位置排好版，动画一定从屏幕外起跑。
            DispatchQueue.main.async {
                guard visible else { return }
                // 0.25s：与键盘自己的时长一致，面板与键盘同步起落。
                //
                // 面板的大部分行程都在键盘背后（它比键盘高），可见部分集中在最后一段；
                // 用和键盘一样的时长 + easeOut 曲线，面板下沿才能贴着键盘上沿一起走，
                // 避免「面板先落位 / 慢半拍」那种速度对不上的观感。
                withAnimation(.easeOut(duration: 0.25)) { offsetY = -target }
            }

            // 兜底：外接硬件键盘、或者键盘因为别的原因始终不出现时，
            // 面板不能一直挂在屏幕外 —— 贴底入场。
            // 给到 1 秒：第三方输入法报高度有时会晚一点，太早兜底会先掉下去再抬上来。
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                guard visible, keyboard.height <= 0, restingHeight > 0 else { return }
                restingHeight = 0
                withAnimation(.easeOut(duration: 0.26)) { offsetY = 0 }
            }
        }
        .onChange(of: keyboard.height) { height in
            // 只有在位时才跟随键盘；退场途中的键盘归零绝不能把面板再拉回来。
            guard visible else { return }
            let raw = max(height, 0)
            // 40pt 这种是候选栏 / 输入法工具栏的「临时高度」，不是键盘到位。
            // 跟着它走就是先掉一截、再等最终高度抬回来 —— 那正是一开一合里的「两拍」。
            // 干脆当它没发生：面板留在原地，等真正的最终高度。
            let value = (raw > 0 && raw < 140) ? restingHeight : raw
            // 真的变了才动（6pt 以内只当抖动），并且一次写到位、只做一次短修正，
            // 不再从屏幕外重新跑一遍整段入场。
            guard value == 0 || abs(value - restingHeight) >= 6 else { return }
            restingHeight = value
            withAnimation(.easeOut(duration: 0.25)) { offsetY = -value }
        }
    }

    /// 关闭：收键盘 + 面板整块往下落 → 通知协调器安排卸载。
    ///
    /// 位移目标一次性算好写进 `offsetY`：`panelHeight + 56` 保证面板完全离开屏幕，
    /// 不再依赖键盘高度，键盘先落还是后落都不影响这一条曲线。
    private func close() {
        guard visible else { return }
        // 先落「不在位」：紧接着收键盘会让 keyboard.height 归零，
        // 那一下如果还被当成「跟随键盘」，就会和退场曲线抢同一个位移值。
        visible = false
        UIApplication.shared.sendAction(
            #selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil
        )
        // 和键盘收起用同一条曲线：两边同时开始、同时落位，
        // 否则键盘已经下去了面板还在飘（或反过来）。
        //
        // 这里**不再**跟随 `keyboard.animation`：那个时长是从系统键盘通知里读来的，
        // 第三方输入法（录屏里是搜狗）收起时报的时长比实际长得多，
        // 于是键盘早就没影了，面板还在半空慢慢往下滑 —— 就是用户说的「弹出有延迟」。
        // 固定 0.25s（与键盘收起时长一致）：面板和键盘同时落位，谁也不会留在屏幕上。
        withAnimation(.easeIn(duration: 0.25)) {
            // 多推一个补片的高度：面板下沿还有 36pt 的圆角补片，不加就会留下一个角。
            offsetY = max(panelHeight, 120) + composerCornerSkirt + 56
        }
        withAnimation(.easeOut(duration: 0.18)) { maskOpacity = 0 }
        quickCreate.dismiss()
    }

    /// 面板弹出时给一次轻震，和面板滑入同帧发生。
    private func fireOpenHaptic() {
        guard hapticSession != quickCreate.session else { return }
        hapticSession = quickCreate.session
        SoundLibrary.impact(.soft)
    }
}

// MARK: - 右下角固定创建按钮

/// 只负责触发全局创建面板，面板本身由 RootView 统一承载，避免键盘布局被重复偏移。
struct QuickTaskLauncher: View {
    @EnvironmentObject private var quickCreate: QuickCreateCoordinator
    @Environment(\.colorScheme) private var colorScheme
    /// 和日历里「今天」那个空心环用同一套配色：全局只有一个强调色，不用两处各调。
    @AppStorage(CalendarTodayPalette.storageKey) private var todayPaletteRaw = CalendarTodayPalette.lilac.rawValue

    let initialDate: Date?
    /// 正在看的系统清单：打开面板时把「写入位置」默认指到它，建完就落在这个清单里。
    var initialList: ExternalCalendarOption? = nil

    private var tint: Color {
        let palette = CalendarTodayPalette(rawValue: todayPaletteRaw) ?? .lilac
        // 圆钮是实心的，用「今日数字」那一档（比环深一档），白色加号才压得住。
        return palette.text(for: colorScheme)
    }

    var body: some View {
        Button {
            quickCreate.present(date: initialDate, list: initialList)
        } label: {
            Image(systemName: "plus")
                .font(.title2.weight(.semibold))
                .foregroundStyle(.white)
                .frame(width: 54, height: 54)
                .background(tint, in: Circle())
                .shadow(color: tint.opacity(0.30), radius: 8, y: 4)
        }
        .buttonStyle(.plain)
        .padding(.trailing, 16)
        .padding(.bottom, 14)
        .accessibilityLabel("新建任务")
    }
}

// MARK: - 快捷创建面板

/// 大标题（自然语言日期高亮）+ 描述 + 一行工具条，整幅贴在键盘上方。
struct QuickTaskComposer: View {
    @Environment(\.modelContext) private var context
    @EnvironmentObject private var notificationService: NotificationService
    @EnvironmentObject private var syncService: SyncService

    @Query(sort: \TaskList.sortOrder) private var localLists: [TaskList]
    @Query(sort: \Tag.name) private var allTags: [Tag]

    let initialDate: Date?
    /// 从任务页某个系统清单点「+」进来时，新任务默认写回这个清单。
    var preferredList: ExternalCalendarOption? = nil
    /// 由外层面板持有：日期面板弹出时冻结面板位置，避免键盘收起把面板一起甩下去。
    @ObservedObject var keyboard: KeyboardHeight
    let onDismiss: () -> Void

    /// 用户在日期面板里的选择，优先级高于文本解析与格子带入的日期。
    private enum DateChoice: Equatable {
        case auto
        case picked(Date)
        case cleared
    }

    /// 用户在「更多 → 重复」里手动选择的重复方式；`.auto` 表示跟随文本解析。
    private enum RepeatOption: Hashable {
        case auto
        case none
        case daily
        case workdays
        case weekly
        case monthly
        case yearly
    }

    /// 值类型的重复规则：文本解析出的模型对象不直接落库，创建时再生成一条新记录。
    private struct RepeatSpec: Equatable {
        var frequency: RecurrenceFrequency
        var interval: Int = 1
        var weekdays: [Int] = []
        var dayOfMonth: Int = 1
    }

    @State private var input = ""
    @State private var note = ""
    @State private var target: ExternalTarget = .reminder
    @State private var selectedListTitle = "FlowTask"
    @State private var priority: Priority = .none
    @State private var isFlagged = false
    @State private var isUrgent = false
    @State private var showingDateSheet = false
    @State private var dateChoice: DateChoice = .auto
    @State private var repeatOption: RepeatOption = .auto
    @State private var selectedTagNames: Set<String> = []
    @State private var selectedPhotos: [PhotosPickerItem] = []
    @State private var images: [Data] = []
    @State private var listOptions: [ExternalCalendarOption] = []
    @State private var isCreating = false
    @State private var submitted = false
    /// 解析结果缓存：中文输入法每输入一个字符都会触发 body 重绘，
    /// 若每次都跑整套正则 + NSDataDetector 会明显掉帧。
    @State private var parsedResult = ParsedTask(
        title: "新任务",
        dueDate: nil,
        hasExplicitDate: false,
        priority: .none,
        tags: [],
        recurrence: nil,
        reminderEnabled: false,
        reminderMinutesBefore: 0,
        isUrgent: false,
        dateTokens: []
    )
    @State private var titleFocused = false

    private var parsed: ParsedTask { parsedResult }

    /// 文本里解析出的标签 + 手动勾选的标签。
    private var activeTags: [String] {
        var names = selectedTagNames
        parsed.tags.forEach { names.insert($0) }
        return names.sorted()
    }

    /// 「更多 → 标签」里列出的标签就是 iOS 提醒事项里的标签：
    /// 系统里已有的 `#标签` 扫出来直接用；系统里还没有任何标签（或未授权）时
    /// 退回本地任务用过的标签，菜单不至于空着。已选中的、正文里打了 `#` 的也列出来，
    /// 这样勾选状态看得见。
    private var tagOptions: [String] {
        var names = Set(syncService.reminderTags)
        if names.isEmpty {
            allTags.forEach { names.insert($0.name) }
        }
        selectedTagNames.forEach { names.insert($0) }
        parsed.tags.forEach { names.insert($0) }
        return names.sorted()
    }

    /// 只来自文本 / 日期面板的日期，不带重复的兜底。
    private var rawDate: Date? {
        switch dateChoice {
        case .cleared:
            return nil
        case .picked(let date):
            return date
        case .auto:
            return parsed.hasExplicitDate ? parsed.dueDate : initialDate
        }
    }

    /// 文本解析的「锚定日」：只写钟点（「晚上9点」）时，这一刻应该落在哪一天。
    ///
    /// 从日历 12.16 点进来创建，就是 12.16 —— 以前这里没传锚定日，解析器一律按今天算，
    /// 于是「12.16 + 晚上9点」被记成了今天 21:00。
    /// 用户自己把日期清掉了，就不再锚定（回到「今天」的语义）。
    private var anchorDate: Date? {
        switch dateChoice {
        case .picked(let date):
            return date
        case .cleared:
            return nil
        case .auto:
            return initialDate
        }
    }

    private var effectiveRepeat: RepeatSpec? {
        switch repeatOption {
        case .auto:
            guard let rule = parsed.recurrence else { return nil }
            return RepeatSpec(
                frequency: rule.frequency,
                interval: rule.interval,
                weekdays: rule.weekdays,
                dayOfMonth: rule.dayOfMonth
            )
        case .none:
            return nil
        case .daily:
            return RepeatSpec(frequency: .daily)
        case .workdays:
            return RepeatSpec(frequency: .weekly, weekdays: [2, 3, 4, 5, 6])
        case .weekly:
            let base = rawDate ?? Date()
            return RepeatSpec(
                frequency: .weekly,
                weekdays: [Calendar.current.component(.weekday, from: base)]
            )
        case .monthly:
            let base = rawDate ?? Date()
            return RepeatSpec(
                frequency: .monthly,
                dayOfMonth: Calendar.current.component(.day, from: base)
            )
        case .yearly:
            return RepeatSpec(frequency: .yearly)
        }
    }

    /// 只写了「每天」没写时间时，从下一个 9:00 起算，任务才有日期可以往下滚。
    private var repeatStart: Date {
        let calendar = Calendar.current
        let today = calendar.date(bySettingHour: 9, minute: 0, second: 0, of: Date()) ?? Date()
        return today > Date() ? today : (calendar.date(byAdding: .day, value: 1, to: today) ?? today)
    }

    private var effectiveDate: Date? {
        if let rawDate { return rawDate }
        return effectiveRepeat == nil ? nil : repeatStart
    }

    /// 工具条上的日期摘要，放在日期图标右边。
    ///
    /// 这里刻意不用 `friendlyDescription`（「2027年2月15日, 09:00」）：工具条要和五个图标
    /// 挤在同一行，中文长日期会把整行顶爆、末尾被省略号截掉。参考做法是——
    /// 今天 / 明天 / 后天用中文词，当年写成「2/15 09:00」，跨年才带上年份「2027/2/15 09:00」。
    private var dateChipLabel: String? {
        guard let date = effectiveDate else {
            return effectiveRepeat.map { repeatLabel($0) }
        }
        let calendar = Calendar.current
        // 没填时间点时时间是 0 点整，这种情况只显示日期，不要硬凑一个「00:00」。
        let time = date.isDateOnly ? "" : " \(date.shortTime)"
        if let spec = effectiveRepeat {
            return "\(repeatLabel(spec))\(time)"
        }

        let startOfToday = calendar.startOfDay(for: Date())
        let startOfTarget = calendar.startOfDay(for: date)
        let dayDelta = calendar.dateComponents([.day], from: startOfToday, to: startOfTarget).day ?? 0
        switch dayDelta {
        case 0: return "今天\(time)"
        case 1: return "明天\(time)"
        case 2: return "后天\(time)"
        default: break
        }

        let components = calendar.dateComponents([.year, .month, .day], from: date)
        let month = components.month ?? 1
        let day = components.day ?? 1
        if components.year == calendar.component(.year, from: Date()) {
            return "\(month)/\(day)\(time)"
        }
        return "\(components.year ?? 0)/\(month)/\(day)\(time)"
    }

    private func repeatLabel(_ spec: RepeatSpec) -> String {
        switch spec.frequency {
        case .daily:
            return spec.interval > 1 ? "每\(spec.interval)天" : "每天"
        case .weekly:
            let days = spec.weekdays.sorted()
            if days == [2, 3, 4, 5, 6] { return "工作日" }
            if days.isEmpty { return "每周" }
            return "每周" + days.map(weekdaySymbol).joined()
        case .monthly:
            return "每月\(spec.dayOfMonth)日"
        case .yearly:
            return "每年"
        }
    }

    private func weekdaySymbol(_ day: Int) -> String {
        let symbols = ["日", "一", "二", "三", "四", "五", "六"]
        return symbols[min(max(day - 1, 0), 6)]
    }

    private var canCreate: Bool {
        !input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || effectiveDate != nil
    }

    /// 清单列表只在出现 / 切换目标时读一次，避免每次重绘都查询 EventKit 造成点击延迟。
    private func refreshListOptions() {
        let options = syncService.availableLists(for: target)
        listOptions = options.isEmpty
            ? [ExternalCalendarOption(title: "FlowTask", colorHex: "#4F8DF7")]
            : options
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ComposerTitleField(
                text: $input,
                tokens: parsed.dateTokens,
                isFocused: $titleFocused,
                onSubmit: { create() }
            )
            .frame(maxWidth: .infinity, alignment: .leading)

            TextField(
                "",
                text: $note,
                prompt: Text("描述").foregroundColor(Color(uiColor: .tertiaryLabel)),
                axis: .vertical
            )
            .font(.system(size: 15))
            .foregroundStyle(.primary)
            .tint(Color.accentColor)
            .lineLimit(1...3)
            .textFieldStyle(.plain)
            .padding(.top, 6)

            if !images.isEmpty {
                imageRow
                    .padding(.top, 10)
            }

            toolbar
                .padding(.top, 20)
        }
        .padding(.horizontal, 20)
        .padding(.top, 14)
        .padding(.bottom, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .clipShape(ComposerPanelShape())
        .background(ComposerPanelShape().fill(panelColor))
        // 底部两角补片：面板压在键盘上，而键盘顶部两角是半径约 30pt 的圆弧；
        // 弧线**外侧**那一条（宽约 4pt、高约 24pt）是系统键盘窗透出来的黑色，
        // 不填掉就是「左下角/右下角跟键盘配合不行」。
        //
        // 相对上一版改了三处，都是照着录屏逐像素量出来的：
        // 1) 从 `.background` 挪到 `.overlay` —— 放在 background 里时，
        //    实测角上一个面板色像素都没画出来（y 1728~1792、x 0~12 全是 #101010）；
        // 2) 尺寸不再取 `min(keyboard.height, 34)`：键盘高度还没到位时它是 0，
        //    补片会被 `if skirtHeight > 1` 直接跳过。而圆角半径跟键盘高度无关，是设备固定值；
        // 3) 去掉 `.animation(value: keyboard.height)`：尺寸固定就不需要随键盘长出来，
        //    那一下「角上先冒出一块方块」也就没有了。
        .overlay(alignment: .bottom) {
            HStack(spacing: 0) {
                ComposerCornerFillet(leading: true).fill(panelColor)
                    .frame(width: cornerSkirt, height: cornerSkirt)
                Spacer(minLength: 0)
                ComposerCornerFillet(leading: false).fill(panelColor)
                    .frame(width: cornerSkirt, height: cornerSkirt)
            }
            .frame(height: cornerSkirt)
            .offset(y: cornerSkirt)
            .allowsHitTesting(false)
        }
        // 面板底下那段「尾巴」：填键盘圆角缺口、盖住面板与键盘之间的临时缝。
        // 不参与布局（overlay），位移仍只由外层面板的 offsetY 决定。
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(panelColor)
                .frame(height: composerBottomFiller)
                .offset(y: composerBottomFiller)
                .allowsHitTesting(false)
        }
        .onAppear {
            parsedResult = NaturalLanguageParser.parse(input, anchor: anchorDate)
            // 面板滑入和键盘起落必须同帧开始：以前这里延迟 0.06s 才聚焦，
            // 面板先自己滑完一截、键盘才开始升，观感上就是面板比键盘慢半拍。
            // 改成下一个 runloop 立刻聚焦，两段动画同步跑、同步落位。
            DispatchQueue.main.async { titleFocused = true }
            // EventKit 权限 / 清单枚举挪到入场动画**结束之后**（键盘那条曲线是 0.25s）。
            //
            // 以前是 0.12s —— 正好落在面板+键盘抬升的中段。`refreshPermissions()` 和
            // `refreshListOptions()` 都要同步走一遍 EventKit，主线程被占住几十毫秒，
            // 动画那几帧就掉了，观感是「弹到一半卡一下」。挪到 0.55s 后动画已经落位，
            // 这点耗时用户看不见。
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.55) {
                syncService.refreshPermissions()
                target = .reminder
                refreshListOptions()
                // 从某个系统清单点「+」进来的，默认就写回那个清单（按标识精确找，
                // 同名清单不会串）；否则还是走系统默认清单。
                selectedListTitle = preferredListOption?.title
                    ?? syncService.defaultListTitle(for: .reminder)
                    ?? listOptions.first?.title
                    ?? "FlowTask"
                // 顺便把系统「提醒事项」里的 #标签 收一份，供「更多 → 标签」使用。
                syncService.refreshReminderTagsIfNeeded()
            }
        }
        .onChange(of: target) { newTarget in
            refreshListOptions()
            if !listOptions.contains(where: { $0.title == selectedListTitle }) {
                selectedListTitle = syncService.defaultListTitle(for: newTarget)
                    ?? listOptions.first?.title
                    ?? "FlowTask"
            }
        }
        .onChange(of: input) { newValue in
            // 某些输入法在组字确认后仍可能塞进换行，统一当作「创建」处理。
            if newValue.contains("\n") {
                let cleaned = newValue.replacingOccurrences(of: "\n", with: "")
                input = cleaned
                parsedResult = NaturalLanguageParser.parse(cleaned, anchor: anchorDate)
                create()
                return
            }
            parsedResult = NaturalLanguageParser.parse(newValue, anchor: anchorDate)
            // 句子里重新写了时间，就以文本为准，撤掉日期面板里的手动选择。
            if parsedResult.hasExplicitDate { dateChoice = .auto }
        }
        .onChange(of: selectedPhotos) { newItems in
            guard !newItems.isEmpty else { return }
            Task {
                for item in newItems {
                    if let data = try? await item.loadTransferable(type: Data.self),
                       !images.contains(data) {
                        // 压缩后再入库：原图（可能几 MB）会让创建时的本地保存卡住数秒。
                        images.append(ImageCompressor.compress(data))
                    }
                }
                selectedPhotos = []
                // 相册面板会收起键盘，回来后把焦点还给标题，面板重新贴回键盘。
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { titleFocused = true }
            }
        }
        .onChange(of: showingDateSheet) { isShowing in
            guard !isShowing else { return }
            // 收起日期面板后把焦点还给标题：键盘升起时面板自然贴回去。
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { titleFocused = true }
        }
        .sheet(isPresented: $showingDateSheet) {
            ComposerDateSheet(initial: effectiveDate ?? Date()) { picked in
                if let picked {
                    dateChoice = .picked(picked)
                } else {
                    dateChoice = .cleared
                }
            }
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
    }

    // MARK: - 外观

    /// 底部两角往键盘里补的圆角大小。
    ///
    /// 系统键盘（iOS 26）顶部圆角实测半径约 30pt：按录屏逐像素量，黑色缺口在屏幕边缘处
    /// 一直延伸到面板下沿之下约 24pt 处才收口，反推半径 ≈ 30~34。这里取 36 留一点余量，
    /// 多出来的部分是面板色压在键盘自己身上，看不出来；不够则会重新露出黑边。
    /// 注意这是**设备常量**，不能跟着 `keyboard.height` 变 —— 以前那样写在键盘还没升起来
    /// 的那几帧里它就是 0，补片等于没画。
    private var cornerSkirt: CGFloat { composerCornerSkirt }

    /// 面板底色：跟着页面底色走，比页面亮 12 —— 页面是 #191919 时面板是 #252525，
    /// 和键盘叠在一起时既有层次又不会突然跳出一块纯黑的板子。
    private var panelColor: Color {
        Color(uiColor: UIColor { trait in
            trait.userInterfaceStyle == .dark
                ? UIColor(AppBackground.current.elevated)
                : .systemBackground
        })
    }

    private func iconColor(active: Bool, tint: Color = .accentColor) -> Color {
        active ? tint : Color(uiColor: .secondaryLabel)
    }

    /// 工具条所有图标共用的槽位宽度：间距 = 槽位 + HStack spacing，才能保证每个图标一样宽。
    private var toolbarSlot: CGFloat { 26 }

    /// SF Symbols 各图标的天然尺寸差别很大：同样用 19pt 渲染，bolt 是 13.3×21 的细高条，
    /// list.bullet 只有 13.7 高，photo 却有 22 宽，省略号更是只有 3.7 高——排在一起就是
    /// 「一大一小」「间距忽宽忽窄」。这里按各符号的包围盒反推字号，把最大边长统一到 20pt 上下。
    private func glyphSize(for name: String) -> CGFloat {
        switch name {
        case "calendar": return 20
        case "list.bullet": return 20.5
        case "photo": return 17.5          // 本身就是实心方框，天然偏重，缩小一点才不压过别人
        case "flag", "flag.fill": return 20
        case "bolt", "bolt.fill": return 18
        case "ellipsis": return 21
        default: return 19.5
        }
    }

    private func toolbarIcon(_ name: String, active: Bool = false, tint: Color = .accentColor) -> some View {
        Image(systemName: name)
            .font(.system(size: glyphSize(for: name), weight: .regular))
            .foregroundStyle(iconColor(active: active, tint: tint))
            .frame(width: toolbarSlot, height: 34)
            .contentShape(Rectangle())
    }

    // MARK: - 工具条

    private var toolbar: some View {
        HStack(spacing: 13) {
            dateButton
            listMenu
            photoPicker
            priorityMenu
            urgentButton
            moreMenu
            Spacer(minLength: 4)
            submitButton
        }
        .frame(height: 40)
    }

    private var dateButton: some View {
        Button {
            // 日期面板弹出时系统会收起键盘：面板会先落到屏幕底部，被 sheet 完全挡住，
            // 收起 sheet 后焦点回来自动升回去。不再「冻结高度」——
            // 冻结一旦漏掉一次解除，面板就再也跟不上键盘，只能被硬切掉。
            titleFocused = false
            showingDateSheet = true
        } label: {
            HStack(spacing: 7) {
                Image(systemName: "calendar")
                    .font(.system(size: glyphSize(for: "calendar"), weight: .regular))
                    // 没设日期时和别的未激活图标一样置灰，一眼能看出「日期是空的」。
                    .foregroundStyle(dateChipLabel == nil ? Color(uiColor: .secondaryLabel) : Color.accentColor)
                    // 和其它图标同一个槽位：以前这里用 minWidth 30，把「日历 → 清单」那一段
                    // 撑得比别处宽了 5pt，整行看起来就不匀。
                    .frame(width: toolbarSlot, height: 34)
                // 没日期时不占位写「日期」两个字，只留图标，工具条更干净。
                if let label = dateChipLabel {
                    Text(label)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                        .lineLimit(1)
                        .minimumScaleFactor(0.55)
                        .allowsTightening(true)
                }
            }
            .frame(minHeight: 34, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(dateChipLabel.map { "日期 \($0)" } ?? "选择日期")
    }

    /// 当前清单在系统「提醒事项」里的颜色；没选到就退回默认蓝。
    private var selectedListColor: Color {
        let hex = listOptions.first { $0.title == selectedListTitle }?.colorHex
        return Color(hex: hex ?? "#4F8DF7")
    }

    /// 从任务页某个系统清单点「+」进来时，那个清单在 `listOptions` 里的对应项。
    ///
    /// 按 `calendarIdentifier` 找（同名清单只差标识），找不到再退回名字；
    /// 都不在（比如清单刚被删）就返回 nil，让下面的默认清单兜底。
    private var preferredListOption: ExternalCalendarOption? {
        guard let wanted = preferredList else { return nil }
        if let identifier = wanted.identifier {
            return listOptions.first { $0.identifier == identifier }
        }
        return listOptions.first { $0.title == wanted.title }
    }

    /// 清单图标直接放在工具条上：点开就是系统「提醒事项」里的全部清单，
    /// 每一项前面带该清单在系统里的颜色圆点，选中的一项变成同色对勾。
    private var listMenu: some View {
        Menu {
            if listOptions.isEmpty {
                Text("没有可用的提醒事项清单")
            } else {
                ForEach(listOptions) { option in
                    Button {
                        selectedListTitle = option.title
                    } label: {
                        Label {
                            Text(option.title)
                        } icon: {
                            if option.title == selectedListTitle {
                                tintedSymbol("checkmark.circle.fill", color: UIColor(hex: option.colorHex))
                            } else {
                                tintedSymbol("circle.fill", color: UIColor(hex: option.colorHex))
                            }
                        }
                    }
                }
            }
        } label: {
            toolbarIcon("list.bullet", active: true, tint: selectedListColor)
        }
        .accessibilityLabel("清单：\(selectedListTitle)")
    }

    private var priorityMenu: some View {
        Menu {
            ForEach([Priority.high, .medium, .low, .none]) { level in
                Button {
                    priority = level
                } label: {
                    Label {
                        Text(priorityTitle(level))
                    } icon: {
                        tintedSymbol("flag.fill", color: priorityUIColor(level))
                    }
                }
            }
        } label: {
            toolbarIcon(
                priority == .none ? "flag" : "flag.fill",
                active: priority != .none,
                tint: priorityColor(priority)
            )
        }
        .accessibilityLabel("优先级")
    }

    private var urgentButton: some View {
        Button {
            isUrgent.toggle()
        } label: {
            toolbarIcon(
                isUrgent ? "bolt.fill" : "bolt",
                active: isUrgent,
                tint: Color(uiColor: .systemRed)
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isUrgent ? "取消紧急" : "标记为紧急")
    }

    private var photoPicker: some View {
        PhotosPicker(selection: $selectedPhotos, maxSelectionCount: 6, matching: .images) {
            toolbarIcon("photo", active: !images.isEmpty)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("添加图片")
    }

    private var moreMenu: some View {
        Menu {
            // 标签直接对齐 iOS「提醒事项」：菜单里列出的就是系统里的 #标签，
            // 选中后创建任务时写进备注（`#标签`），在提醒事项里就是同一个原生标签。
            Menu {
                if tagOptions.isEmpty {
                    Text("提醒事项里还没有标签")
                } else {
                    ForEach(tagOptions, id: \.self) { name in
                        Button {
                            toggleTag(name)
                        } label: {
                            Label {
                                Text(name)
                            } icon: {
                                if selectedTagNames.contains(name) {
                                    tintedSymbol("tag.fill", color: UIColor.systemBlue)
                                } else {
                                    tintedSymbol("tag", color: UIColor.systemGray)
                                }
                            }
                        }
                    }
                }
            } label: {
                Label("标签", systemImage: "tag")
            }

            Menu {
                Picker("重复", selection: $repeatOption) {
                    Text("跟随文字").tag(RepeatOption.auto)
                    Text("不重复").tag(RepeatOption.none)
                    Text("每天").tag(RepeatOption.daily)
                    Text("工作日").tag(RepeatOption.workdays)
                    Text("每周").tag(RepeatOption.weekly)
                    Text("每月").tag(RepeatOption.monthly)
                    Text("每年").tag(RepeatOption.yearly)
                }
            } label: {
                Label("重复", systemImage: "repeat")
            }

            Button {
                isFlagged.toggle()
            } label: {
                Label(isFlagged ? "取消星标" : "星标", systemImage: isFlagged ? "star.fill" : "star")
            }

            Divider()

            Picker("写入", selection: $target) {
                ForEach(ExternalTarget.allCases, id: \.self) { item in
                    Text(item.label).tag(item)
                }
            }

            Divider()

            Button(role: .destructive) {
                dateChoice = .cleared
            } label: {
                Label("清除日期", systemImage: "calendar.badge.minus")
            }
        } label: {
            toolbarIcon("ellipsis")
        }
        .accessibilityLabel("更多选项")
    }

    private var submitButton: some View {
        Button {
            create()
        } label: {
            Image(systemName: submitted ? "checkmark" : "arrow.up")
                .font(.system(size: 16, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 32, height: 32)
                .background(
                    submitted
                        ? Color.green
                        : (canCreate ? Color.accentColor : Color(uiColor: .tertiarySystemFill)),
                    in: Circle()
                )
                .scaleEffect(submitted ? 1.12 : 1.0)
                .animation(.spring(response: 0.28, dampingFraction: 0.62), value: submitted)
        }
        .buttonStyle(ComposerSubmitStyle())
        .disabled(!canCreate || isCreating || submitted)
        .accessibilityLabel("创建任务")
    }

    // MARK: - 图片

    private var imageRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(images.indices, id: \.self) { index in
                    if let image = UIImage(data: images[index]) {
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFill()
                            .frame(width: 46, height: 46)
                            .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                            .overlay(alignment: .topTrailing) {
                                Button {
                                    images.remove(at: index)
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .font(.caption)
                                        .foregroundStyle(.white)
                                        .shadow(radius: 2)
                                }
                                .buttonStyle(.plain)
                            }
                    }
                }
            }
        }
        .frame(height: 48)
    }

    // MARK: - 菜单辅助

    private func priorityTitle(_ level: Priority) -> String {
        switch level {
        case .high: return "高优先级"
        case .medium: return "中优先级"
        case .low: return "低优先级"
        case .none: return "无优先级"
        }
    }

    private func priorityUIColor(_ level: Priority) -> UIColor {
        switch level {
        case .high: return .systemRed
        case .medium: return .systemOrange
        case .low: return .systemBlue
        case .none: return .systemGray
        }
    }

    private func priorityColor(_ level: Priority) -> Color {
        switch level {
        case .high: return Color(uiColor: .systemRed)
        case .medium: return .orange
        case .low: return .blue
        case .none: return .secondary
        }
    }

    /// 系统菜单里的图标默认会被统一染色，只有 alwaysOriginal 的位图才能保留彩色。
    private func tintedSymbol(_ name: String, color: UIColor) -> Image {
        guard let image = UIImage(systemName: name)?.withTintColor(color, renderingMode: .alwaysOriginal) else {
            return Image(systemName: name)
        }
        return Image(uiImage: image)
    }

    private func toggleTag(_ name: String) {
        if selectedTagNames.contains(name) {
            selectedTagNames.remove(name)
        } else {
            selectedTagNames.insert(name)
        }
    }

    // MARK: - 创建

    private func create() {
        // 防重入：连点、回车 + 按钮同时触发都只会创建一次。
        guard !isCreating, canCreate else { return }
        isCreating = true

        // 提交时重新解析一次，确保用的是输入框里的最新文本（回车与按钮并发也不怕）。
        let result = NaturalLanguageParser.parse(input, anchor: anchorDate)
        let cleanNote = note.trimmingCharacters(in: .whitespacesAndNewlines)
        let title: String
        if result.title == "新任务", effectiveDate != nil {
            title = "新任务"
        } else if result.title == "新任务" && !cleanNote.isEmpty {
            title = String(cleanNote.prefix(24))
        } else {
            title = result.title
        }

        let dueDate = effectiveDate
        let finalUrgent = result.isUrgent || isUrgent
        let finalPriority: Priority
        if result.priority != .none {
            finalPriority = result.priority
        } else if priority != .none {
            finalPriority = priority
        } else {
            finalPriority = finalUrgent ? .high : .none
        }
        let option = listOptions.first { $0.title == selectedListTitle }
        let listName = option?.title ?? "FlowTask"
        let colorHex = option?.colorHex ?? "#4F8DF7"

        // 这里只「造对象」，一律先不 insert：真正落库放到退场动画之后。
        // SwiftData 的 insert + save 是同步跑在主线程上的，和退场放在同一帧会把
        // 面板下落的那一帧一起吞掉 —— 录屏里表现就是「面板悬着不动，0.4 秒后被一刀切掉」。
        var resolvedList = localLists.first { $0.name == listName }
        var newList: TaskList?
        if resolvedList == nil {
            let created = TaskList(
                name: listName,
                colorHex: colorHex,
                icon: target == .calendar ? "calendar" : "list.bullet",
                sortOrder: 50
            )
            newList = created
            resolvedList = created
        }

        var resolvedTags: [Tag] = []
        var newTags: [Tag] = []
        for name in activeTags {
            if let existing = allTags.first(where: { $0.name == name }) {
                resolvedTags.append(existing)
            } else {
                let tag = Tag(name: name)
                newTags.append(tag)
                resolvedTags.append(tag)
            }
        }

        let noteForTask = title == cleanNote ? "" : cleanNote

        let recurrenceRule: RecurrenceRule?
        if let spec = effectiveRepeat {
            recurrenceRule = RecurrenceRule(
                frequency: spec.frequency,
                interval: spec.interval,
                weekdays: spec.weekdays,
                dayOfMonth: spec.dayOfMonth
            )
        } else {
            recurrenceRule = nil
        }

        let task = TaskItem(
            title: title,
            note: noteForTask,
            dueDate: dueDate,
            reminderEnabled: dueDate != nil,
            reminderMinutesBefore: result.reminderMinutesBefore,
            priority: finalPriority,
            tags: resolvedTags,
            list: resolvedList,
            recurrence: recurrenceRule,
            isFlagged: isFlagged,
            isUrgent: finalUrgent,
            needsExternalSync: true,
            sourceListName: listName,
            sourceColorHex: colorHex,
            sourceListIdentifier: option?.identifier,
            externalTarget: target,
            imageData: images
        )

        // 1) 先退场：收键盘 + 面板整块往下落，两件事在同一帧开始。
        //    点击后立刻有反馈，绝不出现「点了没反应 / 连点重复创建」。
        UIApplication.shared.sendAction(
            #selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil
        )
        titleFocused = false
        withAnimation(.easeOut(duration: 0.16)) { submitted = true }
        onDismiss()

        // 2) 落库推到 0.34s 之后：退场动画（0.26s）已经跑完、面板也已经卸载。
        //    以前放在 0.12s，正好落在动画中段：`insert + save` 同步阻塞主线程，
        //    还把 SwiftData 的变更通知压进来，退场那一帧被整段吞掉 —— 这就是「关闭滞后」。
        //    挪到动画之后，面板的曲线谁都抢不走。
        let notification = notificationService
        let store = context
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.34) {
            if let newList { store.insert(newList) }
            newTags.forEach { store.insert($0) }
            if let recurrenceRule { store.insert(recurrenceRule) }
            store.insert(task)
            try? store.save()

            // EventKit 的 save(commit:) 也是同步阻塞的，再往后放一档。
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.28) {
                TaskActions.refreshReminder(task, notificationService: notification)
                NotificationCenter.default.post(name: .flowTaskDataDidChange, object: nil)
            }
        }
    }
}

// MARK: - 面板底形

/// 顶部两角 20pt 圆角、底部直角的底形；同一形状既用于裁剪内容，也用于背景。
private struct ComposerPanelShape: Shape {
    func path(in rect: CGRect) -> Path {
        UnevenRoundedRectangle(
            topLeadingRadius: 20,
            bottomLeadingRadius: 0,
            bottomTrailingRadius: 0,
            topTrailingRadius: 20,
            style: .continuous
        )
        .path(in: rect)
    }
}

/// 底部两角的过渡补片：一块直角正方形挖掉朝向角落的四分之一圆，
/// 轮廓正好贴合系统键盘顶部的圆角，填成面板色后键盘与面板连成一整块。
private struct ComposerCornerFillet: Shape {
    let leading: Bool

    func path(in rect: CGRect) -> Path {
        let radius = min(rect.width, rect.height)
        var path = Path()
        if leading {
            path.move(to: CGPoint(x: rect.minX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.minX + radius, y: rect.minY))
            appendArc(&path,
                      center: CGPoint(x: rect.minX + radius, y: rect.minY + radius),
                      radius: radius, from: -90, to: -180)
        } else {
            path.move(to: CGPoint(x: rect.maxX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX - radius, y: rect.minY))
            appendArc(&path,
                      center: CGPoint(x: rect.maxX - radius, y: rect.minY + radius),
                      radius: radius, from: -90, to: 0)
        }
        path.closeSubpath()
        return path
    }

    /// 角度制、屏幕坐标（y 向下），逐段折线逼近圆弧，避免 clockwise 语义踩坑。
    private func appendArc(_ path: inout Path, center: CGPoint, radius: CGFloat,
                           from start: Double, to end: Double) {
        let steps = 24
        for index in 0...steps {
            let progress = Double(index) / Double(steps)
            let angle = (start + (end - start) * progress) * Double.pi / 180
            path.addLine(to: CGPoint(
                x: center.x + radius * CGFloat(cos(angle)),
                y: center.y + radius * CGFloat(sin(angle))
            ))
        }
    }
}

// MARK: - 提交按钮按压缩放

/// 按下即缩放，给「创建」一个即时的触觉式视觉反馈。
private struct ComposerSubmitStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.88 : 1.0)
            .opacity(configuration.isPressed ? 0.88 : 1.0)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

// MARK: - 日期面板

/// 点工具条左侧日期进入：常用快捷项 + 图形日历 + 时间。
private struct ComposerDateSheet: View {
    @Environment(\.dismiss) private var dismiss

    let initial: Date
    let onSelect: (Date?) -> Void

    @State private var draft: Date

    init(initial: Date, onSelect: @escaping (Date?) -> Void) {
        self.initial = initial
        self.onSelect = onSelect
        _draft = State(initialValue: initial)
    }

    private var calendar: Calendar { Calendar.current }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    quickRow

                    DatePicker("", selection: $draft, displayedComponents: [.date])
                        .datePickerStyle(.graphical)
                        .labelsHidden()
                        .tint(Color.accentColor)

                    HStack {
                        Label("时间", systemImage: "clock")
                            .font(.system(size: 16))
                        Spacer()
                        DatePicker("", selection: $draft, displayedComponents: [.hourAndMinute])
                            .labelsHidden()
                            .tint(Color.accentColor)
                    }
                    .padding(.horizontal, 4)
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 20)
            }
            .appPageBackground()
            .navigationTitle("日期与时间")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("清除") {
                        onSelect(nil)
                        dismiss()
                    }
                    .foregroundStyle(.red)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") {
                        onSelect(draft)
                        dismiss()
                    }
                    .fontWeight(.semibold)
                }
            }
        }
    }

    private var quickRow: some View {
        HStack(spacing: 8) {
            quickChip("今天", date: Date(), hour: 9)
            quickChip("明天", date: calendar.date(byAdding: .day, value: 1, to: Date()) ?? Date(), hour: 9)
            quickChip("下周一", date: nextMonday(), hour: 9)
        }
    }

    private func quickChip(_ title: String, date: Date, hour: Int) -> some View {
        Button {
            var components = calendar.dateComponents([.year, .month, .day], from: date)
            components.hour = hour
            components.minute = 0
            let picked = calendar.date(from: components) ?? date
            onSelect(picked)
            dismiss()
        } label: {
            Text(title)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(Color.accentColor)
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
                .background(Color.accentColor.opacity(0.12), in: Capsule())
        }
        .buttonStyle(.plain)
    }

    private func nextMonday() -> Date {
        let today = Date()
        let weekday = calendar.component(.weekday, from: today)
        // weekday: 1 = 周日 … 2 = 周一
        var delta = (2 - weekday + 7) % 7
        if delta == 0 { delta = 7 }
        return calendar.date(byAdding: .day, value: delta, to: today) ?? today
    }
}
