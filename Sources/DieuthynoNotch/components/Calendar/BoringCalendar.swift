//
//  BoringCalendar.swift
//  boringNotch
//
//  Created by Harsh Vardhan  Goswami  on 08/09/24.
//

import AppKit
import Defaults
@preconcurrency import EventKit
import SwiftUI

private enum CalendarViewPalette {
    static let divider = Color.white.opacity(0.08)
    static let cardFill = Color.white.opacity(0.05)
    static let cardHoverFill = Color.white.opacity(0.09)
    static let cardBorder = Color.white.opacity(0.09)
    static let mutedText = Color.white.opacity(0.55)
    static let subtleText = Color.white.opacity(0.35)
}

// MARK: - Dedicated Calendar Notch Page

struct CalendarView: View {
    @EnvironmentObject var vm: BoringViewModel
    @Environment(\.openURL) private var openURL
    @ObservedObject private var calendarManager = CalendarManager.shared

    @Default(.hideCompletedReminders) private var hideCompletedReminders
    @Default(.hideAllDayEvents) private var hideAllDayEvents
    @Default(.autoScrollToNextEvent) private var autoScrollToNextEvent
    @Default(.showFullEventTitles) private var showFullEventTitles

    @State private var editorMode: CalendarEditorMode? = nil
    @State private var draft: CalendarEventDraft = CalendarEventDraft(forDay: Date(), defaultCalendarID: "")
    @State private var initialDraft: CalendarEventDraft = CalendarEventDraft(forDay: Date(), defaultCalendarID: "")
    @State private var isSaving: Bool = false
    @State private var editorError: String? = nil
    @State private var hoveredDay: Date? = nil

    private let monthColumnWidth: CGFloat = 356
    private let gridColumns = Array(repeating: GridItem(.flexible(), spacing: 3), count: 7)

    private var monthDays: [CalendarDayCellModel] {
        CalendarMonthGrid.monthDays(for: calendarManager.displayedMonth)
    }

    private var selectedDayEvents: [EventModel] {
        calendarManager.filteredEvents(for: calendarManager.selectedDate)
    }

    private var isViewingToday: Bool {
        let today = CalendarManager.startOfDay(Date())
        return Calendar.current.isDate(calendarManager.selectedDate, inSameDayAs: today)
            && CalendarMonthGrid.startOfMonth(for: today) == calendarManager.displayedMonth
    }

