//
//  CalendarMonthSupport.swift
//  boringNotch
//
//  Pure date math, month grid generation, event bucketing, and editable event draft
//  helpers for the dedicated Calendar notch page.
//

import Foundation

// MARK: - Month Grid Cell

struct CalendarDayCellModel: Equatable, Identifiable {
    let date: Date
    let dayNumber: Int
    let isInDisplayedMonth: Bool
    let isToday: Bool

    var id: Date { date }
}

// MARK: - Month Grid Helpers

enum CalendarMonthGrid {
    /// Fixed 6-week grid (42 cells) so month navigation never shifts vertical layout.
    static let cellCount = 42

    static func startOfMonth(for date: Date, calendar: Calendar = .current) -> Date {
        let components = calendar.dateComponents([.year, .month], from: date)
        return calendar.date(from: components) ?? calendar.startOfDay(for: date)
    }

    static func shiftMonth(_ month: Date, by offset: Int, calendar: Calendar = .current) -> Date {
        let base = startOfMonth(for: month, calendar: calendar)
        return calendar.date(byAdding: .month, value: offset, to: base) ?? base
    }

    /// Returns localized short weekday labels rotated to match `calendar.firstWeekday`.
    static func weekdaySymbols(calendar: Calendar = .current) -> [String] {
        let symbols = calendar.veryShortStandaloneWeekdaySymbols.count == 7
            ? calendar.shortStandaloneWeekdaySymbols
            : ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"]
        let startIndex = max(0, min(calendar.firstWeekday - 1, symbols.count - 1))
        return Array(symbols[startIndex...]) + Array(symbols[..<startIndex])
    }

    /// Generates the 42-day (6x7) grid covering `month`, including leading/trailing days.
    static func monthDays(
        for month: Date,
        today: Date = Date(),
        calendar: Calendar = .current
    ) -> [CalendarDayCellModel] {
        let monthStart = startOfMonth(for: month, calendar: calendar)
        let firstWeekdayOfMonth = calendar.component(.weekday, from: monthStart)
        let leadingOffset = (firstWeekdayOfMonth - calendar.firstWeekday + 7) % 7
        guard let gridStart = calendar.date(byAdding: .day, value: -leadingOffset, to: monthStart) else {
            return []
        }

        let displayedComponents = calendar.dateComponents([.year, .month], from: monthStart)

        return (0..<cellCount).compactMap { offset in
            guard let rawDay = calendar.date(byAdding: .day, value: offset, to: gridStart) else {
                return nil
            }
            let dayStart = calendar.startOfDay(for: rawDay)
            let dayComponents = calendar.dateComponents([.year, .month, .day], from: dayStart)
            let isInMonth = dayComponents.year == displayedComponents.year
                && dayComponents.month == displayedComponents.month
            let isToday = calendar.isDate(dayStart, inSameDayAs: today)

            return CalendarDayCellModel(
                date: dayStart,
                dayNumber: dayComponents.day ?? 1,
                isInDisplayedMonth: isInMonth,
                isToday: isToday
            )
        }
    }

    /// Inclusive start and exclusive end spanning all 42 visible cells of `month`.
    static func visibleDateRange(
        for month: Date,
        calendar: Calendar = .current
    ) -> (start: Date, end: Date) {
        let days = monthDays(for: month, calendar: calendar)
        guard let first = days.first?.date, let last = days.last?.date,
              let exclusiveEnd = calendar.date(byAdding: .day, value: 1, to: last)
        else {
            let start = startOfMonth(for: month, calendar: calendar)
            let end = calendar.date(byAdding: .month, value: 1, to: start) ?? start
            return (start, end)
        }
        return (first, exclusiveEnd)
    }

    /// Returns true if `event` overlaps the calendar day `[dayStart, nextDayStart)`.
    static func event(
        _ event: EventModel,
        occursOn dayStart: Date,
        calendar: Calendar = .current
    ) -> Bool {
        let normalizedDayStart = calendar.startOfDay(for: dayStart)
        guard let nextDayStart = calendar.date(byAdding: .day, value: 1, to: normalizedDayStart) else {
            return false
        }

        if event.end <= event.start {
            return event.start >= normalizedDayStart && event.start < nextDayStart
        }
        return event.start < nextDayStart && event.end > normalizedDayStart
    }

    /// Buckets `events` into each visible day (preserving multi-day spans) with all-day items first.
    static func bucketEventsByDay(
        _ events: [EventModel],
        days: [Date],
        calendar: Calendar = .current
    ) -> [Date: [EventModel]] {
        var result: [Date: [EventModel]] = [:]
        result.reserveCapacity(days.count)

        for day in days {
            let dayStart = calendar.startOfDay(for: day)
            let matching = events.filter { event($0, occursOn: dayStart, calendar: calendar) }
            if !matching.isEmpty {
                result[dayStart] = sortDayEvents(matching)
            }
        }
        return result
    }

    static func sortDayEvents(_ events: [EventModel]) -> [EventModel] {
        events.sorted { lhs, rhs in
            if lhs.isAllDay != rhs.isAllDay {
                return lhs.isAllDay && !rhs.isAllDay
            }
            if lhs.start != rhs.start {
                return lhs.start < rhs.start
            }
            return lhs.title.localizedCaseInsensitiveCompare(rhs.title) == .orderedAscending
        }
    }

