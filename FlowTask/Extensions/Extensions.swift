import Foundation
import SwiftUI
import UIKit

// MARK: - Color

extension Color {
    init(hex: String) {
        // 手写解析，不用 `Scanner` + `CharacterSet.alphanumerics.inverted`：
        // 这两个每调用一次都要建一个对象，而列表里每一行（清单色、标签色、优先级色）
        // 每帧都要调好几次 —— 滚动时就是每秒上千次无谓的构造。
        let parsed = Self.parseHex(hex)
        self.init(red: parsed.r, green: parsed.g, blue: parsed.b)
    }

    /// 把 "#RRGGBB" / "RRGGBB" / "#RGB" 解析成 0…1 的分量；解析不出来给默认蓝。
    private static func parseHex(_ hex: String) -> (r: Double, g: Double, b: Double) {
        var value: UInt64 = 0
        var digits = 0
        for scalar in hex.unicodeScalars {
            let digit: UInt64
            switch scalar.value {
            case 48...57: digit = UInt64(scalar.value - 48)          // 0-9
            case 97...102: digit = UInt64(scalar.value - 87)         // a-f
            case 65...70: digit = UInt64(scalar.value - 55)          // A-F
            default: continue                                        // 跳过 # 等分隔符
            }
            value = (value << 4) | digit
            digits += 1
        }
        switch digits {
        case 6:
            return (
                Double((value >> 16) & 0xFF) / 255,
                Double((value >> 8) & 0xFF) / 255,
                Double(value & 0xFF) / 255
            )
        case 3:
            return (
                Double((value >> 8) & 0xF) / 15,
                Double((value >> 4) & 0xF) / 15,
                Double(value & 0xF) / 15
            )
        default:
            return (0.3, 0.55, 0.95)
        }
    }

    /// 把颜色的亮度按比例压暗，色相与饱和度保持不动。
    ///
    /// 完成态不再统一用系统绿，而是「本清单的颜色压暗一档」：
    /// 一眼还能看出属于哪个清单，又不会像原色那样在深色底上抢走标题的注意力。
    /// 用 HSB 调亮度而不是叠黑色 —— 叠黑色会把颜色一起洗灰，观感发闷。
    func dimmed(brightness scale: Double) -> Color {
        let clamped = min(max(scale, 0.1), 1.0)
        var hue: CGFloat = 0
        var saturation: CGFloat = 0
        var brightness: CGFloat = 0
        var alpha: CGFloat = 0
        let uiColor = UIColor(self)
        if uiColor.getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: &alpha) {
            return Color(
                hue: Double(hue),
                saturation: Double(min(saturation * 1.04, 1)),
                brightness: Double(brightness * clamped),
                opacity: Double(alpha)
            )
        }
        // 灰度色（灰 / 白 / 黑）没有色相，退回按灰度等比压暗，避免直接原样返回。
        if uiColor.getWhite(&brightness, alpha: &alpha) {
            return Color(white: Double(brightness * clamped), opacity: Double(alpha))
        }
        return self
    }
}

// MARK: - UIColor

extension UIColor {
    /// 由 "#RRGGBB" 生成 UIColor（菜单里的清单颜色圆点用）
    convenience init(hex: String) {
        var value: UInt64 = 0
        var digits = 0
        for scalar in hex.unicodeScalars {
            let digit: UInt64
            switch scalar.value {
            case 48...57: digit = UInt64(scalar.value - 48)
            case 97...102: digit = UInt64(scalar.value - 87)
            case 65...70: digit = UInt64(scalar.value - 55)
            default: continue
            }
            value = (value << 4) | digit
            digits += 1
        }
        let r, g, b: CGFloat
        if digits == 6 {
            r = CGFloat((value >> 16) & 0xFF) / 255
            g = CGFloat((value >> 8) & 0xFF) / 255
            b = CGFloat(value & 0xFF) / 255
        } else {
            r = 0.31; g = 0.55; b = 0.97
        }
        self.init(red: r, green: g, blue: b, alpha: 1)
    }

