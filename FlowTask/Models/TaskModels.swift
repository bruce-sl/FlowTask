import Foundation
import SwiftData
import SwiftUI
import UniformTypeIdentifiers

/// 拖放载荷：SwiftData 模型本身不能直接 Codable，
/// 所以只传递身份与标题，接收方按 uuid 回查真实任务并手动改期。
struct TaskTransferPayload: Codable, Identifiable, Transferable {
    let uuid: UUID
    let title: String
    var id: UUID { uuid }

    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: .data)
    }
}

// MARK: - 枚举

enum Priority: Int, CaseIterable, Identifiable {
    case none = 0
    case low = 1
    case medium = 2
    case high = 3

    var id: Int { rawValue }

    var label: String {
        switch self {
        case .none: return "无"
        case .low: return "低"
        case .medium: return "中"
        case .high: return "高"
        }
    }

    var symbol: String {
        switch self {
        case .none: return "－"
        case .low: return "↓"
        case .medium: return "＝"
        case .high: return "↑"
        }
    }

    var colorName: String {
        switch self {
        case .none: return "secondary"
        case .low: return "blue"
        case .medium: return "orange"
        case .high: return "red"
        }
    }
}

enum LocationTrigger: Int, CaseIterable, Identifiable {
    case none = 0
    case arrive = 1
    case leave = 2

    var id: Int { rawValue }

    var label: String {
        switch self {
        case .none: return "不提醒"
        case .arrive: return "到达时提醒"
        case .leave: return "离开时提醒"
        }
    }

    var systemImage: String {
        switch self {
        case .none: return "mappin.slash"
        case .arrive: return "mappin.and.ellipse"
        case .leave: return "arrow.right.circle"
        }
    }
}

enum ExternalTarget: Int, CaseIterable, Identifiable {
    case reminder = 0
    case calendar = 1

    var id: Int { rawValue }

    var label: String {
        switch self {
        case .reminder: return "提醒事项"
        case .calendar: return "日历"
        }
    }

    var systemImage: String {
        switch self {
        case .reminder: return "checklist"
        case .calendar: return "calendar"
        }
    }
}

enum RecurrenceFrequency: Int, CaseIterable, Identifiable {
    case daily = 1
    case weekly = 2
    case monthly = 3
    case yearly = 4

    var id: Int { rawValue }

    var label: String {
        switch self {
        case .daily: return "每天"
        case .weekly: return "每周"
        case .monthly: return "每月"
        case .yearly: return "每年"
        }
    }

    var unitLabel: String {
        switch self {
        case .daily: return "天"
        case .weekly: return "周"
        case .monthly: return "月"
        case .yearly: return "年"
        }
    }
}

// MARK: - 模型

@Model
final class TaskItem {
    var uuid: UUID
    var title: String
    var note: String
    var isCompleted: Bool
    var completedDate: Date?
    var createdDate: Date
    var dueDate: Date?
    var reminderEnabled: Bool
    var reminderMinutesBefore: Int
    var priorityRaw: Int
    var tags: [Tag]
    var subtasks: [Subtask]
    var list: TaskList?
    var recurrence: RecurrenceRule?
    var sortOrder: Int
    var estimatedMinutes: Int
    var isFlagged: Bool
    var isUrgent: Bool = false
    /// 完成这条重复任务时才生成的下一次的 uuid。
    ///
    /// 「取消完成」要把刚建出来的那一条收回来 —— 不收的话，勾一下再取消，
    /// 格子里就凭空多出一条用户没要求的新任务，系统提醒事项里也会多一条。
    /// 老库升级时这一列是 NULL，不需要迁移脚本。
    var nextOccurrenceUUID: UUID? = nil

