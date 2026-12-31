import AppKit
import DieuthynoCore
import SwiftUI
import UniformTypeIdentifiers

public struct ForceClickSettingsView: View {
    @Bindable var utility: ForceClickUtility
    public init(utility: ForceClickUtility) {
        self.utility = utility
    }

    public var body: some View {
        Form {
            statusSection
            UtilityMenuBarPinSection(utilityID: utility.id, utilityName: utility.descriptor.name)
            shortcutSection
            behaviorSection
            excludedAppsSection
            diagnosticsSection
        }
        .formStyle(.grouped)
        .onAppear {
            utility.refreshPermissions()
        }
    }

    private var statusSection: some View {
        UtilitySettingsHeader(
            title: utility.descriptor.name,
            subtitle: "Force Click → Middle Click",
            symbolName: utility.descriptor.symbolName,
            tint: utility.isEnabled ? .accentColor : .secondary,
            isEnabled: $utility.isEnabled
        ) {
            AccessibilityPermissionRow(
                permissionManager: utility.permissionManager,
                grantedDetail: "Granted — dieuthyno can translate trackpad Force Clicks.",
                deniedDetail: "Required to detect Force Clicks and send middle clicks.",
                onGrant: { utility.requestAccessibilityPermission() },
                onReset: { utility.resetAndRequestAccessibilityPermission() }
            )

            if utility.permissionManager.isSystemForceClickSuppressed {
                HStack {
                    Label {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("macOS Force Click Is Disabled")
                            Text("Turn on “Force Click and haptic feedback” in Trackpad Settings.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    } icon: {
                        Image(systemName: "info.circle.fill")
                            .foregroundStyle(.blue)
                    }
                    Spacer()
                    Button("Trackpad Settings") {
                        utility.permissionManager.openTrackpadSettings()
                    }
                    .controlSize(.small)
                }
            }
        }
    }

    private var behaviorSection: some View {
        SettingsGroup("Behavior") {
            Picker("Trigger Timing", selection: $utility.configuration.triggerTiming) {
                ForEach(ForceClickTriggerTiming.allCases) { timing in
                    Text(timing.title).tag(timing)
                }
            }
            Text(utility.configuration.triggerTiming.description)
                .font(.caption)
                .foregroundStyle(.secondary)

            Toggle(isOn: $utility.configuration.cancelLeftClick) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Cancel Pending Left-Click")
                    Text("Cleanly cancels the left-click after a Force Click so links open only in a new tab.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Toggle(isOn: $utility.configuration.preserveModifierKeys) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Preserve Modifier Keys")
                    Text("Keeps Shift, Command, Option, and Control on the middle click (e.g. Shift + Force Click opens a foreground tab).")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Toggle(isOn: $utility.configuration.disableDuringScreenCapture) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Pause During Screen Capture")
                    Text("Automatically ignores Force Click while macOS Screenshot, CleanShot X, Shottr, or another screenshot overlay is capturing.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Toggle(isOn: $utility.configuration.extraHapticFeedback) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Extra Haptic Feedback")
                    Text("Adds a subtle trackpad haptic tap when the middle click fires.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            LabeledSliderRow(
                "Drag Tolerance",
                valueText: "\(Int(utility.configuration.dragTolerancePoints.rounded())) pt",
                value: Binding(
                    get: { utility.configuration.dragTolerancePoints },
                    set: { utility.configuration.setDragTolerance($0) }
                ),
                in: ForceClickConfiguration.minDragTolerancePoints...ForceClickConfiguration.maxDragTolerancePoints,
                step: 1,
                subtitle: "Allows tiny finger movement during a hard press while ignoring intentional drags."
            )
        }
        .disabled(!utility.isEnabled)
    }

    private var shortcutSection: some View {
        SettingsGroup("Shortcut") {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Global Toggle Shortcut")
                        Text("Quickly pause or resume Force Click middle-click from any app.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    HotkeyRecorderControl(
                        shortcut: Binding(
                            get: { utility.configuration.toggleShortcut },
                            set: { utility.setToggleShortcut($0) }
                        ),
                        excludingBindingID: utility.settingsShortcuts.first?.id
                    )
                }

                if utility.hotkeyRegistrationFailed {
                    Text("This shortcut is already in use by macOS or another app. Choose a different combination.")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }
        }
    }