    /// 将系统清单颜色转成可存储的十六进制字符串
    var hexString: String {
        var red: CGFloat = 0
        var green: CGFloat = 0
        var blue: CGFloat = 0
        var alpha: CGFloat = 0
        guard getRed(&red, green: &green, blue: &blue, alpha: &alpha) else {
            return "#8E8E93"
        }
        return String(
            format: "#%02X%02X%02X",
            Int(red * 255), Int(green * 255), Int(blue * 255)
        )
    }
}

// MARK: - Date

extension Date {
    var startOfDay: Date {
        Calendar.current.startOfDay(for: self)
    }

    var endOfDay: Date {
        Calendar.current.date(byAdding: .day, value: 1, to: startOfDay) ?? self
    }

    var isToday: Bool {
        Calendar.current.isDateInToday(self)
    }

    var isTomorrow: Bool {
        Calendar.current.isDateInTomorrow(self)
    }

    var isOverdue: Bool {
        self < Date()
    }

    /// 全 App 统一中文区域：不管设备系统语言是英文还是其它，日期都显示为中文，
    /// 且时间固定为 24 小时制（不会出现 AM / PM）。
    static let chineseLocale = Locale(identifier: "zh_CN")

    /// 静态缓存：DateFormatter 构造代价较高，周视图每帧重绘时不能反复创建。
    /// 这些格式化器只在主线程渲染中只读使用。
    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Date.chineseLocale
        f.dateFormat = "HH:mm"
        return f
    }()

    private static let sameYearFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Date.chineseLocale
        f.dateFormat = "M月d日"
        return f
    }()

    private static let otherYearFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Date.chineseLocale
        f.dateFormat = "yyyy年M月d日"
        return f
    }()

    private static let fullDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Date.chineseLocale
        f.dateFormat = "yyyy年M月d日 EEEE"
        return f
    }()

    private static let monthDayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Date.chineseLocale
        f.dateFormat = "M月d日 EEEE"
        return f
    }()

    /// 只到月日，不带星期 —— 星期另外单独拼，避免「星期二 周二」这种重复。
    private static let monthDayOnlyFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Date.chineseLocale
        f.dateFormat = "M月d日"
        return f
    }()

    /// 年月日，不带星期。纪念日显示「2026年1月24日」比「1月24日」更好认年份。
    private static let yearMonthDayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Date.chineseLocale
        f.dateFormat = "yyyy年M月d日"
        return f
    }()

    /// 日历页导航栏用的「2026年12月」。
    private static let yearMonthFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Date.chineseLocale
        f.dateFormat = "yyyy年M月"
        return f
    }()

    /// 周视图左上角的「12月 2026」。
    private static let monthYearFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Date.chineseLocale
        f.dateFormat = "M月 yyyy"
        return f
    }()

    /// 只有日：「6日」。收起成周视图时拼日期范围用。
    private static let dayOnlyFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Date.chineseLocale
        f.dateFormat = "d日"
        return f
    }()

    /// 「2026年12月」
    var chineseYearMonth: String { Date.yearMonthFormatter.string(from: self) }

    /// 「12月 2026」（周视图左上角那种写法）
    var chineseMonthYear: String { Date.monthYearFormatter.string(from: self) }

    /// 「12月6日」（不带星期）
    var chineseShortMonthDay: String { Date.sameYearFormatter.string(from: self) }

    /// 「6日」
    var chineseDayOnly: String { Date.dayOnlyFormatter.string(from: self) }

    /// 「14:30」这样的中文语境时间
    var chineseTime: String { Date.timeFormatter.string(from: self) }

    /// 时间分量是不是「0 点整」。
    ///
    /// 这个工程里 0 点整代表着**只有日期、没有具体时间点**（快捷创建里不填时间就是这个形态）。
    /// 显示时要把时间省掉，否则「今天 00:00」看着像用户特意挑了半夜。
    var isDateOnly: Bool {
        let parts = Calendar.current.dateComponents([.hour, .minute, .second], from: self)
        return (parts.hour ?? 0) == 0 && (parts.minute ?? 0) == 0 && (parts.second ?? 0) == 0
    }

    /// 用户友好的日期描述，例如「今天 14:30」「明天 14:30」「3月12日」。
    /// 只有日期没有时间点时，不显示时间部分。
    var friendlyDescription: String {
        let calendar = Calendar.current
        let time = isDateOnly ? "" : " \(chineseTime)"
        if calendar.isDateInToday(self) { return "今天\(time)" }
        if calendar.isDateInTomorrow(self) { return "明天\(time)" }
        let sameYear = calendar.component(.year, from: self) == calendar.component(.year, from: Date())
        let formatter = sameYear ? Date.sameYearFormatter : Date.otherYearFormatter
        return "\(formatter.string(from: self))\(time)"
    }

    var shortTime: String { chineseTime }

    /// 行内时间标签：有具体时间点时是「09:00」，只有日期时是「全天」。
    var timeLabel: String { isDateOnly ? "全天" : chineseTime }

    /// 完整中文日期，例如「2026年12月1日 星期二」
    var chineseFullDate: String { Date.fullDateFormatter.string(from: self) }

    /// 中文月日 + 星期，例如「12月1日 星期二」
    var chineseMonthDay: String { Date.monthDayFormatter.string(from: self) }

    /// 只有月日，例如「12月1日」。要星期时另外拼，别让它重复。
    var chineseMonthDayOnly: String { Date.monthDayOnlyFormatter.string(from: self) }

    /// 年月日，不带星期，例如「2026年12月1日」。
    var chineseYearMonthDay: String { Date.yearMonthDayFormatter.string(from: self) }
}

