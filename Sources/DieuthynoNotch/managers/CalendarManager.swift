//
//  CalendarManager.swift
//  boringNotch
//
//  Created by Harsh Vardhan  Goswami  on 08/09/24.
//

import Defaults
@preconcurrency import EventKit
import SwiftUI
import OSLog
import DieuthynoCore

// MARK: - CalendarManager

@MainActor
class CalendarManager: ObservableObject {
    static let shared = CalendarManager()

    @Published var displayedMonth: Date
    @Published var selectedDate: Date
    @Published var events: [EventModel] = []
    @Published var monthEvents: [EventModel] = []
    @Published var eventsByDay: [Date: [EventModel]] = [:]
    @Published var allCalendars: [CalendarModel] = []
    @Published var eventCalendars: [CalendarModel] = []
    @Published var reminderLists: [CalendarModel] = []
    @Published var selectedCalendarIDs: Set<String> = []
    @Published var defaultEventCalendarID: String?
    @Published var calendarAuthorizationStatus: EKAuthorizationStatus = .notDetermined
    @Published var reminderAuthorizationStatus: EKAuthorizationStatus = .notDetermined
    @Published var isEditingEvent: Bool = false
    @Published var isMenuTracking: Bool = false

    private var selectedCalendars: [CalendarModel] = []
    private let calendarService = CalendarService()
    private var monthRefreshGeneration: Int = 0

    private var eventStoreChangedObserver: NSObjectProtocol?
    private var dayChangedObserver: NSObjectProtocol?
    private var timeZoneChangedObserver: NSObjectProtocol?

    var isKeepingNotchOpen: Bool {
        isEditingEvent || isMenuTracking
    }

    var writableEventCalendars: [CalendarModel] {
        let writable = eventCalendars.filter { $0.allowsContentModifications && !$0.isSubscribed }
        return writable.sorted { lhs, rhs in
            let lhsSelected = selectedCalendarIDs.contains(lhs.id)
            let rhsSelected = selectedCalendarIDs.contains(rhs.id)
            if lhsSelected != rhsSelected {
                return lhsSelected && !rhsSelected
            }
            return lhs.title.localizedCaseInsensitiveCompare(rhs.title) == .orderedAscending
        }
    }

    var preferredNewEventCalendarID: String? {
        let writable = writableEventCalendars
        if let defaultID = defaultEventCalendarID,
           writable.contains(where: { $0.id == defaultID }) {
            return defaultID
        }
        return writable.first?.id
    }

    private init() {
        let today = CalendarManager.startOfDay(Date())
        self.selectedDate = today
        self.displayedMonth = CalendarMonthGrid.startOfMonth(for: today)
        self.calendarAuthorizationStatus = EKEventStore.authorizationStatus(for: .event)
        self.reminderAuthorizationStatus = EKEventStore.authorizationStatus(for: .reminder)
        setupEventStoreChangedObserver()
        setupCalendarEnvironmentObservers()
        Task {
            await reloadCalendarAndReminderLists()
            await refreshMonthEvents()
        }
    }

    deinit {
        if let observer = eventStoreChangedObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        if let observer = dayChangedObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        if let observer = timeZoneChangedObserver {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    private func setupEventStoreChangedObserver() {
        eventStoreChangedObserver = NotificationCenter.default.addObserver(
            forName: .EKEventStoreChanged,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                await self.reloadCalendarAndReminderLists()
                await self.refreshMonthEvents()
            }
        }
    }

    private func setupCalendarEnvironmentObservers() {
        let refreshForDateChange: @Sendable (Notification) -> Void = { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let today = CalendarManager.startOfDay(Date())
                if !self.isEditingEvent {
                    self.selectedDate = today
                    self.displayedMonth = CalendarMonthGrid.startOfMonth(for: today)
                }
                await self.refreshMonthEvents()
            }
        }
        dayChangedObserver = NotificationCenter.default.addObserver(
            forName: .NSCalendarDayChanged,
            object: nil,
            queue: .main,
            using: refreshForDateChange
        )
        timeZoneChangedObserver = NotificationCenter.default.addObserver(
            forName: .NSSystemTimeZoneDidChange,
            object: nil,
            queue: .main,
            using: refreshForDateChange
        )
    }

    // MARK: - Authorization & Calendar Lists