    var body: some View {
        HStack(spacing: 12) {
            monthColumn
                .frame(width: monthColumnWidth)
                .frame(maxHeight: .infinity)

            Rectangle()
                .fill(CalendarViewPalette.divider)
                .frame(width: 1)
                .padding(.vertical, 4)

            rightDetailColumn
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .padding(.horizontal, 4)
        .padding(.top, 2)
        .padding(.bottom, 4)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { keyboardShortcutButtons }
        .onHover { isHovering in
            vm.isHoveringCalendar = isHovering
        }
        .onAppear {
            calendarManager.handleTabOpened()
        }
        .onDisappear {
            vm.isHoveringCalendar = false
            closeEditor()
            calendarManager.endEditing()
        }
        .onChange(of: vm.notchState) { _, newState in
            if newState == .closed {
                closeEditor()
                calendarManager.endEditing()
            } else if newState == .open {
                calendarManager.handleTabOpened()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSMenu.didBeginTrackingNotification)) { _ in
            calendarManager.isMenuTracking = true
        }
        .onReceive(NotificationCenter.default.publisher(for: NSMenu.didEndTrackingNotification)) { _ in
            calendarManager.isMenuTracking = false
        }
    }

    // MARK: - Keyboard Shortcuts

    private var keyboardShortcutButtons: some View {
        ZStack {
            Button("New Event") {
                if editorMode == nil, !calendarManager.writableEventCalendars.isEmpty {
                    openCreateEditor(for: calendarManager.selectedDate)
                }
            }
            .keyboardShortcut("n", modifiers: .command)

            Button("Jump to Today") {
                if editorMode == nil {
                    calendarManager.jumpToToday()
                }
            }
            .keyboardShortcut("t", modifiers: .command)
        }
        .buttonStyle(.plain)
        .opacity(0)
        .frame(width: 0, height: 0)
        .accessibilityHidden(true)
    }

    // MARK: - Left Column: Month View

    private var monthColumn: some View {
        VStack(spacing: 8) {
            monthHeader
            weekdayHeaderRow
            monthGrid
            Spacer(minLength: 0)
        }
    }

    private var monthHeader: some View {
        HStack(spacing: 6) {
            Text(calendarManager.displayedMonth.formatted(.dateTime.month(.wide).year()))
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.white.opacity(0.95))
                .lineLimit(1)

            Spacer(minLength: 4)

            Button {
                calendarManager.jumpToToday()
                if case .create = editorMode {
                    draft.moveToDay(calendarManager.selectedDate)
                }
            } label: {
                Text("Today")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(isViewingToday ? .white.opacity(0.45) : .white.opacity(0.9))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3.5)
                    .background(
                        Capsule()
                            .fill(isViewingToday ? Color.white.opacity(0.05) : Color.effectiveAccent.opacity(0.24))
                            .overlay(
                                Capsule()
                                    .stroke(
                                        isViewingToday ? Color.white.opacity(0.07) : Color.effectiveAccent.opacity(0.5),
                                        lineWidth: 1
                                    )
                            )
                    )
            }
            .buttonStyle(.plain)
            .help("Jump to today (⌘T)")

            HStack(spacing: 3) {
                monthNavButton(systemName: "chevron.left", help: "Previous Month") {
                    calendarManager.shiftMonth(by: -1)
                }
                monthNavButton(systemName: "chevron.right", help: "Next Month") {
                    calendarManager.shiftMonth(by: 1)
                }
            }
        }
    }

    private func monthNavButton(systemName: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.white.opacity(0.82))
                .frame(width: 24, height: 22)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(Color.white.opacity(0.07))
                )
        }
        .buttonStyle(.plain)
        .help(help)
    }

    private var weekdayHeaderRow: some View {
        HStack(spacing: 3) {
            ForEach(Array(CalendarMonthGrid.weekdaySymbols().enumerated()), id: \.offset) { _, symbol in
                Text(symbol.uppercased())
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(CalendarViewPalette.mutedText)
                    .frame(maxWidth: .infinity)
            }
        }
    }

    private var monthGrid: some View {
        LazyVGrid(columns: gridColumns, spacing: 3) {
            ForEach(monthDays) { day in
                let isSelected = Calendar.current.isDate(day.date, inSameDayAs: calendarManager.selectedDate)
                let dayEvents = calendarManager.filteredEvents(for: day.date)

                CalendarDayCell(
                    day: day,
                    isSelected: isSelected,
                    isHovered: hoveredDay == day.date,
                    events: dayEvents
                ) {
                    handleDayClick(day.date)
                }
                .onHover { hovering in
                    if hovering {
                        hoveredDay = day.date
                    } else if hoveredDay == day.date {
                        hoveredDay = nil
                    }
                }
            }
        }
    }

    private func handleDayClick(_ date: Date) {
        calendarManager.selectDate(date)
        switch editorMode {
        case .create:
            draft.moveToDay(date)
            editorMode = .create(day: date)
        case .edit:
            if draft == initialDraft {
                closeEditor()
            }
        case .none:
            editorError = nil
        }
    }

    // MARK: - Right Column: Events List / Editor

    @ViewBuilder
    private var rightDetailColumn: some View {
        if calendarManager.calendarAuthorizationStatus == .denied
            || calendarManager.calendarAuthorizationStatus == .restricted
        {
            permissionDeniedState
        } else if let mode = editorMode {
            CalendarEventEditorView(
                mode: mode,
                draft: $draft,
                writableCalendars: calendarManager.writableEventCalendars,
                isSaving: isSaving,
                errorMessage: editorError,
                onSave: { span in
                    saveEditor(mode: mode, span: span)
                },
                onDelete: mode.existingEvent.map { event in
                    { span in
                        deleteEvent(event, span: span)
                    }
                },
                onCancel: closeEditor
            )
        } else {
            selectedDayEventsPane
        }
    }

    private var selectedDayEventsPane: some View {
        VStack(spacing: 8) {
            dayPaneHeader

            if let editorError {
                Text(editorError)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.orange)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            if calendarManager.calendarAuthorizationStatus == .notDetermined {
                permissionRequestState
            } else if selectedDayEvents.isEmpty {
                EmptyEventsView(
                    selectedDate: calendarManager.selectedDate,
                    canAddEvent: !calendarManager.writableEventCalendars.isEmpty,
                    onAddEvent: {
                        openCreateEditor(for: calendarManager.selectedDate)
                    }
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                dayEventsScrollList
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private var dayPaneHeader: some View {
        HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(calendarManager.selectedDate.formatted(.dateTime.weekday(.wide).month(.abbreviated).day()))
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.95))
                        .lineLimit(1)

                    if Calendar.current.isDateInToday(calendarManager.selectedDate) {
                        Text("Today")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(Color.effectiveAccent)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(
                                Capsule()
                                    .fill(Color.effectiveAccent.opacity(0.18))
                            )
                    }
                }

                let count = selectedDayEvents.count
                Text(count == 0 ? "No events" : (count == 1 ? "1 event" : "\(count) events"))
                    .font(.system(size: 10.5))
                    .foregroundStyle(CalendarViewPalette.mutedText)
            }

            Spacer(minLength: 4)

            Button {
                openCreateEditor(for: calendarManager.selectedDate)
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "plus")
                        .font(.system(size: 10, weight: .bold))
                    Text("New")
                        .font(.system(size: 11, weight: .semibold))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 10)
                .padding(.vertical, 4.5)
                .background(
                    Capsule()
                        .fill(
                            calendarManager.writableEventCalendars.isEmpty
                                ? Color.white.opacity(0.12)
                                : Color.effectiveAccent
                        )
                )
            }
            .buttonStyle(.plain)
            .disabled(calendarManager.writableEventCalendars.isEmpty)
            .help(
                calendarManager.writableEventCalendars.isEmpty
                    ? "No writable calendars available"
                    : "Add a new event (⌘N)"
            )
        }
    }

    private var dayEventsScrollList: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: false) {
                LazyVStack(spacing: 6) {
                    ForEach(selectedDayEvents, id: \.occurrenceID) { event in
                        CalendarDayEventRow(
                            event: event,
                            showFullTitle: showFullEventTitles,
                            onTap: {
                                if event.isEditable {
                                    openEditEditor(for: event)
                                } else if let url = event.calendarAppURL() {
                                    openURL(url)
                                }
                            },
                            onToggleReminder: { completed in
                                Task {
                                    await calendarManager.setReminderCompleted(
                                        reminderID: event.id,
                                        completed: completed
                                    )
                                }
                            },
                            onOpenInApp: {
                                if let url = event.calendarAppURL() {
                                    openURL(url)
                                }
                            },
                            onDeleteQuick: event.isEditable ? {
                                if event.hasRecurrenceRules {
                                    openEditEditor(for: event)
                                } else {
                                    deleteEvent(event, span: .thisEvent)
                                }
                            } : nil
                        )
                        .id(event.occurrenceID)
                    }
                }
                .padding(.bottom, 4)
            }
            .onAppear {
                scrollToRelevantEventIfNeeded(proxy: proxy)
            }
            .onChange(of: calendarManager.selectedDate) { _, _ in
                scrollToRelevantEventIfNeeded(proxy: proxy)
            }
        }
    }

    private func scrollToRelevantEventIfNeeded(proxy: ScrollViewProxy) {
        guard autoScrollToNextEvent,
              Calendar.current.isDateInToday(calendarManager.selectedDate) else { return }
        let now = Date()
        let upcoming = selectedDayEvents.first(where: { !$0.isAllDay && $0.end > now })
        let firstAllDay = selectedDayEvents.first(where: { $0.isAllDay })
        guard let target = upcoming ?? firstAllDay ?? selectedDayEvents.last else { return }
        Task { @MainActor in
            withTransaction(Transaction(animation: nil)) {
                proxy.scrollTo(target.occurrenceID, anchor: .top)
            }
        }
    }

    // MARK: - Permission States

    private var permissionRequestState: some View {
        VStack(spacing: 8) {
            Image(systemName: "calendar")
                .font(.system(size: 22))
                .foregroundStyle(CalendarViewPalette.mutedText)
            Text("Connect Your Calendar")
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(.white.opacity(0.92))
            Text("Grant Calendar access to view your monthly schedule and add or edit events.")
                .font(.system(size: 11))
                .foregroundStyle(CalendarViewPalette.mutedText)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 240)
            Button {
                Task {
                    await calendarManager.checkCalendarAuthorization()
                }
            } label: {
                Text("Allow Calendar Access")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 5)
                    .background(Capsule().fill(Color.effectiveAccent))
            }
            .buttonStyle(.plain)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var permissionDeniedState: some View {
        VStack(spacing: 8) {
            Image(systemName: "calendar.badge.exclamationmark")
                .font(.system(size: 22))
                .foregroundStyle(Color(red: 0.94, green: 0.52, blue: 0.48))
            Text("Calendar Access Denied")
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(.white.opacity(0.92))
            Text("Enable Calendar access in System Settings to view, add, and edit your events.")
                .font(.system(size: 11))
                .foregroundStyle(CalendarViewPalette.mutedText)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 240)
            Button {
                if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars") {
                    NSWorkspace.shared.open(url)
                }
            } label: {
                Text("Open Calendar Settings")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 5)
                    .background(Capsule().fill(Color.white.opacity(0.14)))
            }
            .buttonStyle(.plain)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Editor Lifecycle

    private func openCreateEditor(for day: Date) {
        guard let calendarID = calendarManager.preferredNewEventCalendarID else { return }
        let newDraft = CalendarEventDraft(forDay: day, defaultCalendarID: calendarID)
        draft = newDraft
        initialDraft = newDraft
        editorError = nil
        editorMode = .create(day: day)
        calendarManager.beginEditing()
    }

    private func openEditEditor(for event: EventModel) {
        let existingDraft = CalendarEventDraft(from: event)
        draft = existingDraft
        initialDraft = existingDraft
        editorError = nil
        editorMode = .edit(event: event)
        calendarManager.beginEditing()
    }

    private func closeEditor() {
        editorMode = nil
        editorError = nil
        isSaving = false
        calendarManager.endEditing()
    }

    private func saveEditor(mode: CalendarEditorMode, span: EKSpan) {
        guard !isSaving else { return }
        isSaving = true
        editorError = nil
        let draftSnapshot = draft

        Task {
            do {
                switch mode {
                case .create:
                    try await calendarManager.createEvent(draftSnapshot)
                case .edit(let event):
                    try await calendarManager.updateEvent(event, with: draftSnapshot, span: span)
                }
                closeEditor()
            } catch {
                isSaving = false
                editorError = error.localizedDescription
            }
        }
    }

    private func deleteEvent(_ event: EventModel, span: EKSpan) {
        guard !isSaving else { return }
        isSaving = true
        editorError = nil

        Task {
            do {
                try await calendarManager.deleteEvent(event, span: span)
                closeEditor()
            } catch {
                isSaving = false
                editorError = error.localizedDescription
            }
        }
    }
}