// MARK: - 每周从哪天开始

/// 「日历第一列是周日还是周一」这一个偏好，月历 / 经期日历共用。
///
/// 单独抽出来是因为有 4 处网格要一起改：只要有一处还用「星期几 - 1」算缩进，
/// 换到周一开头时那一列就会整体错一格 —— 日期对不上星期的位置。
enum CalendarWeekStart {
    static let storageKey = "calendarStartsOnMonday"

    static var isMondayFirst: Bool {
        UserDefaults.standard.bool(forKey: storageKey)
    }

    /// 按偏好把 `firstWeekday` 改好（1 = 周日，2 = 周一）。
    static func adjusted(_ base: Calendar = .current) -> Calendar {
        var value = base
        value.firstWeekday = isMondayFirst ? 2 : 1
        value.minimumDaysInFirstWeek = 1
        return value
    }

    /// 与表头顺序一致：周一开头就是「一二三四五六日」。
    static var symbols: [String] {
        isMondayFirst ? ["一", "二", "三", "四", "五", "六", "日"]
                         : ["日", "一", "二", "三", "四", "五", "六"]
    }

    /// 这个月的 1 号前面要补几格（不是「星期几 - 1」：周一开头时周日要补 6 格）。
    static func leadingCount(firstOfMonth first: Date, calendar: Calendar) -> Int {
        let weekday = calendar.component(.weekday, from: first)
        return (weekday - calendar.firstWeekday + 7) % 7
    }
}

// MARK: - 日历字号

/// 日历月历里日期数字的大小（设置 → 日历 → 日期字号）。
///
/// 之前写死 16pt，5 行 × 7 列的小字挤在一起不太好认；也没有调的地方。
/// 现在给 4 档，默认「标准」= 18pt（比原来大一档），格子高度跟着字号走。
enum CalendarDaySize {
    static let storageKey = "calendarDayFontSize"

    struct Option: Identifiable {
        let title: String
        let value: CGFloat
        var id: Int { Int(value) }
    }

    static let options: [Option] = [
        Option(title: "小", value: 16),
        Option(title: "标准", value: 18),
        Option(title: "大", value: 21),
        Option(title: "特大", value: 24)
    ]

