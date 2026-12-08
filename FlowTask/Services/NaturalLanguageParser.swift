import Foundation

/// 本地自然语义任务解析器：从一句话里提取时间、重复、优先级、标签与紧急标记。
/// 不依赖网络或大模型，所有规则都在设备端完成。
/// 数字同时支持阿拉伯数字与汉字数字（「5分钟后」「五分钟后」都能识别）。
struct ParsedTask {
    var title: String
    var dueDate: Date?
    var hasExplicitDate: Bool
    var priority: Priority
    var tags: [String]
    var recurrence: RecurrenceRule?
    var reminderEnabled: Bool
    var reminderMinutesBefore: Int
    var isUrgent: Bool
    /// 从原句中识别出的日期时间片段，用于创建界面高亮显示。
    var dateTokens: [String]

    var summary: String {
        var parts: [String] = []
        if let dueDate { parts.append("时间：\(dueDate.friendlyDescription)") }
        if let recurrence { parts.append("重复：\(recurrence.frequency.label)") }
        if isUrgent { parts.append("紧急") }
        if priority != .none { parts.append("优先级：\(priority.label)") }
        if !tags.isEmpty { parts.append("标签：\(tags.map { "#\($0)" }.joined(separator: " "))") }
        if reminderEnabled { parts.append(reminderMinutesBefore == 0 ? "准时提醒" : "提前 \(reminderMinutesBefore) 分钟提醒") }
        return parts.isEmpty ? "未识别到额外信息" : parts.joined(separator: " · ")
    }
}

enum NaturalLanguageParser {
    /// - Parameter anchor: 「锚定日」。用户在日历里点的是 12.16，再写一句「晚上9点」，
    ///   这句里的钟点就应该落在 12.16，而不是今天。
    ///   只影响**没有日期词**的时间（钟点、时段）；写了「明天 / 周五 / 16号」的，
    ///   仍然按这些词自己的语义走，不会被锚定日拽走。
    static func parse(_ input: String, now: Date = Date(), anchor: Date? = nil) -> ParsedTask {
        ParserState(input: input, now: now, anchor: anchor).result()
    }
}

// MARK: - 中文数字

/// 通用数字片段：阿拉伯数字（含全角）或汉字数字（十、百、千、廿、卅等）。
private let numberToken = #"(?:[0-9０-９]{1,4}|[零〇一二两三四五六七八九十百千廿卅]{1,6})"#
/// 时钟数字片段：不超过两位的阿拉伯数字或常见汉字数字。
private let clockToken = #"(?:[0-9０-９]{1,2}|[零〇一二两三四五六七八九十]{1,4})"#

/// 把数字片段转成整数。「5」「５」「五」「十五」「二十三」「一百零五」「二〇二六」等都能转换。
private func arabicNumberValue(_ raw: String) -> Int? {
    let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty else { return nil }

    let digitMap: [Character: Int] = [
        "0": 0, "1": 1, "2": 2, "3": 3, "4": 4, "5": 5, "6": 6, "7": 7, "8": 8, "9": 9,
        "０": 0, "１": 1, "２": 2, "３": 3, "４": 4, "５": 5, "６": 6, "７": 7, "８": 8, "９": 9,
        "零": 0, "〇": 0,
        "一": 1, "二": 2, "两": 2, "三": 3, "四": 4,
        "五": 5, "六": 6, "七": 7, "八": 8, "九": 9
    ]
    let unitMap: [Character: Int] = [
        "十": 10, "拾": 10, "百": 100, "佰": 100,
        "千": 1000, "仟": 1000, "廿": 20, "卅": 30
    ]

    // 没有单位时按位拼接：二〇二六 -> 2026
    let hasUnit = text.contains { unitMap[$0] != nil }
    if !hasUnit {
        var digits = ""
        for character in text {
            guard let digit = digitMap[character] else { return nil }
            digits.append(String(digit))
        }
        return Int(digits)
    }

    var total = 0
    var current = 0
    var sawAny = false
    for character in text {
        if let digit = digitMap[character] {
            current = digit
            sawAny = true
        } else if let unit = unitMap[character] {
            sawAny = true
            if unit == 20 || unit == 30 {
                // 廿 / 卅：单独表示二十 / 三十
                total += unit
            } else {
                total += (current == 0 ? 1 : current) * unit
            }
            current = 0
        } else {
            return nil
        }
    }
    guard sawAny else { return nil }
    return total + current
}

// MARK: - 解析状态

private final class ParserState {
    private var text: String
    private let now: Date
    /// 用户在日历 / 日期格里选中的那一天（可为 nil）。
    private let anchor: Date?
    private let calendar = Calendar.current

    private var dueDate: Date?
    private var hasExplicitDate = false
    private var priority: Priority = .none
    private var tags: [String] = []
    private var recurrence: RecurrenceRule?
    private var reminderEnabled = false
    private var reminderMinutes = 0
    private var isUrgent = false
    private var dateTokens: [String] = []

    init(input: String, now: Date, anchor: Date?) {
        self.text = input
        self.now = now
        self.anchor = anchor
    }

    func result() -> ParsedTask {
        parseTags()
        parseReminder()
        parseUrgencyAndPriority()
        parseRecurrence()
        parseRelativeDays()
        parseWeekdays()
        parseAbsoluteDates()
        parseOffsets()
        parseClockTime()

        let cleaned = text
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        return ParsedTask(
            title: cleaned.isEmpty ? "新任务" : cleaned,
            dueDate: dueDate,
            hasExplicitDate: hasExplicitDate,
            priority: priority,
            tags: tags,
            recurrence: recurrence,
            reminderEnabled: reminderEnabled || dueDate != nil,
            reminderMinutesBefore: reminderMinutes,
            isUrgent: isUrgent,
            dateTokens: dateTokens
        )
    }

    // MARK: 解析步骤

    private func parseTags() {
        for match in matches(of: #"#([^\s#]+)"#) {
            let name = capture(1, in: match)
            if !name.isEmpty && !tags.contains(name) { tags.append(name) }
        }
        removeAll(matches(of: #"#[^\s#]+"#))
    }

    private func parseReminder() {
        let keywordPattern = #"(提醒我|别忘了|remind me)"#
        if !matches(of: keywordPattern, options: .caseInsensitive).isEmpty {
            reminderEnabled = true
            removeAll(matches(of: keywordPattern, options: .caseInsensitive))
        }
        // 「提前五分钟」「提前半小时」「提前 30 分钟」
        let pattern = "提前\\s*(半|\(numberToken))\\s*(分钟|小时|钟头|天)"
        for match in matches(of: pattern) {
            let raw = capture(1, in: match)
            let unit = capture(2, in: match)
            let minutes: Int
            if raw == "半" {
                minutes = unit == "天" ? 720 : 30
            } else if let value = arabicNumberValue(raw) {
                switch unit {
                case "分钟": minutes = value
                case "小时", "钟头": minutes = value * 60
                case "天": minutes = value * 1440
                default: minutes = value
                }
            } else {
                continue
            }
            reminderMinutes = minutes
            reminderEnabled = true
        }
        removeAll(matches(of: pattern))
    }

    private func parseUrgencyAndPriority() {
        let urgentPattern = #"(紧急|加急|急事|urgent|asap|!!+)"#
        if !matches(of: urgentPattern, options: .caseInsensitive).isEmpty {
            isUrgent = true
            priority = .high
        }
        removeAll(matches(of: urgentPattern, options: .caseInsensitive))

        // 「不重要」必须先于「重要」处理，否则会被拆成「不」+「重要」
        if !matches(of: #"(低优先级|不重要|low priority)"#, options: .caseInsensitive).isEmpty {
            priority = .low
        }
        removeAll(matches(of: #"(低优先级|不重要|low priority)"#, options: .caseInsensitive))

        if !matches(of: #"(高优先级|最高优先级|重要|important)"#, options: .caseInsensitive).isEmpty {
            priority = .high
        }
        removeAll(matches(of: #"(高优先级|最高优先级|重要|important)"#, options: .caseInsensitive))

        if !matches(of: #"(中等优先级|中优先级|medium priority)"#, options: .caseInsensitive).isEmpty {
            priority = .medium
        }
        removeAll(matches(of: #"(中等优先级|中优先级|medium priority)"#, options: .caseInsensitive))
    }

    private func parseRecurrence() {
        // 每 N 天（「每3天」「每三天」「每隔两天」）：先于「每天」处理，否则「每3天」里的天会被漏掉。
        let intervalDayPattern = "每\\s*隔?\\s*\(numberToken)\\s*天"
        let intervalDayMatches = matches(of: intervalDayPattern)
        if let match = intervalDayMatches.first,
           let value = arabicNumberValue(capture(1, in: match)), (1...99).contains(value) {
            recurrence = RecurrenceRule(frequency: .daily, interval: value)
        }
        recordTokens(intervalDayMatches)
        removeAll(intervalDayMatches)

        // 每天 / 每日 / 每晚 / 天天：识别后同样记 token，
        // 否则「每天」会从标题里消失却不高亮，看起来就像没识别出来。
        let dailyPattern = #"(每天|每日|每晚|天天|daily)"#
        let dailyMatches = matches(of: dailyPattern, options: .caseInsensitive)
        if !dailyMatches.isEmpty {
            recurrence = RecurrenceRule(frequency: .daily)
        }
        recordTokens(dailyMatches)
        removeAll(dailyMatches)

        let workdayPattern = #"(每个工作日|工作日|weekdays)"#
        let workdayMatches = matches(of: workdayPattern, options: .caseInsensitive)
        if !workdayMatches.isEmpty {
            recurrence = RecurrenceRule(frequency: .weekly, weekdays: [2, 3, 4, 5, 6])
        }
        recordTokens(workdayMatches)
        removeAll(workdayMatches)

        // 「每周一」「每周一三五」「每个星期三」
        let weeklyPattern = "(每个|每|each\\s*|every\\s*)(周|星期|week)\\s*([一二三四五六日天1-7]{1,7})?"
        let weeklyMatches = matches(of: weeklyPattern, options: .caseInsensitive)
        if let match = weeklyMatches.first {
            let symbols = Array(capture(3, in: match))
            var days: [Int] = []
            for symbol in symbols {
                if let value = weekdayNumber(String(symbol)), !days.contains(value) {
                    days.append(value)
                }
            }
            recurrence = RecurrenceRule(frequency: .weekly, weekdays: days.sorted())
        }
        recordTokens(weeklyMatches)
        removeAll(weeklyMatches)

        // 「每月十五号」「每个月 3 日」「每月」
        let monthlyPattern = "每\\s*个?\\s*月\\s*\(numberToken)\\s*[号日]?"
        let monthlyMatches = matches(of: monthlyPattern)
        if let match = monthlyMatches.first,
           let day = arabicNumberValue(capture(1, in: match)),
           (1...31).contains(day) {
            recurrence = RecurrenceRule(frequency: .monthly, dayOfMonth: day)
        }
        recordTokens(monthlyMatches)
        removeAll(monthlyMatches)

        let monthOnlyPattern = #"(每个月|每月|monthly)"#
        let monthOnlyMatches = matches(of: monthOnlyPattern, options: .caseInsensitive)
        if !monthOnlyMatches.isEmpty, recurrence == nil {
            recurrence = RecurrenceRule(frequency: .monthly, dayOfMonth: calendar.component(.day, from: now))
        }
        recordTokens(monthOnlyMatches)
        removeAll(monthOnlyMatches)

        // 「每年」「每一年」
        let yearlyPattern = #"(每一年|每年|yearly)"#
        let yearlyMatches = matches(of: yearlyPattern, options: .caseInsensitive)
        if !yearlyMatches.isEmpty {
            recurrence = RecurrenceRule(frequency: .yearly)
        }
        recordTokens(yearlyMatches)
        removeAll(yearlyMatches)

        // 英文的每周（weekly）单独兜底，避免被「每周几」的模式吃掉。
        let weeklyWordPattern = #"(weekly)"#
        let weeklyWordMatches = matches(of: weeklyWordPattern, options: .caseInsensitive)
        if !weeklyWordMatches.isEmpty, recurrence == nil {
            recurrence = RecurrenceRule(frequency: .weekly)
        }
        recordTokens(weeklyWordMatches)
        removeAll(weeklyWordMatches)
    }

    private func parseRelativeDays() {
        let pattern = #"(今天|今日|明天|明日|后天|大后天|today|tomorrow)"#
        guard let match = matches(of: pattern, options: .caseInsensitive).first else { return }
        let token = capture(1, in: match).lowercased()
        let offset: Int
        switch token {
        case "今天", "今日", "today": offset = 0
        case "明天", "明日", "tomorrow": offset = 1
        case "后天": offset = 2
        default: offset = 3
        }
        let found = matches(of: pattern, options: .caseInsensitive)
        recordTokens(found)
        setDate(at: addingDays(offset, to: now), hour: 9)
        removeAll(found)
    }

    private func parseWeekdays() {
        let pattern = "(下下|下个|下)?(周|星期|week)([一二三四五六日天1-7])"
        guard let match = matches(of: pattern, options: .caseInsensitive).first else { return }
        let prefix = capture(1, in: match)
        guard let weekday = weekdayNumber(capture(3, in: match)) else { return }

        let base: Date
        if prefix == "下下" {
            base = addingDays(14, to: now)
        } else if prefix == "下" || prefix == "下个" {
            base = addingDays(7, to: now)
        } else {
            base = now
        }
        let found = matches(of: pattern, options: .caseInsensitive)
        recordTokens(found)
        setDate(at: nextWeekday(weekday, from: base, includeToday: true), hour: 9)
        removeAll(found)
    }

    private func parseAbsoluteDates() {
        // ① 「明年2月3日」「后年3月1号」「今年12月31日」：
        // 年份前缀必须先于后面的「2月3日」处理，否则前缀会被当成普通文字留在标题里、
        // 也没法高亮——之前「明年2月3日」只有「2月3日」变色就是这个原因。
        let yearPrefixPattern = "(明年|后年|今年|前年)"
        let yearPrefixedPattern = "\(yearPrefixPattern)\\s*(\(numberToken))\\s*[月/-]\\s*(\(numberToken))\\s*[日号]?"
        if let match = matches(of: yearPrefixedPattern).first,
           let month = arabicNumberValue(capture(2, in: match)),
           let day = arabicNumberValue(capture(3, in: match)),
           (1...12).contains(month), (1...31).contains(day) {
            let offset: Int
            switch capture(1, in: match) {
            case "明年": offset = 1
            case "后年": offset = 2
            case "前年": offset = -2
            default: offset = 0
            }
            var components = calendar.dateComponents([.year], from: now)
            components.year = (components.year ?? 0) + offset
            components.month = month
            components.day = day
            components.hour = 9
            if let date = calendar.date(from: components) {
                let found = matches(of: yearPrefixedPattern)
                recordTokens(found)
                setDate(at: date, hour: nil)
                removeAll(found)
                return
            }
        }

        // ② 「2026年11月30日」「二〇二六年十一月三十日」「2026-11-30」
        let fullPattern = "(\(numberToken))[年/-](\(numberToken))[月/-](\(numberToken))[日号]?"
        if let match = matches(of: fullPattern).first,
           let year = arabicNumberValue(capture(1, in: match)),
           let month = arabicNumberValue(capture(2, in: match)),
           let day = arabicNumberValue(capture(3, in: match)),
           (1...12).contains(month), (1...31).contains(day) {
            var components = DateComponents()
            components.year = year
            components.month = month
            components.day = day
            components.hour = 9
            if let date = calendar.date(from: components) {
                let found = matches(of: fullPattern)
                recordTokens(found)
                setDate(at: date, hour: nil)
                removeAll(found)
                return
            }
        }

        // ③ 「下个月16号」「下下个月3号」「这个月20号」「下个月」：
        // 只写月份偏移时按今天的日号；跨年交给 Calendar 处理。
        let monthOffsetPattern = "(下下个|下个|上个|这个|本)\\s*个?\\s*月\\s*(\(numberToken))?\\s*[日号]?"
        if let match = matches(of: monthOffsetPattern).first {
            let offset: Int
            switch capture(1, in: match) {
            case "下个": offset = 1
            case "下下个": offset = 2
            case "上个": offset = -1
            default: offset = 0
            }
            let dayRaw = capture(2, in: match)
            let day = arabicNumberValue(dayRaw) ?? calendar.component(.day, from: now)
            if (1...31).contains(day),
               let monthBase = calendar.date(byAdding: .month, value: offset, to: now) {
                var components = calendar.dateComponents([.year, .month], from: monthBase)
                components.day = day
                components.hour = 9
                if let date = calendar.date(from: components) {
                    let found = matches(of: monthOffsetPattern)
                    recordTokens(found)
                    setDate(at: date, hour: nil)
                    removeAll(found)
                    return
                }
            }
        }

        // ④ 「11月30日」「十一月五号」「11/30」
        let shortPattern = "(\(numberToken))\\s*[月/-]\\s*(\(numberToken))\\s*[日号]?"
        if let match = matches(of: shortPattern).first,
           let month = arabicNumberValue(capture(1, in: match)),
           let day = arabicNumberValue(capture(2, in: match)),
           (1...12).contains(month), (1...31).contains(day) {
            var components = calendar.dateComponents([.year], from: now)
            components.month = month
            components.day = day
            components.hour = 9
            var date = calendar.date(from: components)
            if let date0 = date, date0 < now.startOfDay {
                components.year = (components.year ?? 0) + 1
                date = calendar.date(from: components)
            }
            let found = matches(of: shortPattern)
            recordTokens(found)
            if let date { setDate(at: date, hour: nil) }
            removeAll(found)
            return
        }

        // ⑤ 只写日号：「16号」「30日」——本月；已经过去就落到下个月。
        let dayOnlyPattern = "(?<![0-9０-９月年/.-])(\(numberToken))\\s*[号日]"
        if let match = matches(of: dayOnlyPattern).first,
           let day = arabicNumberValue(capture(1, in: match)),
           (1...31).contains(day) {
            var components = calendar.dateComponents([.year, .month], from: now)
            components.day = day
            components.hour = 9
            var date = calendar.date(from: components)
            if let value = date, value < now.startOfDay,
               let nextMonth = calendar.date(byAdding: .month, value: 1, to: now) {
                components = calendar.dateComponents([.year, .month], from: nextMonth)
                components.day = day
                components.hour = 9
                date = calendar.date(from: components)
            }
            let found = matches(of: dayOnlyPattern)
            recordTokens(found)
            if let date { setDate(at: date, hour: nil) }
            removeAll(found)
        }
    }

    private func parseOffsets() {
        // 「五分钟后」「三个小时后」「半小时后」「一刻钟后」「两周以后」
        let pattern = "(半|一刻钟?|\(numberToken))\\s*个?\\s*(分钟|小时|钟头|天|周|星期)?[之以过]?后"
        guard let match = matches(of: pattern).first else { return }
        let raw = capture(1, in: match)
        let unit = capture(2, in: match)

        let minutes: Int
        switch raw {
        case "半":
            switch unit {
            case "分钟", "小时", "钟头": minutes = 30
            case "天": minutes = 720
            case "周", "星期": minutes = 5040
            default: minutes = 30
            }
        case "一刻", "一刻钟":
            minutes = 15
        default:
            guard let value = arabicNumberValue(raw) else { return }
            switch unit {
            case "分钟": minutes = value
            case "小时", "钟头": minutes = value * 60
            case "天": minutes = value * 1440
            case "周", "星期": minutes = value * 10080
            default: minutes = value
            }
        }

        let found = matches(of: pattern)
        recordTokens(found)
        if let date = calendar.date(byAdding: .minute, value: max(1, minutes), to: now) {
            setDate(at: date, hour: nil, preserveTime: true)
        }
        removeAll(found)
    }

    private func parseClockTime() {
        // 「上午9点」「下午三点半」「十点十五分」「晚上十点整」「三点一刻」
        let minuteToken = #"(?:[0-9０-９]{1,2}|[零〇一二两三四五六七八九十]{1,4}|半)"#
        let pattern = "(上午|早上|中午|下午|晚上|凌晨)?\\s*(\(clockToken))\\s*[:：点]\\s*(\(minuteToken))?\\s*(分|半|刻|整|钟)?"

        // 过滤误判：「有一点事」这类「一点」且无任何时间上下文的不当作时刻。
        let valid = matches(of: pattern).filter { match in
            let period = capture(1, in: match)
            let hourRaw = capture(2, in: match)
            let minuteRaw = capture(3, in: match)
            let suffix = capture(4, in: match)
            guard let hour = arabicNumberValue(hourRaw), (0...23).contains(hour) else { return false }
            let hasMinuteInfo = !minuteRaw.isEmpty || !suffix.isEmpty
            let hourIsArabic = Int(hourRaw) != nil
            if !hourIsArabic && hour == 1 && period.isEmpty && !hasMinuteInfo && !hasExplicitDate {
                return false
            }
            return true
        }
        guard let match = valid.first else {
            // 「早上」「中午」「下午」「晚上」这种只写时段、没写钟点的说法，给一个默认钟点。
            parseDayPeriod()
            return
        }

        let period = capture(1, in: match)
        let hourRaw = capture(2, in: match)
        let minuteRaw = capture(3, in: match)
        let suffix = capture(4, in: match)

        var hour = arabicNumberValue(hourRaw) ?? 9
        var minute = 0
        if minuteRaw == "半" {
            minute = 30
        } else if !minuteRaw.isEmpty, let value = arabicNumberValue(minuteRaw) {
            minute = min(59, value)
        }
        if suffix == "半" { minute = 30 }
        if suffix == "刻" {
            let quarters = minuteRaw.isEmpty ? 1 : (arabicNumberValue(minuteRaw) ?? 1)
            minute = min(59, quarters * 15)
        }

        if period == "下午" || period == "晚上" {
            if hour < 12 { hour += 12 }
        } else if period == "中午" {
            if hour < 11 { hour = 12 }
        } else if (period == "上午" || period == "早上") && hour == 12 {
            hour = 0
        }

        let base = dueDate ?? anchorBase
        var components = calendar.dateComponents([.year, .month, .day], from: base)
        components.hour = hour
        components.minute = minute
        var date = calendar.date(from: components)

        if date == nil || (date! < now && dueDate == nil && allowsForwardRoll) {
            components = calendar.dateComponents([.year, .month, .day], from: addingDays(1, to: base))
            components.hour = hour
            components.minute = minute
            date = calendar.date(from: components)
        }
        recordTokens(valid)
        if let date {
            dueDate = date
            hasExplicitDate = true
        }
        removeAll(valid)
    }

    /// 只写了时段、没写具体钟点：按日常习惯补一个默认时刻。
    /// 「早上」07:00、「中午」12:00、「下午」13:00、「晚上」20:00（傍晚 18:00 顺带一起）。
    /// 整段时段词也记成 token，输入完立刻高亮。
    private func parseDayPeriod() {
        let pattern = #"(早上|早晨|上午|中午|下午|傍晚|晚上|夜里)"#
        let found = matches(of: pattern)
        guard let match = found.first else { return }

        let hour: Int
        switch capture(1, in: match) {
        case "早上", "早晨", "上午": hour = 7
        case "中午": hour = 12
        case "下午": hour = 13
        case "傍晚": hour = 18
        default: hour = 20
        }

        // 已经有日期（「16号下午」）就只改小时；没有日期就从锚定日（没选就是今天）算，
        // 时间已过且锚定的就是今天时，顺延到明天。
        let base = dueDate ?? anchorBase
        var components = calendar.dateComponents([.year, .month, .day], from: base)
        components.hour = hour
        components.minute = 0
        var date = calendar.date(from: components)

        if date == nil || (date! < now && dueDate == nil && allowsForwardRoll) {
            components = calendar.dateComponents([.year, .month, .day], from: addingDays(1, to: base))
            components.hour = hour
            components.minute = 0
            date = calendar.date(from: components)
        }

        recordTokens(found)
        if let date {
            dueDate = date
            hasExplicitDate = true
        }
        removeAll(found)
    }

    // MARK: 工具

    /// 「没有写日期时，钟点应该落在哪一天」的基准。
    ///
    /// 有锚定日就用锚定日（日历里选中的那天），否则就是今天。
    /// 只取年月日：日历格子带过来的可能是 00:00，也可能带着格子里那个时间点，
    /// 一律归到当天零点，再由钟点覆盖时分。
    private var anchorBase: Date {
        guard let anchor else { return now }
        return calendar.startOfDay(for: anchor)
    }

    /// 钟点已经过去时，要不要顺延到第二天。
    ///
    /// 只有「本来就没有日期」时才顺延：锚定日在未来（比如选中 12.16 写「晚上9点」），
    /// 时间当然不算过去，绝不能给挪到 12.17 去；
    /// 锚定日就是今天时保留原来「今天这个点过了就顺延到明天」的手感。
    private var allowsForwardRoll: Bool {
        guard let anchor else { return true }
        return calendar.isDate(anchor, inSameDayAs: now)
    }

    private func setDate(at date: Date, hour: Int?, preserveTime: Bool = false) {
        var components = calendar.dateComponents([.year, .month, .day], from: date)
        if preserveTime {
            components = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        } else if let hour {
            components.hour = hour
            components.minute = 0
        } else if dueDate == nil {
            components.hour = 9
            components.minute = 0
        } else {
            let existing = calendar.dateComponents([.hour, .minute], from: dueDate!)
            components.hour = existing.hour
            components.minute = existing.minute
        }
        dueDate = calendar.date(from: components) ?? date
        hasExplicitDate = true
    }

    private func addingDays(_ days: Int, to date: Date) -> Date {
        calendar.date(byAdding: .day, value: days, to: date) ?? date
    }

    private func nextWeekday(_ weekday: Int, from date: Date, includeToday: Bool) -> Date {
        let current = calendar.component(.weekday, from: date)
        var delta = (weekday - current + 7) % 7
        if delta == 0 && !includeToday { delta = 7 }
        return addingDays(delta, to: date)
    }

    private func weekdayNumber(_ symbol: String) -> Int? {
        let map: [String: Int] = [
            "日": 1, "天": 1, "一": 2, "二": 3, "三": 4,
            "四": 5, "五": 6, "六": 7, "1": 2, "2": 3, "3": 4,
            "4": 5, "5": 6, "6": 7, "7": 1
        ]
        return map[symbol]
    }

    private func matches(of pattern: String, options: NSRegularExpression.Options = []) -> [NSTextCheckingResult] {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: options) else { return [] }
        let range = NSRange(text.startIndex..., in: text)
        return regex.matches(in: text, range: range)
    }

    private func capture(_ index: Int, in result: NSTextCheckingResult) -> String {
        guard index < result.numberOfRanges,
              let range = Range(result.range(at: index), in: text) else { return "" }
        return String(text[range])
    }

    private func recordTokens(_ results: [NSTextCheckingResult]) {
        for result in results {
            guard let range = Range(result.range, in: text) else { continue }
            let token = String(text[range])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !token.isEmpty, !dateTokens.contains(token) else { continue }
            dateTokens.append(token)
        }
    }

    private func removeAll(_ results: [NSTextCheckingResult]) {
        guard !results.isEmpty else { return }
        for result in results.reversed() {
            guard let range = Range(result.range, in: text) else { continue }
            text.removeSubrange(range)
        }
    }
}
