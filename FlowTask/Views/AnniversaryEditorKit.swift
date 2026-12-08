import SwiftUI

// MARK: - 类型分段

/// 新建 / 编辑纪念日顶部的「纪念日 · 生日 · 倒计时日」切换。
///
/// 用自己画的胶囊而不是 `Picker(.segmented)`：系统分段控件选中态是灰底，
/// 在深色页面上几乎看不出差别，而且换项是硬切。这里高亮块用 `matchedGeometryEffect`
/// 跟着手指滑过去，和参考里那种「白色小胶囊在三个词之间移动」一样。
struct AnniversaryKindSegment: View {
    @Binding var selection: AnniversaryKind

    @Namespace private var highlight

    var body: some View {
        HStack(spacing: 4) {
            ForEach(AnniversaryKind.allCases) { kind in
                Button {
                    guard kind != selection else { return }
                    withAnimation(.snappy(duration: 0.26, extraBounce: 0.08)) {
                        selection = kind
                    }
                    SoundLibrary.impact(.light)
                } label: {
                    Text(kind.title)
                        .font(.system(size: 14, weight: selection == kind ? .semibold : .regular))
                        .foregroundStyle(selection == kind ? Color.primary : Color.secondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .background {
                            if selection == kind {
                                RoundedRectangle(cornerRadius: 9, style: .continuous)
                                    .fill(Color.primary.opacity(0.11))
                                    .matchedGeometryEffect(id: "kind", in: highlight)
                            }
                        }
                        .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selection == kind ? [.isSelected] : [])
            }
        }
        .padding(3)
        .background(
            Color.primary.opacity(0.055),
            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
        )
    }
}

// MARK: - 日期行

/// 「2026 年 · 12 月 · 4 日」三个小胶囊，点一下打开日期面板。
///
/// 参考里就是拆成三颗的：比一整行 `DatePicker` 更容易看出「这是哪一年」，
/// 也顺便把「公历 / 农历」两套选法的入口放在同一个面板里。
struct AnniversaryDateRow: View {
    let date: Date
    /// 按农历记录时，第三颗胶囊换成「初五」这种写法。
    let isLunar: Bool
    let onTap: () -> Void