    /// 存的是档位下标，越界自动夹回范围内。
    static func size(for index: Int) -> CGFloat {
        let clamped = min(max(index, 0), options.count - 1)
        return options[clamped].value
    }

    static func option(for index: Int) -> Option {
        options[min(max(index, 0), options.count - 1)]
    }
}

// MARK: - Lunar Calendar

/// 农历换算的唯一入口。
///
/// 日历格子只要「月 / 日」的短文本；纪念日的农历生日还要反向换算（农历 → 公历）
/// 以及「今年的这个农历日子落在公历哪一天」。都放这里，避免各处自己 new 一个
/// `Calendar(identifier: .chinese)`：构造一次是毫秒级，42 个格子就是 42 次。
enum LunarCalendar {
    static let calendar: Calendar = {
        var value = Calendar(identifier: .chinese)
        value.locale = Locale(identifier: "zh_CN")
        return value
    }()

    static let monthNames = [
        "正月", "二月", "三月", "四月", "五月", "六月",
        "七月", "八月", "九月", "十月", "冬月", "腊月"
    ]
    static let dayNames = [
        "初一", "初二", "初三", "初四", "初五", "初六", "初七", "初八", "初九", "初十",
        "十一", "十二", "十三", "十四", "十五", "十六", "十七", "十八", "十九", "二十",
        "廿一", "廿二", "廿三", "廿四", "廿五", "廿六", "廿七", "廿八", "廿九", "三十"
    ]

    static func monthName(_ month: Int) -> String {
        (1...12).contains(month) ? monthNames[month - 1] : "\(month)月"
    }

    static func dayName(_ day: Int) -> String {
        (1...30).contains(day) ? dayNames[day - 1] : "\(day)日"
    }

    /// 公历日期对应的农历月 / 日。闰月单独标出来。
    static func components(of date: Date) -> (month: Int, day: Int, isLeap: Bool) {
        let value = calendar.dateComponents([.month, .day, .isLeapMonth], from: date)
        return (value.month ?? 1, value.day ?? 1, value.isLeapMonth ?? false)
    }

    /// 农历 → 公历的换算结果缓存。
    ///
    /// 这个函数要从 `anchor` 起逐日扫最多 400 天，每天做一次农历 `dateComponents`；
    /// 而「某个农历生日今年落在哪天」在整屏渲染里会被问几十次（周视图 201 页、日历页
    /// 每一行纪念日、纪念日首页的卡片）。同一个（月、日、年）答案永远一样，缓存起来
    /// 就能把「翻一周要扫几千天」变成「扫一次」。
    /// 用 `NSCache` 而不是字典：它自带线程安全与内存回收，不会在并发编译下报警。
    private static let occurrenceCache = NSCache<NSString, NSDate>()

    /// 从 `anchor` 当天起，往后找第一个「农历 month 月 day 日」，跳过闰月。
    ///
    /// 农历一年最多 384 天，扫 400 天一定覆盖得到。这里**不能**用 `date(from:)` 直接
    /// 拼组件：中国农历的 `year` 是「干支纪年里的序号」，硬塞公历年会算出别的日子。
    static func date(lunarMonth: Int, lunarDay: Int, onOrAfter anchor: Date, hour: Int = 9) -> Date? {
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = .current
        let start = gregorian.startOfDay(for: anchor)
        let anchorYear = gregorian.component(.year, from: start)
        let key = "\(lunarMonth)-\(lunarDay)-\(anchorYear)-\(hour)" as NSString
        if let hit = occurrenceCache.object(forKey: key) { return hit as Date }

        for offset in 0..<400 {
            guard let day = gregorian.date(byAdding: .day, value: offset, to: start) else { continue }
            let value = calendar.dateComponents([.month, .day, .isLeapMonth], from: day)
            guard value.month == lunarMonth,
                  value.day == lunarDay,
                  value.isLeapMonth != true else { continue }
            let result = gregorian.date(bySettingHour: hour, minute: 0, second: 0, of: day) ?? day
            occurrenceCache.setObject(result as NSDate, forKey: key)
            return result
        }
        return nil
    }