    func reloadCalendarAndReminderLists() async {
        let all = await calendarService.calendars()
        self.eventCalendars = all.filter { !$0.isReminder }
        self.reminderLists = all.filter { $0.isReminder }
        self.allCalendars = all
        self.defaultEventCalendarID = await calendarService.defaultEventCalendarID()
        updateSelectedCalendars()
    }

    func checkCalendarAuthorization() async {
        let status = EKEventStore.authorizationStatus(for: .event)
        DieuthynoLog.notch.debug("Current calendar authorization status: \(String(describing: status), privacy: .public)")
        self.calendarAuthorizationStatus = status

        switch status {
        case .notDetermined:
            guard let granted = try? await calendarService.requestAccess(to: .event) else {
                self.calendarAuthorizationStatus = .notDetermined
                return
            }
            self.calendarAuthorizationStatus = granted ? .fullAccess : .denied
            if granted {
                await reloadCalendarAndReminderLists()
                await refreshMonthEvents()
            }
        case .restricted, .denied:
            NSLog("Calendar access denied or restricted")
        case .fullAccess:
            await reloadCalendarAndReminderLists()
            await refreshMonthEvents()
        case .writeOnly:
            NSLog("Calendar write only")
        @unknown default:
            DieuthynoLog.notch.warning("Unknown authorization status")
        }
    }

    func checkReminderAuthorization() async {
        let status = EKEventStore.authorizationStatus(for: .reminder)
        DieuthynoLog.notch.debug("Current reminder authorization status: \(String(describing: status), privacy: .public)")
        self.reminderAuthorizationStatus = status

        switch status {
        case .notDetermined:
            guard let granted = try? await calendarService.requestAccess(to: .reminder) else {
                self.reminderAuthorizationStatus = .notDetermined
                return
            }
            self.reminderAuthorizationStatus = granted ? .fullAccess : .denied
            if granted {
                await reloadCalendarAndReminderLists()
                await refreshMonthEvents()
            }
        case .restricted, .denied:
            NSLog("Reminder access denied or restricted")
        case .fullAccess:
            await reloadCalendarAndReminderLists()
            await refreshMonthEvents()
        case .writeOnly:
            NSLog("Reminder write only")
        @unknown default:
            DieuthynoLog.notch.warning("Unknown authorization status")
        }
    }

    func updateSelectedCalendars() {
        switch Defaults[.calendarSelectionState] {
        case .all:
            selectedCalendarIDs = Set(allCalendars.map { $0.id })
        case .selected(let identifiers):
            selectedCalendarIDs = identifiers
        }
        selectedCalendars = allCalendars.filter { selectedCalendarIDs.contains($0.id) }
    }

    func getCalendarSelected(_ calendar: CalendarModel) -> Bool {
        selectedCalendarIDs.contains(calendar.id)
    }

    func setCalendarSelected(_ calendar: CalendarModel, isSelected: Bool) async {
        var selectionState = Defaults[.calendarSelectionState]

        switch selectionState {
        case .all:
            if !isSelected {
                let identifiers = Set(allCalendars.map { $0.id }).subtracting([calendar.id])
                selectionState = .selected(identifiers)
            }

        case .selected(var identifiers):
            if isSelected {
                identifiers.insert(calendar.id)
            } else {
                identifiers.remove(calendar.id)
            }

            selectionState =
                identifiers.isEmpty
                ? .all : identifiers.count == allCalendars.count ? .all : .selected(identifiers)
        }

        Defaults[.calendarSelectionState] = selectionState
        updateSelectedCalendars()
        await refreshMonthEvents()
    }

    // MARK: - Navigation & Month Fetching

    static func startOfDay(_ date: Date) -> Date {
        Calendar.current.startOfDay(for: date)
    }

    func handleTabOpened() {
        calendarAuthorizationStatus = EKEventStore.authorizationStatus(for: .event)
        reminderAuthorizationStatus = EKEventStore.authorizationStatus(for: .reminder)
        Task {
            if calendarAuthorizationStatus == .notDetermined {
                await checkCalendarAuthorization()
            } else {
                await reloadCalendarAndReminderLists()
                await refreshMonthEvents()
            }
        }
    }