// MARK: - Month Grid Day Cell

private struct CalendarDayCell: View {
    let day: CalendarDayCellModel
    let isSelected: Bool
    let isHovered: Bool
    let events: [EventModel]
    let onSelect: () -> Void

    private var indicatorColors: [Color] {
        var seen: [String] = []
        var colors: [Color] = []
        for event in events {
            let key = event.calendar.id
            if !seen.contains(key) {
                seen.append(key)
                colors.append(Color(event.calendar.color))
            }
            if colors.count == 3 { break }
        }
        return colors
    }

    var body: some View {
        Button(action: onSelect) {
            VStack(spacing: 4) {
                ZStack {
                    if day.isToday {
                        Circle()
                            .fill(Color.effectiveAccent)
                            .frame(width: 22, height: 22)
                    }
                    Text("\(day.dayNumber)")
                        .font(.system(size: 11.5, weight: (day.isToday || isSelected) ? .semibold : .medium))
                        .foregroundStyle(dayTextColor)
                }
                .frame(height: 22)

                HStack(spacing: 2.5) {
                    if !indicatorColors.isEmpty {
                        ForEach(Array(indicatorColors.enumerated()), id: \.offset) { _, color in
                            Circle()
                                .fill(color.opacity(day.isInDisplayedMonth ? 0.95 : 0.45))
                                .frame(width: 4.5, height: 4.5)
                        }
                        if events.count > 3 {
                            Circle()
                                .fill(Color.white.opacity(day.isInDisplayedMonth ? 0.55 : 0.25))
                                .frame(width: 3.5, height: 3.5)
                        }
                    }
                }
                .frame(height: 5)
            }
            .frame(maxWidth: .infinity)
            .frame(height: 41)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(cellBackground)
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .stroke(cellBorder, lineWidth: isSelected ? 1.2 : 0.75)
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private var dayTextColor: Color {
        if day.isToday {
            return .white
        }
        if isSelected {
            return .white
        }
        return day.isInDisplayedMonth ? .white.opacity(0.9) : .white.opacity(0.28)
    }

    private var cellBackground: Color {
        if isSelected {
            return Color.effectiveAccent.opacity(0.24)
        }
        if isHovered {
            return Color.white.opacity(0.08)
        }
        return day.isInDisplayedMonth ? Color.white.opacity(0.03) : Color.clear
    }

    private var cellBorder: Color {
        if isSelected {
            return Color.effectiveAccent.opacity(0.75)
        }
        if isHovered {
            return Color.white.opacity(0.12)
        }
        return Color.clear
    }
}

// MARK: - Day Event Row

private struct CalendarDayEventRow: View {
    let event: EventModel
    let showFullTitle: Bool
    let onTap: () -> Void
    let onToggleReminder: (Bool) -> Void
    let onOpenInApp: () -> Void
    let onDeleteQuick: (() -> Void)?

    @State private var isHovered: Bool = false

    var body: some View {
        Button(action: onTap) {
            rowContent
                .padding(.horizontal, 9)
                .padding(.vertical, 7)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(isHovered ? CalendarViewPalette.cardHoverFill : CalendarViewPalette.cardFill)
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .stroke(
                                    isHovered ? Color.white.opacity(0.16) : CalendarViewPalette.cardBorder,
                                    lineWidth: 1
                                )
                        )
                )
                .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            isHovered = hovering
        }
        .contextMenu {
            if event.isEditable {
                Button("Edit Event") {
                    onTap()
                }
            }
            if event.calendarAppURL() != nil {
                Button(event.type.isReminder ? "Open in Reminders" : "Open in Calendar") {
                    onOpenInApp()
                }
            }
            if let onDeleteQuick {
                Divider()
                Button("Delete Event", role: .destructive) {
                    onDeleteQuick()
                }
            }
        }
    }