    /// 「闰四月初五」这种完整写法。
    static func fullText(of date: Date) -> String {
        let value = components(of: date)
        return "\(value.isLeap ? "闰" : "")\(monthName(value.month))\(dayName(value.day))"
    }
}

extension Date {
    /// 农历文本：初一显示月名（如「十月」），其余显示日名（如「初五」）；闰月带「闰」。
    var lunarText: String {
        let value = LunarCalendar.components(of: self)
        if value.day == 1 {
            return (value.isLeap ? "闰" : "") + LunarCalendar.monthName(value.month)
        }
        return LunarCalendar.dayName(value.day)
    }
}

// MARK: - Image Compressor

enum ImageCompressor {
    /// 附件图片入库前统一压缩。
    ///
    /// 最早是「最长边 1400pt、JPEG 80%」——为了建任务时不卡，压得比较狠。实际用下来
    /// 截图里的字全糊了（全屏放大后完全看不出内容），所以现在放到 2400pt / 90%：
    /// 文字级细节能保住，单张约 300~700KB，6 张也就 2~4MB，SwiftData 存得住。
    static let maxSide: CGFloat = 2400
    static let quality: CGFloat = 0.9

    static func compress(_ data: Data) -> Data {
        guard let image = UIImage(data: data) else { return data }
        let side = max(image.size.width, image.size.height)
        guard side > maxSide else {
            // 尺寸不大但格式可能是 PNG/HEIC，统一转 JPEG 减小体积。
            return image.jpegData(compressionQuality: quality) ?? data
        }
        let scale = maxSide / side
        let target = CGSize(width: floor(image.size.width * scale), height: floor(image.size.height * scale))
        let format = UIGraphicsImageRendererFormat.default()
        // scale 固定成 1：尺寸已经按 pt 算好了，再乘屏幕倍率等于白放大一倍像素。
        format.scale = 1
        format.opaque = true
        let rendered = UIGraphicsImageRenderer(size: target, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: target))
        }
        return rendered.jpegData(compressionQuality: quality) ?? data
    }
}

// MARK: - Text

extension String {
    /// 从备注中识别出的可点击链接
    var detectedLinks: [URL] {
        guard let detector = try? NSDataDetector(
            types: NSTextCheckingResult.CheckingType.link.rawValue
        ) else { return [] }
        let range = NSRange(location: 0, length: (self as NSString).length)
        return detector.matches(in: self, range: range).compactMap { $0.url }
    }
}

// MARK: - Formatting

extension Int {
    var twoDigits: String {
        String(format: "%02d", self)
    }
}

// MARK: - 数组安全下标

extension Array {
    /// 越界时给 nil，不 trap。
    ///
    /// 这个工程里到处是「按下标取一格」的地方（日历 42 格、星期表、颜色表），
    /// 一旦某次数据比预期短一格，`array[i]` 就是 SIGTRAP —— 真机上表现为「闪退」，
    /// 而且没有任何线索。凡是「下标来自计算而不是来自 `indices`」的地方都走这个。
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}

// MARK: - View

extension View {
    @ViewBuilder
    func `if`<Content: View>(_ condition: Bool, transform: (Self) -> Content) -> some View {
        if condition { transform(self) } else { self }
    }
}

// MARK: - 液态玻璃

extension View {
    /// iOS 26 的原生液态玻璃（`.glassEffect`）；iOS 17–18 退回薄材质 + 细描边，
    /// 观感尽量贴近，不至于在旧系统上变成一块死板的灰底。
    @ViewBuilder
    func flowGlass<S: InsettableShape>(in shape: S) -> some View {
        if #available(iOS 26.0, *) {
            self.glassEffect(.regular, in: shape)
        } else {
            self
                .background(.ultraThinMaterial, in: shape)
                .overlay {
                    shape.strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.6)
                }
        }
    }
}
