import AppKit
import DieuthynoCore
import SwiftUI

@MainActor
private enum HotkeyRecorderSessionCoordinator {
    private static var activeID: UUID?
    private static var stopActive: (() -> Void)?

    static func claim(id: UUID, stop: @escaping () -> Void) {
        if activeID != id {
            stopActive?()
        }
        activeID = id
        stopActive = stop
    }

    static func release(id: UUID) {
        guard activeID == id else { return }
        activeID = nil
        stopActive = nil
    }
}

/// Interactive keyboard shortcut recorder supporting both global toggle hotkeys
/// (requiring Command/Option/Control) and mouse-action shortcuts (allowing any modifier or function key).
public struct HotkeyRecorderControl: View {
    public enum Mode {
        case globalShortcut
        case actionShortcut
    }

    @Binding var shortcut: GlobalHotkey?
    let mode: Mode
    let placeholder: String
    let allowClear: Bool
    /// `ShortcutRegistry` binding ID owned by this recorder's shortcut. When set, conflicts are
    /// checked against every other binding. When `nil`, the saved shortcut is flagged once a second
    /// binding shares it, and a freshly recorded shortcut is flagged against all existing bindings.
    let excludingBindingID: String?

    @State private var recorderID = UUID()
    /// Most recently recorded shortcut and the existing bindings it collided with at that moment.
    /// The utility has not re-registered it yet, so the registry cannot show the clash on its own.
    @State private var pendingCandidate: GlobalHotkey?
    @State private var pendingConflictIDs: Set<String> = []
    @State private var isRecording: Bool = false
    @State private var cancelledByMouseDownAt: TimeInterval = 0
    @State private var keyMonitor: Any?
    @State private var mouseMonitor: Any?
    @State private var resignObserver: NSObjectProtocol?

    public init(
        shortcut: Binding<GlobalHotkey?>,
        mode: Mode = .globalShortcut,
        placeholder: String = "Record Shortcut",
        allowClear: Bool = true,
        excludingBindingID: String? = nil
    ) {
        self._shortcut = shortcut
        self.mode = mode
        self.placeholder = placeholder
        self.allowClear = allowClear
        self.excludingBindingID = excludingBindingID
    }

    public var body: some View {
        VStack(alignment: .trailing, spacing: 3) {
            recorderRow
            if let conflictMessage {
                Label(conflictMessage, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 10.5))
                    .foregroundStyle(Color.orange)
                    .multilineTextAlignment(.trailing)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel("Shortcut conflict. \(conflictMessage)")
            }
        }
        .onDisappear {
            stopRecording()
        }
    }

    private var conflictMessage: String? {
        guard let shortcut, !isRecording else { return nil }
        let registry = ShortcutRegistry.shared

        if let excludingBindingID {
            return registry.conflictWarningMessage(for: shortcut, excluding: excludingBindingID)
        }

        let matches = registry.conflicts(for: shortcut)
        let relevant: [ShortcutRegistry.BindingEntry]
        if matches.count > 1 {
            // The saved shortcut is registered by this control's owner and by at least one other binding.
            relevant = matches
        } else if pendingCandidate == shortcut {
            // Just recorded: only report bindings that already held it before this owner registered it.
            relevant = matches.filter { pendingConflictIDs.contains($0.id) }
        } else {
            relevant = []
        }
        guard !relevant.isEmpty else { return nil }
        let descriptions = relevant.map { "\($0.ownerName) (\($0.actionName))" }
        return "Conflicts with \(descriptions.joined(separator: ", "))."
    }

    private var recorderRow: some View {
        HStack(spacing: 6) {
            Button {
                if isRecording {
                    stopRecording()
                } else if ProcessInfo.processInfo.systemUptime - cancelledByMouseDownAt > 0.35 {
                    startRecording()
                }
            } label: {
                Text(buttonLabel)
                    .font(.system(size: 11.5, weight: .medium, design: shortcut != nil && !isRecording ? .monospaced : .default))
                    .foregroundStyle(isRecording ? Color.accentColor : .primary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(isRecording ? Color.accentColor.opacity(0.12) : Color.primary.opacity(0.06))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(
                                isRecording ? Color.accentColor : Color.primary.opacity(0.14),
                                lineWidth: 1
                            )
                    )
            }
            .buttonStyle(.plain)

            if allowClear && shortcut != nil && !isRecording {
                Button {
                    shortcut = nil
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("Clear shortcut")
            }
        }
    }

    private var buttonLabel: String {
        if isRecording {
            return "Press shortcut…"
        }
        if let shortcut {
            return shortcut.displayString
        }
        return placeholder
    }

    private func startRecording() {
        stopRecording()
        let id = recorderID
        HotkeyRecorderSessionCoordinator.claim(id: id) {
            stopRecording()
        }
        GlobalHotkeyManager.beginRecordingSuspension()
        isRecording = true

        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            MainActor.assumeIsolated {
                // Escape without modifiers cancels recording without changing the shortcut.
                if event.keyCode == 53 && event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty {
                    stopRecording()
                    return
                }

                let modifiers = GlobalHotkey.Modifiers(nsEventFlags: event.modifierFlags)
                let candidate = GlobalHotkey(keyCode: UInt32(event.keyCode), modifiers: modifiers)
                let isValid: Bool
                switch mode {
                case .globalShortcut:
                    isValid = candidate.isValidGlobalShortcut
                case .actionShortcut:
                    isValid = candidate.isValidActionShortcut
                }

                if isValid {
                    // Warn immediately if any existing binding already uses the new shortcut.
                    if candidate == shortcut {
                        pendingCandidate = nil
                        pendingConflictIDs = []
                    } else {
                        pendingCandidate = candidate
                        pendingConflictIDs = Set(
                            ShortcutRegistry.shared.conflicts(for: candidate, excluding: excludingBindingID).map(\.id)
                        )
                    }
                    // End the recording suspension before assigning, so registration runs now and
                    // its failure reaches the utility.
                    stopRecording()
                    shortcut = candidate
                    return
                }

                NSSound.beep()
            }
            return nil
        }

        mouseMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { event in
            MainActor.assumeIsolated {
                cancelledByMouseDownAt = ProcessInfo.processInfo.systemUptime
                stopRecording()
            }
            return event
        }

        resignObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didResignKeyNotification,
            object: nil,
            queue: .main
        ) { _ in
            Task { @MainActor in
                stopRecording()
            }
        }
    }

    private func stopRecording() {
        let wasRecording = isRecording
        isRecording = false
        if let monitor = keyMonitor {
            NSEvent.removeMonitor(monitor)
            keyMonitor = nil
        }
        if let monitor = mouseMonitor {
            NSEvent.removeMonitor(monitor)
            mouseMonitor = nil
        }
        if let observer = resignObserver {
            NotificationCenter.default.removeObserver(observer)
            resignObserver = nil
        }
        HotkeyRecorderSessionCoordinator.release(id: recorderID)
        if wasRecording {
            GlobalHotkeyManager.endRecordingSuspension()
        }
    }
}