    @ViewBuilder
    private var rowContent: some View {
        if event.type.isReminder {
            let isCompleted: Bool = {
                if case .reminder(let completed) = event.type { return completed }
                return false
            }()

            HStack(spacing: 8) {
                ReminderToggle(
                    isOn: Binding(
                        get: { isCompleted },
                        set: { onToggleReminder($0) }
                    ),
                    color: Color(event.calendar.color)
                )

                VStack(alignment: .leading, spacing: 2) {
                    Text(event.title)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.white.opacity(0.94))
                        .strikethrough(isCompleted, color: .white.opacity(0.5))
                        .lineLimit(showFullTitle ? nil : 1)

                    Text(event.calendar.title)
                        .font(.system(size: 10))
                        .foregroundStyle(CalendarViewPalette.mutedText)
                        .lineLimit(1)
                }

                Spacer(minLength: 4)

                VStack(alignment: .trailing, spacing: 2) {
                    if event.isAllDay {
                        Text("All-day")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(.white.opacity(0.8))
                    } else {
                        Text(event.start, style: .time)
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(.white.opacity(0.85))
                    }
                    if isHovered {
                        Image(systemName: "arrow.up.right")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.5))
                    }
                }
            }
            .opacity(isCompleted ? 0.5 : 1.0)
        } else {
            HStack(alignment: .top, spacing: 8) {
                RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                    .fill(Color(event.calendar.color))
                    .frame(width: 3)
                    .frame(minHeight: 28)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 4) {
                        Text(event.title.isEmpty ? "(No Title)" : event.title)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.white.opacity(0.95))
                            .lineLimit(showFullTitle ? nil : 2)

                        if event.hasRecurrenceRules {
                            Image(systemName: "repeat")
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundStyle(CalendarViewPalette.mutedText)
                        }
                    }

                    HStack(spacing: 6) {
                        Text(event.calendar.title)
                            .font(.system(size: 10))
                            .foregroundStyle(CalendarViewPalette.mutedText)
                            .lineLimit(1)

                        if let location = event.location, !location.isEmpty {
                            Text("·")
                                .font(.system(size: 10))
                                .foregroundStyle(CalendarViewPalette.subtleText)
                            Text(location)
                                .font(.system(size: 10))
                                .foregroundStyle(CalendarViewPalette.mutedText)
                                .lineLimit(1)
                        }
                    }
                }

                Spacer(minLength: 4)

                VStack(alignment: .trailing, spacing: 2) {
                    if event.isAllDay {
                        Text("All-day")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(.white.opacity(0.85))
                            .lineLimit(1)
                    } else {
                        Text(event.start, style: .time)
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(.white.opacity(0.9))
                        Text(event.end, style: .time)
                            .font(.system(size: 10))
                            .foregroundStyle(CalendarViewPalette.mutedText)
                    }

                    if isHovered {
                        Image(systemName: event.isEditable ? "pencil" : "arrow.up.right")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(event.isEditable ? Color.effectiveAccent : .white.opacity(0.5))
                            .padding(.top, 1)
                    }
                }
                .frame(minWidth: 48, alignment: .trailing)
            }
            .opacity(
                event.eventStatus == .ended && Calendar.current.isDateInToday(event.start)
                    ? 0.62 : 1.0
            )
        }
    }
}