    private var parts: (year: Int, month: Int, day: Int) {
        if isLunar {
            let value = LunarCalendar.components(of: date)
            let year = Calendar(identifier: .gregorian).component(.year, from: date)
            return (year, value.month, value.day)
        }
        let calendar = Calendar(identifier: .gregorian)
        return (
            calendar.component(.year, from: date),
            calendar.component(.month, from: date),
            calendar.component(.day, from: date)
        )
    }

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 8) {
                capsule("\(parts.year)", unit: "年")
                capsule(isLunar ? LunarCalendar.monthName(parts.month) : "\(parts.month)", unit: isLunar ? "" : "月")
                capsule(isLunar ? LunarCalendar.dayName(parts.day) : "\(parts.day)", unit: isLunar ? "" : "日")
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func capsule(_ value: String, unit: String) -> some View {
        HStack(spacing: 1) {
            Text(value)
                .font(.system(size: 15, weight: .semibold, design: .rounded))
                .foregroundStyle(.primary)
            if !unit.isEmpty {
                Text(unit)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(
            Color.primary.opacity(0.07),
            in: RoundedRectangle(cornerRadius: 9, style: .continuous)
        )
    }
}

// MARK: - 日期面板

/// 日期选择面板：上面一段「公历 / 农历」，下面各自一套选法。
///
/// - 公历：月历网格，点一格就选上，下面的确认条显示完整日期；
/// - 农历：年 / 月 / 日 三列滚轮，选完换算成对应的公历那天。
///
/// 两套都改的是同一个 `date`，所以来回切换不会丢选择。
struct AnniversaryDateSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme

    @Binding var date: Date
    /// 面板里选「按农历」时，把结果回写给编辑器。
    @Binding var isLunar: Bool

    @State private var mode: Mode = .solar
    @State private var month: Date = Date()
    @State private var lunarYear: Int = 0
    @State private var lunarMonth: Int = 1
    @State private var lunarDay: Int = 1

    private enum Mode: String, CaseIterable, Identifiable {
        case solar
        case lunar
        var id: String { rawValue }
        var title: String { self == .solar ? "公历" : "农历" }
    }

    private var calendar: Calendar {
        var value = Calendar(identifier: .gregorian)
        value.locale = Date.chineseLocale
        value.timeZone = .current
        return value
    }

    private let weekdays = ["一", "二", "三", "四", "五", "六", "日"]

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("历法", selection: $mode) {
                    ForEach(Mode.allCases) { item in
                        Text(item.title).tag(item)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 16)
                .padding(.top, 10)
                .onChange(of: mode) { _, newValue in
                    if newValue == .lunar { syncLunarFromDate() }
                }

                Group {
                    switch mode {
                    case .solar: solarPicker
                    case .lunar: lunarPicker
                    }
                }
                .transition(.opacity)
                .animation(.easeInOut(duration: 0.18), value: mode)

                Spacer(minLength: 0)
            }
            .background { AppBackgroundFill() }
            .navigationTitle("选日期")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") {
                        if mode == .lunar {
                            applyLunar()
                            isLunar = true
                        }
                        dismiss()
                    }
                    .fontWeight(.semibold)
                }
            }
            .onAppear {
                month = date
                mode = isLunar ? .lunar : .solar
                syncLunarFromDate()
            }
        }
        .presentationDetents([.medium, .large])
    }

    // MARK: 公历

    private var solarPicker: some View {
        VStack(spacing: 12) {
            HStack {
                Button {
                    shiftMonth(-1)
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 15, weight: .semibold))
                }
                .buttonStyle(.plain)

                Spacer(minLength: 0)

                Text("\(month.yearText)年\(month.monthText)月")
                    .font(.system(size: 16, weight: .semibold))
                    .contentTransition(.numericText())

                Spacer(minLength: 0)

                Button {
                    shiftMonth(1)
                } label: {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 15, weight: .semibold))
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 20)
            .padding(.top, 14)

            HStack(spacing: 0) {
                ForEach(weekdays, id: \.self) { day in
                    Text(day)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                }
            }
            .padding(.horizontal, 12)

            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 0), count: 7), spacing: 4) {
                ForEach(Array(daysInMonth().enumerated()), id: \.offset) { _, day in
                    if let day {
                        dayCell(day)
                    } else {
                        Color.clear.frame(height: 38)
                    }
                }
            }
            .padding(.horizontal, 12)

            HStack(spacing: 10) {
                Button {
                    withAnimation(.snappy) {
                        date = calendar.startOfDay(for: Date())
                        month = date
                    }
                } label: {
                    Text("回到今天")
                        .font(.footnote.weight(.semibold))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(Color.primary.opacity(0.07), in: Capsule())
                }
                .buttonStyle(.plain)

                Spacer(minLength: 0)

                Text(date.chineseYearMonthDay)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .contentTransition(.numericText())
            }
            .padding(.horizontal, 20)
            .padding(.top, 4)
        }
    }

    private func dayCell(_ day: Date) -> some View {
        let selected = calendar.isDate(day, inSameDayAs: date)
        let isToday = calendar.isDateInToday(day)
        let lunar = day.lunarText

        return Button {
            withAnimation(.snappy(duration: 0.18)) {
                date = calendar.date(
                    bySettingHour: calendar.component(.hour, from: date),
                    minute: 0, second: 0, of: day
                ) ?? day
            }
            SoundLibrary.impact(.light)
        } label: {
            VStack(spacing: 1) {
                Text("\(calendar.component(.day, from: day))")
                    .font(.system(size: 16, weight: selected ? .bold : .regular, design: .rounded))
                    .foregroundStyle(selected ? Color.white : Color.primary)
                Text(lunar)
                    .font(.system(size: 8))
                    .foregroundStyle(selected ? Color.white.opacity(0.85) : Color.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
            }
            .frame(maxWidth: .infinity)
            .frame(height: 38)
            .background {
                if selected {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color.accentColor)
                } else if isToday {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Color.accentColor.opacity(0.5), lineWidth: 1)
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    /// 前面补空位、后面补齐 6 行，避免换月时高度跳。
    private func daysInMonth() -> [Date?] {
        guard let interval = calendar.dateInterval(of: .month, for: month),
              let firstWeekday = calendar.dateComponents([.weekday], from: interval.start).weekday
        else { return [] }

        // 周一开头：weekday 1 是周日
        let leading = (firstWeekday + 5) % 7
        var cells: [Date?] = Array(repeating: nil, count: leading)
        let dayCount = calendar.range(of: .day, in: .month, for: month)?.count ?? 30
        for offset in 0..<dayCount {
            cells.append(calendar.date(byAdding: .day, value: offset, to: interval.start))
        }
        while cells.count < 42 { cells.append(nil) }
        return Array(cells.prefix(42))
    }

    private func shiftMonth(_ delta: Int) {
        withAnimation(.snappy(duration: 0.22)) {
            month = calendar.date(byAdding: .month, value: delta, to: month) ?? month
        }
    }

    // MARK: 农历

    private var lunarPicker: some View {
        VStack(spacing: 8) {
            HStack(spacing: 0) {
                Picker("年", selection: $lunarYear) {
                    ForEach(1901...2049, id: \.self) { year in
                        Text("\(String(year))年").tag(year)
                    }
                }
                .pickerStyle(.wheel)
                .frame(maxWidth: .infinity)

                Picker("月", selection: $lunarMonth) {
                    ForEach(1...12, id: \.self) { month in
                        Text(LunarCalendar.monthName(month)).tag(month)
                    }
                }
                .pickerStyle(.wheel)
                .frame(maxWidth: .infinity)

                Picker("日", selection: $lunarDay) {
                    ForEach(1...30, id: \.self) { day in
                        Text(LunarCalendar.dayName(day)).tag(day)
                    }
                }
                .pickerStyle(.wheel)
                .frame(maxWidth: .infinity)
            }
            .frame(height: 190)
            // 只在农历这一档才回写日期：从公历切回来看一眼时不该把日期改掉。
            .onChange(of: lunarYear) { _, _ in if mode == .lunar { applyLunar() } }
            .onChange(of: lunarMonth) { _, _ in if mode == .lunar { applyLunar() } }
            .onChange(of: lunarDay) { _, _ in if mode == .lunar { applyLunar() } }

            HStack {
                Text("每年按农历落在公历的不同天")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
                Text(date.chineseYearMonthDay)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 20)
        }
        .padding(.top, 6)
    }

    private func syncLunarFromDate() {
        let value = LunarCalendar.components(of: date)
        lunarYear = calendar.component(.year, from: date)
        lunarMonth = value.month
        lunarDay = value.day
    }

    /// 农历月 / 日 → 公历那一天。从「当年 1 月 1 日」往后扫，
    /// 农历一年最多 384 天，扫满 400 天一定命中，不用自己算闰月。
    private func applyLunar() {
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = .current
        guard let anchor = gregorian.date(from: DateComponents(year: lunarYear, month: 1, day: 1)) else {
            return
        }
        if let resolved = LunarCalendar.date(
            lunarMonth: lunarMonth,
            lunarDay: lunarDay,
            onOrAfter: anchor,
            hour: gregorian.component(.hour, from: date)
        ) {
            date = resolved
            month = resolved
        }
    }
}

// MARK: - 小工具

private extension Date {
    var yearText: String { "\(Calendar(identifier: .gregorian).component(.year, from: self))" }
    var monthText: String { "\(Calendar(identifier: .gregorian).component(.month, from: self))" }
}