    /// 外部同步（提醒事项 / 日历）
    var reminderIdentifier: String?
    var calendarEventIdentifier: String?
    var externalSyncEnabled: Bool = true
    var needsExternalSync: Bool = false
    var lastExternalSyncDate: Date?
    /// 来源清单用于按提醒事项清单着色
    var sourceListName: String? = nil
    var sourceColorHex: String? = nil
    /// 系统清单 / 日历的 `calendarIdentifier`。
    ///
    /// 只按名字找清单是不够的：共享清单、两个同名清单、或者对方把清单改了名，
    /// 都可能写回错误的清单。有这个标识就优先按标识精确定位，名字只作兜底。
    /// 可选类型，老库升级时新列是 NULL，不需要迁移脚本。
    var sourceListIdentifier: String? = nil
    /// 新任务默认写入提醒事项；可选择写入系统日历。
    var externalTargetRaw: Int = 0
    /// 紧急任务的 iOS 26 AlarmKit 全屏闹钟标识（兼容旧系统时忽略）。
    var urgentAlarmID: String? = nil
    /// 任务附图（本地存储）
    var imageData: [Data] = []
    /// 地址与地理围栏提醒（与系统提醒事项一致）
    var locationTitle: String? = nil
    var locationLatitude: Double? = nil
    var locationLongitude: Double? = nil
    var locationRadius: Double = 200
    var locationTriggerRaw: Int = 0

    init(
        uuid: UUID = UUID(),
        title: String = "",
        note: String = "",
        isCompleted: Bool = false,
        completedDate: Date? = nil,
        createdDate: Date = Date(),
        dueDate: Date? = nil,
        reminderEnabled: Bool = false,
        reminderMinutesBefore: Int = 0,
        priority: Priority = .none,
        tags: [Tag] = [],
        subtasks: [Subtask] = [],
        list: TaskList? = nil,
        recurrence: RecurrenceRule? = nil,
        sortOrder: Int = 0,
        estimatedMinutes: Int = 0,
        isFlagged: Bool = false,
        isUrgent: Bool = false,
        reminderIdentifier: String? = nil,
        calendarEventIdentifier: String? = nil,
        externalSyncEnabled: Bool = true,
        needsExternalSync: Bool = false,
        lastExternalSyncDate: Date? = nil,
        sourceListName: String? = nil,
        sourceColorHex: String? = nil,
        sourceListIdentifier: String? = nil,
        externalTarget: ExternalTarget = .reminder,
        urgentAlarmID: String? = nil,
        imageData: [Data] = [],
        locationTitle: String? = nil,
        locationLatitude: Double? = nil,
        locationLongitude: Double? = nil,
        locationRadius: Double = 200,
        locationTrigger: LocationTrigger = .none
    ) {
        self.uuid = uuid
        self.title = title
        self.note = note
        self.isCompleted = isCompleted
        self.completedDate = completedDate
        self.createdDate = createdDate
        self.dueDate = dueDate
        self.reminderEnabled = reminderEnabled
        self.reminderMinutesBefore = reminderMinutesBefore
        self.priorityRaw = priority.rawValue
        self.tags = tags
        self.subtasks = subtasks
        self.list = list
        self.recurrence = recurrence
        self.sortOrder = sortOrder
        self.estimatedMinutes = estimatedMinutes
        self.isFlagged = isFlagged
        self.isUrgent = isUrgent
        self.reminderIdentifier = reminderIdentifier
        self.calendarEventIdentifier = calendarEventIdentifier
        self.externalSyncEnabled = externalSyncEnabled
        self.needsExternalSync = needsExternalSync
        self.lastExternalSyncDate = lastExternalSyncDate
        self.sourceListName = sourceListName
        self.sourceColorHex = sourceColorHex
        self.sourceListIdentifier = sourceListIdentifier
        self.externalTargetRaw = externalTarget.rawValue
        self.urgentAlarmID = urgentAlarmID
        self.imageData = imageData
        self.locationTitle = locationTitle
        self.locationLatitude = locationLatitude
        self.locationLongitude = locationLongitude
        self.locationRadius = max(100, locationRadius)
        self.locationTriggerRaw = locationTrigger.rawValue
    }

    var externalTarget: ExternalTarget {
        get { ExternalTarget(rawValue: externalTargetRaw) ?? .reminder }
        set { externalTargetRaw = newValue.rawValue }
    }

    var priority: Priority {
        get { Priority(rawValue: priorityRaw) ?? .none }
        set { priorityRaw = newValue.rawValue }
    }

    var locationTrigger: LocationTrigger {
        get { LocationTrigger(rawValue: locationTriggerRaw) ?? .none }
        set { locationTriggerRaw = newValue.rawValue }
    }

    var hasLocation: Bool {
        locationLatitude != nil && locationLongitude != nil && locationTriggerRaw != 0
    }

    var isOverdue: Bool {
        guard !isCompleted, let due = dueDate else { return false }
        return due < Date()
    }

