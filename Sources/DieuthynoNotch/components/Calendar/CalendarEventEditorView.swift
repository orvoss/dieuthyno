//
//  CalendarEventEditorView.swift
//  boringNotch
//
//  Inline Add / Edit event form for the right-hand pane of the Calendar notch tab.
//

import AppKit
@preconcurrency import EventKit
import SwiftUI

enum CalendarEditorMode: Equatable {
    case create(day: Date)
    case edit(event: EventModel)

    var isEditingExisting: Bool {
        if case .edit = self { return true }
        return false
    }

    var existingEvent: EventModel? {
        if case .edit(let event) = self { return event }
        return nil
    }
}

struct CalendarEventEditorView: View {
    @Environment(\.openURL) private var openURL

    let mode: CalendarEditorMode
    @Binding var draft: CalendarEventDraft
    let writableCalendars: [CalendarModel]
    let isSaving: Bool
    let errorMessage: String?
    let onSave: (EKSpan) -> Void
    let onDelete: ((EKSpan) -> Void)?
    let onCancel: () -> Void

    @State private var titleFocusToken: Int = 0
    @State private var recurrenceSpan: EKSpan = .thisEvent
    @State private var confirmingDelete: Bool = false

    private var selectedCalendar: CalendarModel? {
        writableCalendars.first(where: { $0.id == draft.calendarID }) ?? writableCalendars.first
    }

    private var showsRecurrenceScope: Bool {
        mode.existingEvent?.hasRecurrenceRules == true
    }

    var body: some View {
        VStack(spacing: 8) {
            editorHeader

            if let errorMessage, !errorMessage.isEmpty {
                errorBanner(errorMessage)
            }

            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: 7) {
                    titleFieldCard
                    calendarPickerCard
                    scheduleCard

                    if showsRecurrenceScope {
                        recurrenceScopeCard
                    }

                    locationFieldCard
                    notesFieldCard

                    if case .edit(let event) = mode {
                        editFooterActions(for: event)
                    }
                }
                .padding(.bottom, 4)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onAppear {
            confirmingDelete = false
            recurrenceSpan = .thisEvent
            if !mode.isEditingExisting {
                titleFocusToken &+= 1
            }
        }
        .onChange(of: mode) { _, newMode in
            confirmingDelete = false
            recurrenceSpan = .thisEvent
            if !newMode.isEditingExisting {
                titleFocusToken &+= 1
            }
        }
    }

    // MARK: - Header

    private var editorHeader: some View {
        HStack(spacing: 8) {
            Button(action: onCancel) {
                HStack(spacing: 3) {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 10, weight: .semibold))
                    Text("Back")
                        .font(.system(size: 11, weight: .medium))
                }
                .foregroundStyle(.white.opacity(0.75))
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(
                    Capsule()
                        .fill(Color.white.opacity(0.08))
                )
            }
            .buttonStyle(.plain)
            .keyboardShortcut(.cancelAction)

            Spacer(minLength: 4)