    func selectDate(_ date: Date) {
        let dayStart = Self.startOfDay(date)
        selectedDate = dayStart
        let targetMonth = CalendarMonthGrid.startOfMonth(for: dayStart)
        if targetMonth != displayedMonth {
            displayedMonth = targetMonth
            Task {
                await refreshMonthEvents()
            }
        } else {
            events = eventsByDay[dayStart] ?? []
        }
    }

    func shiftMonth(by offset: Int) {
        let newMonth = CalendarMonthGrid.shiftMonth(displayedMonth, by: offset)
        displayedMonth = newMonth
        let today = Self.startOfDay(Date())
        if CalendarMonthGrid.startOfMonth(for: today) == newMonth {
            selectedDate = today
        } else {
            selectedDate = newMonth
        }
        Task {
            await refreshMonthEvents()
        }
    }

    func jumpToToday() {
        let today = Self.startOfDay(Date())
        let currentMonth = CalendarMonthGrid.startOfMonth(for: today)
        selectedDate = today
        if displayedMonth != currentMonth {
            displayedMonth = currentMonth
            Task {
                await refreshMonthEvents()
            }
        } else {
            events = eventsByDay[today] ?? []
        }
    }

    func refreshMonthEvents() async {
        monthRefreshGeneration &+= 1
        let generation = monthRefreshGeneration
        let targetMonth = displayedMonth
        let range = CalendarMonthGrid.visibleDateRange(for: targetMonth)
        let days = CalendarMonthGrid.monthDays(for: targetMonth).map(\.date)
        let calendarIDs = selectedCalendars.map(\.id)

        let fetched = await calendarService.events(
            from: range.start,
            to: range.end,
            calendars: calendarIDs
        )
        guard generation == monthRefreshGeneration else { return }

        self.monthEvents = fetched
        self.eventsByDay = CalendarMonthGrid.bucketEventsByDay(fetched, days: days)
        self.events = self.eventsByDay[Self.startOfDay(self.selectedDate)] ?? []
    }

    func filteredEvents(for day: Date) -> [EventModel] {
        let raw = eventsByDay[Self.startOfDay(day)] ?? []
        return CalendarMonthGrid.filteredEvents(
            raw,
            hideCompletedReminders: Defaults[.hideCompletedReminders],
            hideAllDayEvents: Defaults[.hideAllDayEvents]
        )
    }

    // MARK: - Event & Reminder Mutations

    func createEvent(_ draft: CalendarEventDraft) async throws {
        _ = try await calendarService.createEvent(draft)
        let targetDay = Self.startOfDay(draft.normalizedStartDate())
        selectedDate = targetDay
        displayedMonth = CalendarMonthGrid.startOfMonth(for: targetDay)
        await ensureCalendarVisibleIfNeeded(calendarID: draft.calendarID)
        await refreshMonthEvents()
    }

    func updateEvent(_ event: EventModel, with draft: CalendarEventDraft, span: EKSpan) async throws {
        try await calendarService.updateEvent(event, with: draft, span: span)
        let targetDay = Self.startOfDay(draft.normalizedStartDate())
        selectedDate = targetDay
        displayedMonth = CalendarMonthGrid.startOfMonth(for: targetDay)
        await ensureCalendarVisibleIfNeeded(calendarID: draft.calendarID)
        await refreshMonthEvents()
    }

    func deleteEvent(_ event: EventModel, span: EKSpan) async throws {
        try await calendarService.deleteEvent(event, span: span)
        await refreshMonthEvents()
    }

    func setReminderCompleted(reminderID: String, completed: Bool) async {
        await calendarService.setReminderCompleted(reminderID: reminderID, completed: completed)
        await refreshMonthEvents()
    }

    /// If the user saves an event into a calendar that is currently unchecked in Settings,
    /// ensure it becomes visible so their newly created/moved event appears immediately.
    private func ensureCalendarVisibleIfNeeded(calendarID: String) async {
        if !selectedCalendarIDs.contains(calendarID),
           let calendar = allCalendars.first(where: { $0.id == calendarID }) {
            await setCalendarSelected(calendar, isSelected: true)
        }
    }

    // MARK: - Editing & Key Focus State

    func beginEditing() {
        isEditingEvent = true
        NotificationCenter.default.post(
            name: .omniaKeyInputChanged,
            object: nil,
            userInfo: ["enabled": true, "makeKey": true]
        )
    }

    func endEditing() {
        if isEditingEvent {
            isEditingEvent = false
        }
        isMenuTracking = false
    }
}