    var incompleteSubtaskCount: Int {
        subtasks.filter { !$0.isCompleted }.count
    }

    var subtaskProgress: Double {
        guard !subtasks.isEmpty else { return 0 }
        return Double(subtasks.filter { $0.isCompleted }.count) / Double(subtasks.count)
    }
}

/// TaskItem 本身已由 @Model / PersistentModel 提供 Identifiable（id 为 PersistentIdentifier），
/// 这里补上 Transferable：载荷只带 uuid + title，导入时生成的是**未入库的临时对象**，
/// 接收方必须用 uuid 回查真实任务后再改数据，绝不能把临时对象插进 ModelContext。
extension TaskItem: Transferable {
    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(contentType: .data) { task in
            try JSONEncoder().encode(TaskTransferPayload(uuid: task.uuid, title: task.title))
        } importing: { data in
            let payload = try JSONDecoder().decode(TaskTransferPayload.self, from: data)
            return TaskItem(uuid: payload.uuid, title: payload.title)
        }
    }
}

@Model
final class TaskList {
    var uuid: UUID
    var name: String
    var colorHex: String
    var icon: String
    var sortOrder: Int

    @Relationship(deleteRule: .cascade, inverse: \TaskItem.list)
    var tasks: [TaskItem]?

    init(uuid: UUID = UUID(), name: String = "新清单", colorHex: String = "#4F8DF7", icon: String = "list.bullet", sortOrder: Int = 0) {
        self.uuid = uuid
        self.name = name
        self.colorHex = colorHex
        self.icon = icon
        self.sortOrder = sortOrder
    }
}

@Model
final class Tag {
    var uuid: UUID
    var name: String
    var colorHex: String

    init(uuid: UUID = UUID(), name: String = "", colorHex: String = "#8E8E93") {
        self.uuid = uuid
        self.name = name
        self.colorHex = colorHex
    }
}

@Model
final class Subtask {
    var title: String
    var isCompleted: Bool
    var sortOrder: Int

    init(title: String = "", isCompleted: Bool = false, sortOrder: Int = 0) {
        self.title = title
        self.isCompleted = isCompleted
        self.sortOrder = sortOrder
    }
}

@Model
final class RecurrenceRule {
    var frequencyRaw: Int
    var interval: Int
    /// 每周重复时选中的星期：1=周日 ... 7=周六
    var weekdays: [Int]
    var dayOfMonth: Int

    init(frequency: RecurrenceFrequency = .daily, interval: Int = 1, weekdays: [Int] = [], dayOfMonth: Int = 1) {
        self.frequencyRaw = frequency.rawValue
        self.interval = max(1, interval)
        self.weekdays = weekdays
        self.dayOfMonth = dayOfMonth
    }

    var frequency: RecurrenceFrequency {
        get { RecurrenceFrequency(rawValue: frequencyRaw) ?? .daily }
        set { frequencyRaw = newValue.rawValue }
    }
}

/// 里程碑天数：整百 / 周年节点 + 「带 77 的日子」。
///
/// 放在模型层是因为提醒服务和详情页都要用同一份清单：
/// 服务按这份清单逐个取消旧提醒（确定性 id），页面按它渲染时间线。
enum AnniversaryMilestoneSteps {
    static let base = [100, 365, 520, 730, 1000, 1460, 1825, 2555, 3650]

    /// 77、177、277 …、777、1077、1277 …、7777：十进制写法里含 77。
    static let lucky: [Int] = (77...7777).filter { String($0).contains("77") }

    static let all: [Int] = Array(Set(base + lucky)).sorted()
}

/// 纪念日页上的三个板块。
///
/// 顺序存在 `UserDefaults`（`AnniversaryKind.orderKey`），页面上和设置里共用同一份，
/// 谁先谁后在「我的日子 → 右上角设置」里调。
enum AnniversaryKind: String, CaseIterable, Identifiable {
    case birthday
    case anniversary
    case countdown

    static let orderKey = "anniversarySectionOrder"
    static let defaultOrder = "birthday,anniversary,countdown"

    var id: String { rawValue }

    /// 单条记录上挂的类型标签
    var label: String {
        switch self {
        case .birthday: return "生日"
        case .anniversary: return "纪念日"
        case .countdown: return "倒计时"
        }
    }