    private var excludedAppsSection: some View {
        AppExclusionListSection(
            emptyMessage: "No excluded applications. Force Click middle-click is active everywhere.",
            footerText: "Native macOS Force Click (Look Up, Quick Look, pressure controls) stays untouched in excluded apps.",
            choosePanelTitle: "Choose Application to Exclude",
            removeTooltip: "Remove exclusion",
            bundleIdentifiers: utility.configuration.excludedBundleIdentifiers,
            onAdd: { utility.addExcludedBundle($0) },
            onRemove: { utility.removeExcludedBundle($0) }
        )
    }

    private var diagnosticsSection: some View {
        SettingsGroup("Diagnostics") {
            HStack {
                Text("Event Tap")
                Spacer()
                Text(utility.healthState.statusLabel)
                    .foregroundStyle(utility.healthState.isHealthyActive ? .green : .secondary)
                Button("Restart Tap") {
                    utility.restartTap()
                }
                .controlSize(.small)
            }

            HStack {
                Text("Middle Clicks This Session")
                Spacer()
                Text("\(utility.sessionMiddleClickCount)")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                if utility.sessionMiddleClickCount > 0 {
                    Button("Reset") {
                        utility.resetSessionCount()
                    }
                    .controlSize(.small)
                }
            }

            ForceClickTestPadSection()
        }
    }
}

// MARK: - Interactive Force Click Test Pad

private struct ForceClickTestPadSection: View {
    @State private var lastResult: String = "Force Click here to verify middle click"
    @State private var middleClickDetectedCount: Int = 0
    @State private var isHighlighted: Bool = false

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(isHighlighted ? Color.green.opacity(0.16) : Color.primary.opacity(0.04))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(
                            isHighlighted ? Color.green.opacity(0.6) : Color.primary.opacity(0.12),
                            lineWidth: 1
                        )
                )

            HStack(spacing: 8) {
                Image(systemName: middleClickDetectedCount > 0 ? "checkmark.circle.fill" : "hand.tap")
                    .foregroundStyle(middleClickDetectedCount > 0 ? .green : .secondary)
                Text(lastResult)
                    .font(.caption)
                    .foregroundStyle(middleClickDetectedCount > 0 ? .primary : .secondary)
                Spacer()
                if middleClickDetectedCount > 0 {
                    Text("\(middleClickDetectedCount)")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(Color.primary.opacity(0.08)))
                }
            }
            .padding(.horizontal, 12)

            MiddleClickCatcherView(
                onMiddleClick: { modifiers in
                    middleClickDetectedCount += 1
                    let modPrefix = modifiers.isEmpty ? "" : "\(modifiers) + "
                    lastResult = "\(modPrefix)Middle click received!"
                    withAnimation(.easeOut(duration: 0.12)) {
                        isHighlighted = true
                    }
                    Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(450))
                        withAnimation(.easeOut(duration: 0.25)) {
                            isHighlighted = false
                        }
                    }
                },
                onLeftClick: {
                    if middleClickDetectedCount == 0 {
                        lastResult = "Normal left click — press deeper for Stage 2 Force Click"
                    }
                }
            )
        }
        .frame(height: 36)
    }
}

private struct MiddleClickCatcherView: NSViewRepresentable {
    let onMiddleClick: (String) -> Void
    let onLeftClick: () -> Void

    func makeNSView(context: Context) -> CatcherNSView {
        let view = CatcherNSView()
        view.onMiddleClick = onMiddleClick
        view.onLeftClick = onLeftClick
        return view
    }

    func updateNSView(_ nsView: CatcherNSView, context: Context) {
        nsView.onMiddleClick = onMiddleClick
        nsView.onLeftClick = onLeftClick
    }

    final class CatcherNSView: NSView {
        var onMiddleClick: ((String) -> Void)?
        var onLeftClick: (() -> Void)?

        override func otherMouseDown(with event: NSEvent) {
            if event.buttonNumber == 2 {
                let mods = GlobalHotkey.Modifiers(nsEventFlags: event.modifierFlags)
                var symbols = ""
                if mods.contains(.control) { symbols += "⌃" }
                if mods.contains(.option)  { symbols += "⌥" }
                if mods.contains(.shift)   { symbols += "⇧" }
                if mods.contains(.command) { symbols += "⌘" }
                onMiddleClick?(symbols)
            } else {
                super.otherMouseDown(with: event)
            }
        }

        override func mouseUp(with event: NSEvent) {
            onLeftClick?()
        }
    }
}
