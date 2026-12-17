import AppKit
import Foundation
import XCTest
@testable import DieuthynoNotch

final class CalendarMonthTests: XCTestCase {
    private var utcCalendar: Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        cal.firstWeekday = 2 // Monday
        return cal
    }

    private func makeDate(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 0, _ minute: Int = 0) -> Date {
        let components = DateComponents(
            calendar: utcCalendar,
            timeZone: utcCalendar.timeZone,
            year: year,
            month: month,
            day: day,
            hour: hour,
            minute: minute
        )
        return utcCalendar.date(from: components)!
    }

    private func makeCalendarModel(
        id: String = "cal-1",
        title: String = "Work",
        isSubscribed: Bool = false,
        isReminder: Bool = false,
        allowsContentModifications: Bool = true
    ) -> CalendarModel {
        CalendarModel(
            id: id,
            account: "iCloud",
            title: title,
            color: .systemBlue,
            isSubscribed: isSubscribed,
            isReminder: isReminder,
            allowsContentModifications: allowsContentModifications
        )
    }

    private func makeEvent(
        id: String = "evt-1",
        start: Date,
        end: Date,
        title: String = "Meeting",
        isAllDay: Bool = false,
        type: EventType = .event(.accepted),
        calendar: CalendarModel? = nil,
        hasRecurrenceRules: Bool = false
    ) -> EventModel {
        EventModel(
            id: id,
            eventIdentifier: id,
            occurrenceDate: start,
            start: start,
            end: end,
            title: title,
            location: nil,
            notes: nil,
            url: nil,
            isAllDay: isAllDay,
            type: type,
            calendar: calendar ?? makeCalendarModel(),
            participants: [],
            timeZone: utcCalendar.timeZone,
            hasRecurrenceRules: hasRecurrenceRules,
            priority: nil
        )
    }

    func testMonthGridAlwaysProduces42DaysRespectingFirstWeekday() {
        let cal = utcCalendar // Monday first
        // December 2026 starts on Tuesday Dec 1 -> leading cell should be Monday Nov 30.
        let dec2026 = makeDate(2026, 12, 17)
        let days = CalendarMonthGrid.monthDays(for: dec2026, today: dec2026, calendar: cal)

        XCTAssertEqual(days.count, 42)
        XCTAssertEqual(days.first?.date, makeDate(2026, 11, 30))
        XCTAssertEqual(days.first?.isInDisplayedMonth, false)
        XCTAssertEqual(days[1].date, makeDate(2026, 12, 1))
        XCTAssertEqual(days[1].isInDisplayedMonth, true)

        let todayCell = days.first(where: \.isToday)
        XCTAssertEqual(todayCell?.date, makeDate(2026, 12, 17))
        XCTAssertEqual(todayCell?.dayNumber, 17)

        let range = CalendarMonthGrid.visibleDateRange(for: dec2026, calendar: cal)
        XCTAssertEqual(range.start, makeDate(2026, 11, 30))
        XCTAssertEqual(range.end, makeDate(2027, 1, 11))
    }

    func testEventBucketingHandlesMultiDayAndMidnightEndedAllDayEvents() {
        let cal = utcCalendar
        let dec17 = makeDate(2026, 12, 17)
        let dec18 = makeDate(2026, 12, 18)
        let dec19 = makeDate(2026, 12, 19)

        let midnightEndedAllDay = makeEvent(
            id: "allday-1",
            start: dec17,
            end: dec18, // exact midnight next day
            title: "Holiday",
            isAllDay: true
        )
        let multiDay = makeEvent(
            id: "multi-1",
            start: makeDate(2026, 12, 17, 22, 0),
            end: makeDate(2026, 12, 18, 2, 0),
            title: "Overnight Deploy"
        )
        let morningMeeting = makeEvent(
            id: "timed-1",
            start: makeDate(2026, 12, 17, 9, 0),
            end: makeDate(2026, 12, 17, 10, 0),
            title: "Standup"
        )
        let zeroDuration = makeEvent(
            id: "zero-1",
            start: makeDate(2026, 12, 19, 15, 0),
            end: makeDate(2026, 12, 19, 15, 0),
            title: "Milestone"
        )

        let bucketed = CalendarMonthGrid.bucketEventsByDay(
            [multiDay, morningMeeting, midnightEndedAllDay, zeroDuration],
            days: [dec17, dec18, dec19],
            calendar: cal
        )

        // All-day comes first on Dec 17, followed by chronological timed events.
        XCTAssertEqual(bucketed[dec17]?.map(\.id), ["allday-1", "timed-1", "multi-1"])
        // Midnight-ended all-day event on Dec 17 must NOT bleed into Dec 18.
        XCTAssertEqual(bucketed[dec18]?.map(\.id), ["multi-1"])
        // Zero-duration event lands only on its own day.
        XCTAssertEqual(bucketed[dec19]?.map(\.id), ["zero-1"])
    }

    func testEventDraftPreservesDurationAndHandlesAllDayRoundTrip() {
        let cal = utcCalendar
        let dec17 = makeDate(2026, 12, 17)
        let dec18 = makeDate(2026, 12, 18)

        var draft = CalendarEventDraft(
            forDay: dec17,
            defaultCalendarID: "cal-1",
            now: makeDate(2026, 12, 17, 14, 20),
            calendar: cal
        )
        XCTAssertEqual(draft.startDate, makeDate(2026, 12, 17, 15, 0))
        XCTAssertEqual(draft.endDate, makeDate(2026, 12, 17, 16, 0))
        XCTAssertFalse(draft.isValid) // empty title

        draft.title = "  Dentist  "
        XCTAssertTrue(draft.isValid)
        XCTAssertEqual(draft.trimmedTitle, "Dentist")

        // Moving start preserves 1-hour duration.
        draft.updateStartDate(makeDate(2026, 12, 17, 17, 30))
        XCTAssertEqual(draft.endDate, makeDate(2026, 12, 17, 18, 30))

        // Moving to another day preserves time-of-day and duration.
        draft.moveToDay(dec18, calendar: cal)
        XCTAssertEqual(draft.startDate, makeDate(2026, 12, 18, 17, 30))
        XCTAssertEqual(draft.endDate, makeDate(2026, 12, 18, 18, 30))

        // Midnight-ended single-day all-day event round-trips to the same single day.
        let allDayEvent = makeEvent(
            id: "allday-single",
            start: dec17,
            end: dec18,
            title: "Day Off",
            isAllDay: true
        )
        let allDayDraft = CalendarEventDraft(from: allDayEvent, calendar: cal)
        XCTAssertTrue(allDayDraft.isAllDay)
        XCTAssertEqual(allDayDraft.normalizedStartDate(calendar: cal), dec17)
        XCTAssertEqual(allDayDraft.normalizedEndDate(calendar: cal), dec17)
    }

    func testEventEditabilityAndOccurrenceID() {
        let writableCal = makeCalendarModel(id: "writable", isSubscribed: false, allowsContentModifications: true)
        let readOnlyCal = makeCalendarModel(id: "readonly", isSubscribed: false, allowsContentModifications: false)
        let subscribedCal = makeCalendarModel(id: "sub", isSubscribed: true, allowsContentModifications: true)

        let editable = makeEvent(start: makeDate(2026, 12, 17, 9), end: makeDate(2026, 12, 17, 10), calendar: writableCal)
        let readOnly = makeEvent(start: makeDate(2026, 12, 17, 9), end: makeDate(2026, 12, 17, 10), calendar: readOnlyCal)
        let subscribed = makeEvent(start: makeDate(2026, 12, 17, 9), end: makeDate(2026, 12, 17, 10), calendar: subscribedCal)
        let birthday = makeEvent(start: makeDate(2026, 12, 17), end: makeDate(2026, 12, 18), isAllDay: true, type: .birthday, calendar: writableCal)
        let reminder = makeEvent(start: makeDate(2026, 12, 17, 9), end: makeDate(2026, 12, 18), type: .reminder(completed: false), calendar: writableCal)

        XCTAssertTrue(editable.isEditable)
        XCTAssertFalse(readOnly.isEditable)
        XCTAssertFalse(subscribed.isEditable)
        XCTAssertFalse(birthday.isEditable)
        XCTAssertFalse(reminder.isEditable)

        // Two occurrences of the same recurring event get distinct occurrenceIDs.
        let occ1 = makeEvent(id: "rec-1", start: makeDate(2026, 12, 17, 9), end: makeDate(2026, 12, 17, 10), hasRecurrenceRules: true)
        let occ2 = makeEvent(id: "rec-1", start: makeDate(2026, 12, 24, 9), end: makeDate(2026, 12, 24, 10), hasRecurrenceRules: true)
        XCTAssertNotEqual(occ1.occurrenceID, occ2.occurrenceID)
    }

    func testCalendarNotchSizingExpandsBeyondDefaultNotch() {
        XCTAssertGreaterThan(calendarOpenNotchSize.width, openNotchSize.width)
        XCTAssertGreaterThan(calendarOpenNotchSize.height, maxOpenNotchHeight)
        XCTAssertGreaterThanOrEqual(windowSize.width, calendarOpenNotchSize.width)
        XCTAssertGreaterThanOrEqual(windowSize.height, calendarOpenNotchSize.height + shadowPadding)
    }
}