    /// 板块标题
    var title: String {
        switch self {
        case .birthday: return "生日"
        case .anniversary: return "纪念日"
        case .countdown: return "倒计时日"
        }
    }

    var icon: String {
        switch self {
        case .birthday: return "birthday.cake"
        case .anniversary: return "sparkles"
        case .countdown: return "hourglass"
        }
    }

    static func order(from raw: String) -> [AnniversaryKind] {
        var result = raw
            .split(separator: ",")
            .compactMap { AnniversaryKind(rawValue: String($0)) }
        for kind in AnniversaryKind.allCases where !result.contains(kind) {
            result.append(kind)
        }
        return result
    }

    static func raw(from order: [AnniversaryKind]) -> String {
        order.map(\.rawValue).joined(separator: ",")
    }
}

/// 纪念日 / 倒计时日：用于周视图左上角的纪念日格与详情页。
@Model
final class Anniversary {
    var uuid: UUID
    var title: String
    var date: Date
    var repeatsYearly: Bool
    var isCountdown: Bool
    var note: String
    var colorHex: String
    var sortOrder: Int

    /// 手动置顶时间。非空 = 置顶在首页最上面（最近置顶的排更前）。
    ///
    /// 用时间戳而不是 `Bool`：多张卡片同时置顶时，得知道谁先谁后。
    /// 可选类型，老库升级时新列是 NULL，读出来就是「没置顶」，不需要迁移脚本。
    var pinnedAt: Date?
    /// 浅色主题的编号（`AnniversaryTheme.id`）。nil = 没有挑主题，按 `colorHex` 上色。
    var themeRaw: Int?
    /// 自定义背景图（已压到最长边 1400 的 JPEG）。nil = 用主题 / 颜色。
    var coverImageData: Data?

    /// 纪念日提醒：可选通知 + 可选紧急（全屏闹钟），提前 N 天、指定时刻触发。
    var reminderEnabled: Bool = false
    var reminderHour: Int = 9
    var reminderMinute: Int = 0
    /// 0 = 当天提醒，1..30 = 提前 N 天
    var remindDaysBefore: Int = 0
    var reminderIsUrgent: Bool = false

    /// 按农历记录：生日 / 忌日这类日子过的是农历，每年落在公历的不同天。
    /// 打开后 `date` 仍然存「那天的公历日期」，农历月 / 日由它反解，不额外存字段。
    var isLunar: Bool = false

    /// 生日：单独一栏。
    ///
    /// 和「纪念日」的区别只在展示与排序 —— 生日要按「还有几天」排、文案是「生日」，
    /// 而且很多人一年里生日就那么几个，混在纪念日里容易被淹掉。
    /// 单独存一个 Bool（而不是给 `isCountdown` 加第三个取值）是为了老库升级时
    /// 只需加一个默认 false 的普通列，不用做枚举迁移。
    var isBirthday: Bool = false

    /// 外部来源的去重键（Days Matter 导出的 .ics、系统日历里的重复事件）。
    ///
    /// 空 = 手工新建。重复导入同一批日子时按它认「同一条」，只更新不新增 ——
    /// 否则用户每导一次就多一份，删到手软。同样是普通 String，老库升级不需要迁移。
    var sourceKey: String = ""

    /// 开了提醒的里程碑天数，逗号分隔（如 "777,1077"）。
    ///
    /// 用字符串而不是 `[Int]`：SwiftData 对数组属性要走 transformable，
    /// 老库升级时容易出岔子；逗号串在迁移里就是普通 String。
    var milestoneReminderRaw: String = ""

    var milestoneReminderSteps: Set<Int> {
        get {
            Set(
                milestoneReminderRaw
                    .split(separator: ",")
                    .compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
            )
        }
        set {
            milestoneReminderRaw = newValue.sorted().map { String($0) }.joined(separator: ",")
        }
    }

    /// 每个里程碑的「提前几天提醒」，格式 `"777:1,1460:0"`（天数:提前天数）。
    ///
    /// 和 `milestoneReminderRaw` 一样用字符串存：老库升级时新列就是一个普通 String，
    /// 不需要 transformable 迁移。没写进这张表的天数按「当天提醒」处理。
    var milestoneLeadRaw: String = ""