// MARK: - Empty Events & Reminder Toggle

struct EmptyEventsView: View {
    let selectedDate: Date
    var canAddEvent: Bool = false
    var onAddEvent: (() -> Void)? = nil

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: "calendar.badge.checkmark")
                .font(.system(size: 24))
                .foregroundStyle(CalendarViewPalette.mutedText)

            VStack(spacing: 2) {
                Text(Calendar.current.isDateInToday(selectedDate) ? "No events today" : "No events")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.92))
                Text(selectedDate.formatted(.dateTime.month(.wide).day()))
                    .font(.system(size: 11))
                    .foregroundStyle(CalendarViewPalette.mutedText)
            }

            if canAddEvent, let onAddEvent {
                Button(action: onAddEvent) {
                    HStack(spacing: 4) {
                        Image(systemName: "plus")
                            .font(.system(size: 10, weight: .bold))
                        Text("Add Event")
                            .font(.system(size: 11, weight: .semibold))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 5)
                    .background(
                        Capsule()
                            .fill(Color.white.opacity(0.12))
                            .overlay(
                                Capsule()
                                    .stroke(Color.white.opacity(0.14), lineWidth: 1)
                            )
                    )
                }
                .buttonStyle(.plain)
                .padding(.top, 2)
            }
        }
    }
}

struct ReminderToggle: View {
    @Binding var isOn: Bool
    var color: Color

    var body: some View {
        Button(action: {
            isOn.toggle()
        }) {
            ZStack {
                Circle()
                    .strokeBorder(color, lineWidth: 2)
                    .frame(width: 14, height: 14)
                if isOn {
                    Circle()
                        .fill(color)
                        .frame(width: 8, height: 8)
                }
                Circle()
                    .fill(Color.black.opacity(0.001))
                    .frame(width: 14, height: 14)
            }
        }
        .buttonStyle(PlainButtonStyle())
        .padding(0)
        .accessibilityLabel(isOn ? "Mark as incomplete" : "Mark as complete")
    }
}

#Preview {
    CalendarView()
        .frame(width: 700, height: 340)
        .background(.black)
        .environmentObject(BoringViewModel())
}