            Text(mode.isEditingExisting ? "Edit Event" : "New Event")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.white.opacity(0.95))
                .lineLimit(1)

            Spacer(minLength: 4)

            Button {
                onSave(recurrenceSpan)
            } label: {
                HStack(spacing: 4) {
                    if isSaving {
                        ProgressView()
                            .controlSize(.mini)
                            .scaleEffect(0.7)
                    }
                    Text(isSaving ? "Saving…" : "Save")
                        .font(.system(size: 11, weight: .semibold))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 11)
                .padding(.vertical, 4)
                .background(
                    Capsule()
                        .fill(draft.isValid && !isSaving ? Color.effectiveAccent : Color.white.opacity(0.14))
                )
            }
            .buttonStyle(.plain)
            .disabled(!draft.isValid || isSaving)
        }
    }

    // MARK: - Error Banner

    private func errorBanner(_ message: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 10.5))
                .foregroundStyle(Color(red: 0.94, green: 0.44, blue: 0.46))
            Text(message)
                .font(.system(size: 10.5))
                .foregroundStyle(.white.opacity(0.9))
                .lineLimit(2)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(Color(red: 0.92, green: 0.32, blue: 0.36).opacity(0.18))
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .stroke(Color(red: 0.92, green: 0.32, blue: 0.36).opacity(0.4), lineWidth: 1)
                )
        )
    }

    // MARK: - Form Cards

    private var titleFieldCard: some View {
        CalendarTextField(
            text: $draft.title,
            placeholder: "Event title",
            fontSize: 12.5,
            fontWeight: .medium,
            focusToken: titleFocusToken,
            onSubmit: {
                if draft.isValid && !isSaving {
                    onSave(recurrenceSpan)
                }
            },
            onEscape: onCancel
        )
        .frame(height: 20)
        .padding(.horizontal, 9)
        .padding(.vertical, 7)
        .background(fieldCardBackground)
    }

    private var calendarPickerCard: some View {
        HStack(spacing: 8) {
            Text("Calendar")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.white.opacity(0.55))

            Spacer(minLength: 4)

            if writableCalendars.isEmpty {
                Text("No writable calendars")
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.4))
            } else {
                Menu {
                    ForEach(writableCalendars) { calendar in
                        Button {
                            draft.calendarID = calendar.id
                        } label: {
                            HStack {
                                Text(calendar.title)
                                if !calendar.account.isEmpty && calendar.account != "Other" {
                                    Text("(\(calendar.account))")
                                }
                                if calendar.id == draft.calendarID {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(selectedCalendar.map { Color($0.color) } ?? Color.effectiveAccent)
                            .frame(width: 8, height: 8)
                        Text(selectedCalendar?.title ?? "Select Calendar")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.white.opacity(0.92))
                            .lineLimit(1)
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.system(size: 8.5, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.45))
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3.5)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(Color.white.opacity(0.08))
                    )
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
        .background(fieldCardBackground)
    }

    private var scheduleCard: some View {
        VStack(spacing: 0) {
            HStack {
                Text("All-day")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.white.opacity(0.82))
                Spacer()
                Toggle(
                    "",
                    isOn: Binding(
                        get: { draft.isAllDay },
                        set: { newValue in
                            draft.setAllDay(newValue)
                        }
                    )
                )
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.mini)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 6)

            Divider()
                .overlay(Color.white.opacity(0.07))

            HStack(spacing: 8) {
                Text("Starts")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.white.opacity(0.55))
                Spacer(minLength: 4)
                DatePicker(
                    "",
                    selection: Binding(
                        get: { draft.startDate },
                        set: { draft.updateStartDate($0) }
                    ),
                    displayedComponents: draft.isAllDay ? [.date] : [.date, .hourAndMinute]
                )
                .labelsHidden()
                .datePickerStyle(.field)
                .controlSize(.small)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 5)

            Divider()
                .overlay(Color.white.opacity(0.07))

            HStack(spacing: 8) {
                Text("Ends")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.white.opacity(0.55))
                Spacer(minLength: 4)
                DatePicker(
                    "",
                    selection: Binding(
                        get: { draft.endDate },
                        set: { draft.updateEndDate($0) }
                    ),
                    in: draft.startDate...,
                    displayedComponents: draft.isAllDay ? [.date] : [.date, .hourAndMinute]
                )
                .labelsHidden()
                .datePickerStyle(.field)
                .controlSize(.small)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
        }
        .background(fieldCardBackground)
    }

    private var recurrenceScopeCard: some View {
        HStack(spacing: 6) {
            Image(systemName: "repeat")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.white.opacity(0.55))
            Text("Apply to")
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(.white.opacity(0.6))
            Spacer(minLength: 4)
            HStack(spacing: 2) {
                scopePill(title: "This Event", span: .thisEvent)
                scopePill(title: "Future", span: .futureEvents)
            }
            .padding(2)
            .background(
                Capsule()
                    .fill(Color.white.opacity(0.07))
            )
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .background(fieldCardBackground)
    }

    private func scopePill(title: String, span: EKSpan) -> some View {
        let selected = recurrenceSpan == span
        return Button {
            recurrenceSpan = span
        } label: {
            Text(title)
                .font(.system(size: 10, weight: selected ? .semibold : .medium))
                .foregroundStyle(selected ? .white : .white.opacity(0.6))
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(
                    Capsule()
                        .fill(selected ? Color.effectiveAccent.opacity(0.85) : Color.clear)
                )
        }
        .buttonStyle(.plain)
    }

    private var locationFieldCard: some View {
        HStack(spacing: 7) {
            Image(systemName: "mappin.and.ellipse")
                .font(.system(size: 10.5))
                .foregroundStyle(.white.opacity(0.45))
                .frame(width: 14)

            CalendarTextField(
                text: $draft.location,
                placeholder: "Location",
                fontSize: 11.5,
                onSubmit: {
                    if draft.isValid && !isSaving {
                        onSave(recurrenceSpan)
                    }
                },
                onEscape: onCancel
            )
            .frame(height: 18)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
        .background(fieldCardBackground)
    }

    private var notesFieldCard: some View {
        HStack(alignment: .top, spacing: 7) {
            Image(systemName: "note.text")
                .font(.system(size: 10.5))
                .foregroundStyle(.white.opacity(0.45))
                .frame(width: 14)
                .padding(.top, 2)

            CalendarTextField(
                text: $draft.notes,
                placeholder: "Notes",
                fontSize: 11.5,
                allowsMultiline: true,
                onEscape: onCancel
            )
            .frame(minHeight: 38, maxHeight: 68)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
        .background(fieldCardBackground)
    }

    private func editFooterActions(for event: EventModel) -> some View {
        HStack(spacing: 8) {
            if let url = event.calendarAppURL() {
                Button {
                    openURL(url)
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.up.right.square")
                            .font(.system(size: 10, weight: .medium))
                        Text("Calendar App")
                            .font(.system(size: 10.5, weight: .medium))
                    }
                    .foregroundStyle(.white.opacity(0.65))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(Color.white.opacity(0.06))
                    )
                }
                .buttonStyle(.plain)
            }

            Spacer(minLength: 4)

            if let onDelete {
                if confirmingDelete {
                    Button("Cancel") {
                        confirmingDelete = false
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.white.opacity(0.7))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)

                    Button {
                        onDelete(recurrenceSpan)
                    } label: {
                        Text(isSaving ? "Deleting…" : "Confirm Delete")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .background(
                                Capsule()
                                    .fill(Color(red: 0.88, green: 0.28, blue: 0.32))
                            )
                    }
                    .buttonStyle(.plain)
                    .disabled(isSaving)
                } else {
                    Button {
                        confirmingDelete = true
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "trash")
                                .font(.system(size: 10, weight: .medium))
                            Text("Delete")
                                .font(.system(size: 10.5, weight: .medium))
                        }
                        .foregroundStyle(Color(red: 0.94, green: 0.44, blue: 0.46))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(Color(red: 0.92, green: 0.32, blue: 0.36).opacity(0.14))
                        )
                    }
                    .buttonStyle(.plain)
                    .disabled(isSaving)
                }
            }
        }
        .padding(.top, 2)
    }

    private var fieldCardBackground: some View {
        RoundedRectangle(cornerRadius: 8, style: .continuous)
            .fill(Color.white.opacity(0.05))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(Color.white.opacity(0.09), lineWidth: 1)
            )
    }
}