    var milestoneLeadDays: [Int: Int] {
        get {
            var result: [Int: Int] = [:]
            for pair in milestoneLeadRaw.split(separator: ",") {
                let parts = pair.split(separator: ":")
                guard parts.count == 2,
                      let step = Int(parts[0].trimmingCharacters(in: .whitespaces)),
                      let lead = Int(parts[1].trimmingCharacters(in: .whitespaces))
                else { continue }
                result[step] = max(0, min(30, lead))
            }
            return result
        }
        set {
            milestoneLeadRaw = newValue
                .sorted { $0.key < $1.key }
                .map { "\($0.key):\(max(0, min(30, $0.value)))" }
                .joined(separator: ",")
        }
    }

    /// 这个天数的提前量（0 = 当天提醒）。
    func milestoneLead(for step: Int) -> Int {
        milestoneLeadDays[step] ?? 0
    }

    init(
        uuid: UUID = UUID(),
        title: String = "",
        date: Date = Date(),
        repeatsYearly: Bool = true,
        isCountdown: Bool = false,
        note: String = "",
        colorHex: String = "#FF9F0A",
        sortOrder: Int = 0,
        pinnedAt: Date? = nil,
        themeRaw: Int? = nil,
        coverImageData: Data? = nil,
        reminderEnabled: Bool = false,
        reminderHour: Int = 9,
        reminderMinute: Int = 0,
        remindDaysBefore: Int = 0,
        reminderIsUrgent: Bool = false,
        isLunar: Bool = false,
        sourceKey: String = "",
        isBirthday: Bool = false
    ) {
        self.uuid = uuid
        self.title = title
        self.date = date
        self.repeatsYearly = repeatsYearly
        self.isCountdown = isCountdown
        self.note = note
        self.colorHex = colorHex
        self.sortOrder = sortOrder
        self.pinnedAt = pinnedAt
        self.themeRaw = themeRaw
        self.coverImageData = coverImageData
        self.reminderEnabled = reminderEnabled
        self.reminderHour = reminderHour
        self.reminderMinute = reminderMinute
        self.remindDaysBefore = remindDaysBefore
        self.reminderIsUrgent = reminderIsUrgent
        self.isLunar = isLunar
        self.sourceKey = sourceKey
        self.isBirthday = isBirthday
    }

    /// 三个板块的归类。生日优先于「纪念日」—— 一条既标了生日又标了纪念日的，算生日。
    var kind: AnniversaryKind {
        if isBirthday { return .birthday }
        return isCountdown ? .countdown : .anniversary
    }

    var typeLabel: String { kind.label }

    /// 下一次发生日期：每年重复时取今天之后最近的一次；一次性事件返回原日期。
    var nextOccurrence: Date { nextOccurrence(from: Date()) }

    /// 以 `anchor` 这一天为基准的下一次发生日期。
    ///
    /// 日历页的「倒计时」要跟着用户选中的日期走：选了 12 月 20 日，
    /// 就要看到「相对 12 月 20 日还有几天」，而不是永远算今天。
    /// 农历的日子每年落在公历的不同天，所以按农历月 / 日反查，而不是照搬公历月日。
    func nextOccurrence(from anchor: Date) -> Date {
        let calendar = Calendar.current
        let start = calendar.startOfDay(for: anchor)

        if isLunar, repeatsYearly {
            let lunar = LunarCalendar.components(of: date)
            if let next = LunarCalendar.date(
                lunarMonth: lunar.month,
                lunarDay: lunar.day,
                onOrAfter: start
            ) {
                return next
            }
        }

        if repeatsYearly {
            var components = calendar.dateComponents([.year], from: start)
            components.month = calendar.component(.month, from: date)
            components.day = calendar.component(.day, from: date)
            components.hour = 9
            components.minute = 0
            var candidate = calendar.date(from: components) ?? date
            if candidate < start {
                components.year = (components.year ?? 0) + 1
                candidate = calendar.date(from: components) ?? candidate
            }
            return candidate
        }
        return date
    }