    static func filteredEvents(
        _ events: [EventModel],
        hideCompletedReminders: Bool,
        hideAllDayEvents: Bool
    ) -> [EventModel] {
        events.filter { event in
            if case .reminder(let completed) = event.type {
                if completed && hideCompletedReminders {
                    return false
                }
            }
            if event.isAllDay && hideAllDayEvents {
                return false
            }
            return true
        }
    }
}

// MARK: - Editable Event Draft

struct CalendarEventDraft: Equatable {
    var title: String
    var calendarID: String
    var isAllDay: Bool
    var startDate: Date
    var endDate: Date
    var location: String
    var notes: String

    /// Creates a new-event draft for `day` starting at the next whole hour (if today) or 09:00.
    init(
        forDay day: Date,
        defaultCalendarID: String,
        now: Date = Date(),
        calendar: Calendar = .current
    ) {
        let dayStart = calendar.startOfDay(for: day)
        let defaultStart: Date
        if calendar.isDate(dayStart, inSameDayAs: now) {
            let currentHour = calendar.component(.hour, from: now)
            let nextHour = min(currentHour + 1, 23)
            defaultStart = calendar.date(bySettingHour: nextHour, minute: 0, second: 0, of: dayStart) ?? dayStart
        } else {
            defaultStart = calendar.date(bySettingHour: 9, minute: 0, second: 0, of: dayStart) ?? dayStart
        }
        let defaultEnd = calendar.date(byAdding: .hour, value: 1, to: defaultStart) ?? defaultStart

        self.title = ""
        self.calendarID = defaultCalendarID
        self.isAllDay = false
        self.startDate = defaultStart
        self.endDate = defaultEnd
        self.location = ""
        self.notes = ""
    }

    /// Creates an editable draft from an existing `EventModel`, preserving inclusive all-day spans.
    init(from event: EventModel, calendar: Calendar = .current) {
        self.title = event.title
        self.calendarID = event.calendar.id
        self.isAllDay = event.isAllDay
        self.location = event.location ?? ""
        self.notes = event.notes ?? ""

        if event.isAllDay {
            let startDay = calendar.startOfDay(for: event.start)
            let rawEndDay: Date
            if event.end > event.start && calendar.startOfDay(for: event.end) == event.end {
                // Midnight-bounded exclusive end (e.g. Dec 17 00:00 -> Dec 18 00:00):
                // subtract 1 second so the inclusive end date stays on Dec 17.
                let adjusted = event.end.addingTimeInterval(-1)
                rawEndDay = calendar.startOfDay(for: adjusted)
            } else {
                rawEndDay = calendar.startOfDay(for: event.end)
            }
            self.startDate = startDay
            self.endDate = max(startDay, rawEndDay)
        } else {
            self.startDate = event.start
            self.endDate = max(event.start, event.end)
        }
    }

    var trimmedTitle: String {
        title.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var trimmedLocation: String? {
        let trimmed = location.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    var trimmedNotes: String? {
        let trimmed = notes.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    var isValid: Bool {
        !trimmedTitle.isEmpty && !calendarID.isEmpty && normalizedEndDate() >= normalizedStartDate()
    }

    /// Normalized start date ready for EventKit (`startOfDay` when all-day).
    func normalizedStartDate(calendar: Calendar = .current) -> Date {
        isAllDay ? calendar.startOfDay(for: startDate) : startDate
    }

    /// Normalized end date ready for EventKit (inclusive `startOfDay` when all-day, >= startDate).
    func normalizedEndDate(calendar: Calendar = .current) -> Date {
        if isAllDay {
            let startDay = calendar.startOfDay(for: startDate)
            let endDay = calendar.startOfDay(for: endDate)
            return max(startDay, endDay)
        }
        return max(startDate, endDate)
    }

    /// Updates `startDate` while preserving the existing event duration.
    mutating func updateStartDate(_ newStart: Date) {
        let duration = max(0, endDate.timeIntervalSince(startDate))
        startDate = newStart
        endDate = newStart.addingTimeInterval(duration)
    }

    /// Updates `endDate`, clamping so it never precedes `startDate`.
    mutating func updateEndDate(_ newEnd: Date) {
        endDate = max(startDate, newEnd)
    }

    /// Moves the draft to another calendar day while preserving time-of-day and duration.
    mutating func moveToDay(_ newDay: Date, calendar: Calendar = .current) {
        let targetDayStart = calendar.startOfDay(for: newDay)
        let duration = max(0, endDate.timeIntervalSince(startDate))
        // Keep the clock time: the elapsed offset differs from it on DST change days.
        let time = calendar.dateComponents([.hour, .minute, .second], from: startDate)
        let newStart = calendar.date(
            bySettingHour: time.hour ?? 0,
            minute: time.minute ?? 0,
            second: time.second ?? 0,
            of: targetDayStart
        ) ?? targetDayStart
        startDate = newStart
        endDate = newStart.addingTimeInterval(duration)
    }

    /// Switches between all-day and timed modes cleanly.
    mutating func setAllDay(_ allDay: Bool, calendar: Calendar = .current) {
        guard allDay != isAllDay else { return }
        isAllDay = allDay
        if allDay {
            let startDay = calendar.startOfDay(for: startDate)
            let endDay = calendar.startOfDay(for: endDate)
            startDate = startDay
            endDate = max(startDay, endDay)
        } else {
            let startDay = calendar.startOfDay(for: startDate)
            let timedStart = calendar.date(bySettingHour: 9, minute: 0, second: 0, of: startDay) ?? startDay
            startDate = timedStart
            endDate = calendar.date(byAdding: .hour, value: 1, to: timedStart) ?? timedStart
        }
    }
}
