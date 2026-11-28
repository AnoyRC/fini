import FiniCore
import SwiftUI

/// The row of seven days under the Home header. Swipe sideways to change week.
struct WeekStrip: View {
    @Binding var selection: DayKey
    let today: DayKey

    @State private var visibleWeek: DayKey?
    private let firstWeekday = Calendar.current.firstWeekday

    /// Two years back and one year ahead, widened if the selection lies outside.
    private var weekStarts: [DayKey] {
        let base = today.startOfWeek(firstWeekday: firstWeekday)
        let selected = selection.startOfWeek(firstWeekday: firstWeekday)
        let offset = base.days(until: selected) / 7
        let lower = min(-104, offset - 4)
        let upper = max(52, offset + 4)
        return (lower...upper).map { base.adding(days: $0 * 7) }
    }

    var body: some View {
        ScrollView(.horizontal) {
            LazyHStack(spacing: 0) {
                ForEach(weekStarts, id: \.self) { weekStart in
                    HStack(spacing: 0) {
                        ForEach(0..<7, id: \.self) { offset in
                            dayCell(weekStart.adding(days: offset))
                        }
                    }
                    .padding(.horizontal, Theme.Space.m)
                    .containerRelativeFrame(.horizontal)
                }
            }
            .scrollTargetLayout()
        }
        .scrollTargetBehavior(.paging)
        // `.never` rather than `.hidden`: a Mac with a mouse attached shows
        // hidden indicators anyway.
        .scrollIndicators(.never)
        .scrollPosition(id: $visibleWeek)
        .frame(height: 64)
        .onAppear {
            visibleWeek = selection.startOfWeek(firstWeekday: firstWeekday)
        }
        .onChange(of: selection) { _, newValue in
            let week = newValue.startOfWeek(firstWeekday: firstWeekday)
            if week != visibleWeek {
                withAnimation(.snappy) { visibleWeek = week }
            }
        }
        .onChange(of: visibleWeek) { _, newValue in
            // Swiping to another week keeps the same weekday selected.
            guard let newValue, selection.startOfWeek(firstWeekday: firstWeekday) != newValue else { return }
            let offset = (selection.weekday - firstWeekday + 7) % 7
            selection = newValue.adding(days: offset)
        }
    }

    private func dayCell(_ day: DayKey) -> some View {
        let isSelected = day == selection
        let isToday = day == today
        return Button {
            withAnimation(.snappy(duration: 0.3)) { selection = day }
        } label: {
            VStack(spacing: 3) {
                Circle()
                    .fill(isToday && !isSelected ? Theme.accent : .clear)
                    .frame(width: 4, height: 4)
                Text("\(day.day)")
                    .font(.system(size: 19, weight: isSelected ? .bold : .semibold))
                    .foregroundStyle(isSelected ? Theme.textPrimary : Theme.textSecondary)
                Text(day.weekdayShort)
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(isSelected ? Theme.accent : Theme.textTertiary)
            }
            .frame(maxWidth: .infinity)
            .frame(height: 60)
            .background {
                if isSelected {
                    RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Theme.surface)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(day.weekdayName), \(day.monthAndDay)\(isToday ? ", today" : "")")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// The month grid shown in a floating card. Picking a day calls `onPick`.
struct CalendarCard: View {
    @Binding var selection: DayKey
    let today: DayKey
    /// `yyyymmdd` values of days that should carry a dot.
    var markedDays: Set<Int> = []
    var onPick: () -> Void = {}

    @State private var month: DayKey
    private let firstWeekday = Calendar.current.firstWeekday
    private let columns = Array(repeating: GridItem(.flexible(), spacing: 0), count: 7)

    init(selection: Binding<DayKey>, today: DayKey, markedDays: Set<Int> = [], onPick: @escaping () -> Void = {}) {
        self._selection = selection
        self.today = today
        self.markedDays = markedDays
        self.onPick = onPick
        self._month = State(initialValue: selection.wrappedValue.startOfMonth)
    }

    var body: some View {
        VStack(spacing: Theme.Space.l) {
            HStack(spacing: Theme.Space.s) {
                Text("\(Text(month.monthShort).foregroundStyle(Theme.textPrimary)) \(Text(String(month.year)).foregroundStyle(Theme.textSecondary))")
                    .font(.title3.weight(.semibold))
                    .contentTransition(.numericText())
                Spacer()
                PillButton(title: "", symbol: "chevron.left") { shift(-1) }
                    .accessibilityLabel("Previous month")
                PillButton(title: "Today") {
                    withAnimation(.snappy) {
                        month = today.startOfMonth
                        selection = today
                    }
                    onPick()
                }
                PillButton(title: "", symbol: "chevron.right") { shift(1) }
                    .accessibilityLabel("Next month")
            }

            HStack(spacing: 0) {
                ForEach(Array(weekdaySymbols.enumerated()), id: \.offset) { _, symbol in
                    Text(symbol)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(Theme.textTertiary)
                        .frame(maxWidth: .infinity)
                }
            }

            LazyVGrid(columns: columns, spacing: 2) {
                ForEach(0..<leadingBlanks, id: \.self) { _ in
                    Color.clear.frame(height: 44)
                }
                ForEach(1...DayKey.daysInMonth(year: month.year, month: month.month), id: \.self) { day in
                    dayCell(DayKey(year: month.year, month: month.month, day: day))
                }
            }
        }
        .padding(Theme.Space.xl)
    }

    private var weekdaySymbols: [String] {
        let symbols = Calendar.current.veryShortStandaloneWeekdaySymbols
        let shift = firstWeekday - 1
        return Array(symbols[shift...] + symbols[..<shift])
    }

    private var leadingBlanks: Int {
        (month.weekday - firstWeekday + 7) % 7
    }

    private func shift(_ months: Int) {
        withAnimation(.snappy) { month = month.adding(months: months) }
    }

    private func dayCell(_ day: DayKey) -> some View {
        let isToday = day == today
        let isSelected = day == selection
        return Button {
            selection = day
            onPick()
        } label: {
            ZStack {
                if isToday {
                    Circle().fill(Theme.accent)
                } else if isSelected {
                    Circle().fill(Theme.chip)
                }
                Text("\(day.day)")
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(isToday ? Color.white : Theme.textPrimary)
                if markedDays.contains(day.value), !isToday {
                    Circle()
                        .fill(Theme.textSecondary)
                        .frame(width: 4, height: 4)
                        .offset(y: 15)
                }
            }
            .frame(width: 40, height: 40)
            .frame(maxWidth: .infinity)
            .frame(height: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(day.monthAndDay)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