    func occurrence(in range: ClosedRange<Date>) -> Date? {
        let calendar = Calendar.current
        if isLunar, repeatsYearly {
            let lunar = LunarCalendar.components(of: date)
            guard let hit = LunarCalendar.date(
                lunarMonth: lunar.month,
                lunarDay: lunar.day,
                onOrAfter: range.lowerBound
            ) else { return nil }
            return range.contains(hit) ? hit : nil
        }
        if repeatsYearly {
            var year = calendar.component(.year, from: range.lowerBound)
            let endYear = calendar.component(.year, from: range.upperBound)
            while year <= endYear {
                var components = calendar.dateComponents([.year], from: range.lowerBound)
                components.year = year
                components.month = calendar.component(.month, from: date)
                components.day = calendar.component(.day, from: date)
                components.hour = 9
                components.minute = 0
                if let candidate = calendar.date(from: components), range.contains(candidate) {
                    return candidate
                }
                year += 1
            }
            return nil
        }
        return range.contains(date) ? date : nil
    }

    var daysUntil: Int { daysUntil(from: Date()) }

    /// 相对 `anchor` 还有几天（当天 = 0，已经过去是负数）。
    func daysUntil(from anchor: Date) -> Int {
        let calendar = Calendar.current
        let start = calendar.startOfDay(for: anchor)
        let target = calendar.startOfDay(for: nextOccurrence(from: anchor))
        return calendar.dateComponents([.day], from: start, to: target).day ?? 0
    }

    /// 从起始日到今天过了几天（当天 = 0）。
    var daysElapsed: Int { daysElapsed(from: Date()) }

    func daysElapsed(from anchor: Date) -> Int {
        let calendar = Calendar.current
        let start = calendar.startOfDay(for: date)
        let today = calendar.startOfDay(for: anchor)
        return max(0, calendar.dateComponents([.day], from: start, to: today).day ?? 0)
    }

    /// 这个日子是「已经过了多久」还是「还有多久」。
    ///
    /// 每年重复的（生日 / 结婚纪念日）和还没到的倒计时看「还有 N 天」；
    /// 一次性、且已经过去的日子（在一起 / 毕业）看「已经 N 天」。
    var isElapsedCounting: Bool { isElapsedCounting(from: Date()) }

    func isElapsedCounting(from anchor: Date) -> Bool {
        guard !repeatsYearly else { return false }
        let calendar = Calendar.current
        return calendar.startOfDay(for: date) <= calendar.startOfDay(for: anchor)
    }

    /// 卡片上那个大数字。
    var displayDays: Int { displayDays(from: Date()) }

    func displayDays(from anchor: Date) -> Int {
        isElapsedCounting(from: anchor) ? daysElapsed(from: anchor) : daysUntil(from: anchor)
    }

    var displayPrefix: String { displayPrefix(from: Date()) }

    func displayPrefix(from anchor: Date) -> String {
        isElapsedCounting(from: anchor) ? "已经" : "还有"
    }

    /// 列表里的一行小字：「今天 / 还有 N 天 / 已经 N 天」。
    ///
    /// 日历页和周视图必须共用这一份文案。以前两处各写各的：日历写「已过 N 天」，
    /// 周视图把负数直接塞进 `Text("\(days) 天")` —— 而中文插值走的是
    /// `LocalizedStringKey`，整数会带千分位，于是显示成「测试 -1,394 天」。
    /// 已经过去的日子（在一起 / 毕业这类正计时）读作「已经 N 天」，不再出现负号。
    func countdownText(from anchor: Date) -> String {
        if isElapsedCounting(from: anchor) {
            let days = daysElapsed(from: anchor)
            return days == 0 ? "今天" : "已经 \(days) 天"
        }
        let days = daysUntil(from: anchor)
        return days == 0 ? "今天" : "还有 \(days) 天"
    }

    /// 这一天是第几周年（每年重复时按已经过去的周年算，没到就是 0）。
    var elapsedYears: Int {
        guard repeatsYearly else { return 0 }
        let calendar = Calendar.current
        let years = calendar.dateComponents([.year], from: date, to: Date()).year ?? 0
        return max(0, years)
    }

    /// 下一次提醒的触发时刻：发生日（提前 N 天）+ 指定时分。已过期返回 nil。
    var nextReminderFireDate: Date? {
        let calendar = Calendar.current
        var components = calendar.dateComponents([.year, .month, .day], from: nextOccurrence)
        components.hour = min(23, max(0, reminderHour))
        components.minute = min(59, max(0, reminderMinute))
        guard let base = calendar.date(from: components) else { return nil }
        let fire = calendar.date(byAdding: .day, value: -min(30, max(0, remindDaysBefore)), to: base) ?? base
        return fire > Date() ? fire : nil
    }
}