// MARK: - AppKit TextField for Non-Activating Notch Panel

struct CalendarTextField: NSViewRepresentable {
    @Binding var text: String
    let placeholder: String
    var fontSize: CGFloat = 12
    var fontWeight: NSFont.Weight = .regular
    var allowsMultiline: Bool = false
    var focusToken: Int = 0
    var onSubmit: () -> Void = {}
    var onEscape: () -> Void = {}

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeNSView(context: Context) -> FocusableCalendarTextField {
        let field = FocusableCalendarTextField()
        field.delegate = context.coordinator
        field.isBordered = false
        field.isBezeled = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = NSFont.systemFont(ofSize: fontSize, weight: fontWeight)
        field.textColor = NSColor.white.withAlphaComponent(0.95)
        field.placeholderAttributedString = NSAttributedString(
            string: placeholder,
            attributes: [
                .foregroundColor: NSColor.white.withAlphaComponent(0.36),
                .font: NSFont.systemFont(ofSize: fontSize, weight: .regular),
            ]
        )
        if allowsMultiline {
            field.cell?.usesSingleLineMode = false
            field.cell?.wraps = true
            field.cell?.isScrollable = false
            field.lineBreakMode = .byWordWrapping
            field.maximumNumberOfLines = 0
        } else {
            field.cell?.usesSingleLineMode = true
            field.cell?.wraps = false
            field.cell?.isScrollable = true
        }
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.stringValue = text
        context.coordinator.lastFocusToken = focusToken
        if focusToken > 0 {
            Task { @MainActor [weak field] in
                try? await Task.sleep(for: .milliseconds(80))
                field?.focusInsideNotchPanel()
            }
        }
        return field
    }

    func updateNSView(_ nsView: FocusableCalendarTextField, context: Context) {
        context.coordinator.parent = self
        if nsView.stringValue != text {
            nsView.stringValue = text
        }
        if focusToken != context.coordinator.lastFocusToken {
            context.coordinator.lastFocusToken = focusToken
            Task { @MainActor [weak nsView] in
                try? await Task.sleep(for: .milliseconds(80))
                nsView?.focusInsideNotchPanel()
            }
        }
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: CalendarTextField
        var lastFocusToken: Int = 0

        init(_ parent: CalendarTextField) {
            self.parent = parent
        }

        func controlTextDidChange(_ obj: Notification) {
            guard let field = obj.object as? NSTextField else { return }
            let newValue = field.stringValue
            if parent.text != newValue {
                parent.text = newValue
            }
        }

        func controlTextDidBeginEditing(_ obj: Notification) {
            if let field = obj.object as? FocusableCalendarTextField,
               let editor = field.currentEditor() as? NSTextView {
                editor.insertionPointColor = NSColor.effectiveAccent
            }
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            switch commandSelector {
            case #selector(NSResponder.insertNewline(_:)):
                if parent.allowsMultiline {
                    textView.insertNewlineIgnoringFieldEditor(nil)
                    return true
                }
                parent.onSubmit()
                return true
            case #selector(NSResponder.cancelOperation(_:)):
                parent.onEscape()
                return true
            default:
                return false
            }
        }
    }
}

final class FocusableCalendarTextField: NSTextField {
    override func mouseDown(with event: NSEvent) {
        focusInsideNotchPanel()
        super.mouseDown(with: event)
    }

    @MainActor
    func focusInsideNotchPanel() {
        guard let window = self.window else { return }
        if let sky = window as? BoringNotchSkyLightWindow {
            sky.allowsKeyInput = true
        } else if let notch = window as? BoringNotchWindow {
            notch.allowsKeyInput = true
        }
        window.makeKey()
        window.makeFirstResponder(self)
        if let editor = currentEditor() as? NSTextView {
            editor.insertionPointColor = NSColor.effectiveAccent
        }
    }
}
