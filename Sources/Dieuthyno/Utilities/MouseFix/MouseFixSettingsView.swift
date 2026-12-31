import AppKit
import DieuthynoCore
import SwiftUI
import UniformTypeIdentifiers

public struct MouseFixSettingsView: View {
    @Bindable var utility: MouseFixUtility
    public init(utility: MouseFixUtility) {
        self.utility = utility
    }

    public var body: some View {
        Form {
            statusSection
            UtilityMenuBarPinSection(utilityID: utility.id, utilityName: utility.descriptor.name)
            shortcutSection
            scrollingSection
            buttonsAndGesturesSection
            pointerSection
            excludedAppsSection
            diagnosticsSection
        }
        .formStyle(.grouped)
        .onAppear {
            utility.refreshPermissions()
        }
    }

    // MARK: - Status & Connected Devices

    private var statusSection: some View {
        UtilitySettingsHeader(
            title: utility.descriptor.name,
            subtitle: utility.popoverSubtitle,
            symbolName: utility.descriptor.symbolName,
            tint: headerTint,
            isEnabled: $utility.isEnabled
        ) {
            AccessibilityPermissionRow(
                permissionManager: utility.permissionManager,
                grantedDetail: "Granted — dieuthyno can smooth scrolling and remap mouse buttons.",
                deniedDetail: "Required to intercept mouse wheel scrolling and extra mouse buttons.",
                onGrant: { utility.requestAccessibilityPermission() },
                onReset: { utility.resetAndRequestAccessibilityPermission() }
            )

            if utility.connectedMice.isEmpty {
                HStack {
                    Label("External Mice", systemImage: "computermouse")
                    Spacer()
                    Text("None detected")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } else {
                ForEach(utility.connectedMice) { device in
                    HStack {
                        Label {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(device.name)
                                Text(device.subtitle)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        } icon: {
                            Image(systemName: "computermouse.fill")
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text("Connected")
                            .font(.caption)
                            .foregroundStyle(.green)
                    }
                }
            }
        }
    }

    private var headerTint: Color {
        switch utility.healthState {
        case .active:
            return .accentColor
        case .needsPermission, .error:
            return .orange
        case .disabled:
            return .secondary
        }
    }

    // MARK: - Scrolling

    private var scrollingSection: some View {
        SettingsGroup("Scrolling") {
            Toggle(isOn: $utility.configuration.reverseScrollDirection) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Reverse Vertical Scroll Direction")
                    Text("Flips mouse wheel scrolling independently of your trackpad's Natural Scrolling setting.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Toggle(isOn: $utility.configuration.reverseHorizontalScroll) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Reverse Horizontal Scroll Direction")
                    Text("Flips tilt-wheel and horizontal scroll wheel direction.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Toggle(isOn: $utility.configuration.onlyAffectDiscreteMice) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Only Affect External Mice")
                    Text("Leaves built-in MacBook Trackpad, Magic Trackpad, and Magic Mouse scrolling completely untouched.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Picker("Smoothness", selection: $utility.configuration.smoothnessPreset) {
                ForEach(ScrollSmoothnessPreset.allCases) { preset in
                    Text(preset.title).tag(preset)
                }
            }
            Text(utility.configuration.smoothnessPreset.description)
                .font(.caption)
                .foregroundStyle(.secondary)

            if utility.configuration.smoothnessPreset == .custom {
                LabeledSliderRow(
                    "Smoothness Duration",
                    valueText: "\(Int(utility.configuration.smoothnessDurationMs.rounded())) ms",
                    value: Binding(
                        get: { utility.configuration.smoothnessDurationMs },
                        set: { utility.configuration.smoothnessDurationMs = MouseFixConfiguration.clampSmoothnessDurationMs($0) }
                    ),
                    in: MouseFixConfiguration.minSmoothnessDurationMs...MouseFixConfiguration.maxSmoothnessDurationMs,
                    step: 10
                )
            }

            LabeledSliderRow(
                "Scroll Speed",
                valueText: String(format: "%.2g×", utility.configuration.scrollSpeedMultiplier),
                value: Binding(
                    get: { utility.configuration.scrollSpeedMultiplier },
                    set: { utility.configuration.scrollSpeedMultiplier = MouseFixConfiguration.clampScrollSpeed($0) }
                ),
                in: MouseFixConfiguration.minScrollSpeed...MouseFixConfiguration.maxScrollSpeed,
                step: 0.05
            )

            if utility.configuration.smoothnessPreset != .off {
                LabeledSliderRow(
                    "Rapid-Spin Acceleration",
                    valueText: String(format: "%.2g×", utility.configuration.scrollAcceleration),
                    value: Binding(
                        get: { utility.configuration.scrollAcceleration },
                        set: { utility.configuration.scrollAcceleration = MouseFixConfiguration.clampScrollAcceleration($0) }
                    ),
                    in: MouseFixConfiguration.minScrollAcceleration...MouseFixConfiguration.maxScrollAcceleration,
                    step: 0.05,
                    subtitle: "Accelerates fast wheel flicks while keeping slow single notches precise."
                )
            }

            Picker("Shift + Scroll", selection: $utility.configuration.shiftScrollAction) {
                ForEach(ScrollModifierAction.allCases) { action in
                    Text(action.title).tag(action)
                }
            }

            Picker("Option + Scroll", selection: $utility.configuration.optionScrollAction) {
                ForEach(ScrollModifierAction.allCases) { action in
                    Text(action.title).tag(action)
                }
            }

            Picker("Command + Scroll", selection: $utility.configuration.commandScrollAction) {
                ForEach(ScrollModifierAction.allCases) { action in
                    Text(action.title).tag(action)
                }
            }

            Picker("Control + Scroll", selection: $utility.configuration.controlScrollAction) {
                ForEach(ScrollModifierAction.allCases) { action in
                    Text(action.title).tag(action)
                }
            }
        }
        .disabled(!utility.isEnabled)
    }

    // MARK: - Buttons & Click-and-Drag Gestures

    private var buttonsAndGesturesSection: some View {
        Section {
            Toggle(isOn: $utility.configuration.buttonRemappingEnabled) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Enable Button Remapping & Click-and-Drag Gestures")
                    Text("Remap Middle and Side buttons to Mission Control, Spaces, Back/Forward, Smart Zoom, or custom shortcuts.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            if utility.configuration.buttonRemappingEnabled {
                if utility.configuration.buttonBindings.isEmpty {
                    Text("No button bindings configured. Add one below or restore defaults.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach($utility.configuration.buttonBindings) { $binding in
                        MouseBindingRowView(
                            binding: $binding,
                            onDelete: {
                                utility.removeBinding(id: binding.id)
                            }
                        )
                    }
                }

                HStack {
                    Button {
                        utility.addBinding()
                    } label: {
                        Label("Add Binding", systemImage: "plus")
                    }
                    .controlSize(.small)

                    Spacer()

                    Button("Reset to Defaults") {
                        utility.resetDefaultBindings()
                    }
                    .controlSize(.small)
                }

                Picker(
                    "Click & Drag to Scroll Button",
                    selection: Binding(
                        get: { utility.configuration.dragToScrollButton },
                        set: { utility.configuration.dragToScrollButton = $0 }
                    )
                ) {
                    Text("Off").tag(Optional<MouseButton>.none)
                    ForEach(MouseButton.allCases) { button in
                        Text(button.title).tag(Optional(button))
                    }
                }

                if utility.configuration.dragToScrollButton != nil {
                    LabeledSliderRow(
                        "Drag-to-Scroll Speed",
                        valueText: String(format: "%.2g×", utility.configuration.dragToScrollSpeed),
                        value: Binding(
                            get: { utility.configuration.dragToScrollSpeed },
                            set: { utility.configuration.dragToScrollSpeed = MouseFixConfiguration.clampDragToScrollSpeed($0) }
                        ),
                        in: MouseFixConfiguration.minDragToScrollSpeed...MouseFixConfiguration.maxDragToScrollSpeed,
                        step: 0.1
                    )

                    Toggle("Invert Drag-to-Scroll Direction", isOn: $utility.configuration.dragToScrollInvert)
                }

                LabeledSliderRow(
                    "Drag Gesture Threshold",
                    valueText: "\(Int(utility.configuration.dragThresholdPoints.rounded())) pt",
                    value: Binding(
                        get: { utility.configuration.dragThresholdPoints },
                        set: { utility.configuration.dragThresholdPoints = MouseFixConfiguration.clampDragThresholdPoints($0) }
                    ),
                    in: MouseFixConfiguration.minDragThresholdPoints...MouseFixConfiguration.maxDragThresholdPoints,
                    step: 2
                )

                LabeledSliderRow(
                    "Click & Hold Duration",
                    valueText: "\(Int(utility.configuration.holdDurationMs.rounded())) ms",
                    value: Binding(
                        get: { utility.configuration.holdDurationMs },
                        set: { utility.configuration.holdDurationMs = MouseFixConfiguration.clampHoldDurationMs($0) }
                    ),
                    in: MouseFixConfiguration.minHoldDurationMs...MouseFixConfiguration.maxHoldDurationMs,
                    step: 20
                )

                LabeledSliderRow(
                    "Double-Click Window",
                    valueText: "\(Int(utility.configuration.doubleClickWindowMs.rounded())) ms",
                    value: Binding(
                        get: { utility.configuration.doubleClickWindowMs },
                        set: { utility.configuration.doubleClickWindowMs = MouseFixConfiguration.clampDoubleClickWindowMs($0) }
                    ),
                    in: MouseFixConfiguration.minDoubleClickWindowMs...MouseFixConfiguration.maxDoubleClickWindowMs,
                    step: 20
                )
            }
        } header: {
            SettingsSectionTitle("Buttons & Click-and-Drag Gestures")
        } footer: {
            Text("Leaving a button's Click trigger unbound preserves its native macOS behavior (for example, Middle Click still opens links in new tabs while Middle + Drag switches Spaces).")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .disabled(!utility.isEnabled)
    }

    // MARK: - Pointer Speed & Acceleration

    private var pointerSection: some View {
        SettingsGroup("Pointer Speed & Acceleration") {
            Picker("Pointer Curve", selection: $utility.configuration.pointerMode) {
                ForEach(PointerAccelerationMode.allCases) { mode in
                    Text(mode.title).tag(mode)
                }
            }
            Text(utility.configuration.pointerMode.description)
                .font(.caption)
                .foregroundStyle(.secondary)

            if utility.configuration.pointerMode == .custom {
                Toggle(isOn: $utility.configuration.disablePointerAcceleration) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Disable Pointer Acceleration (Linear)")
                        Text("Uses 1:1 linear mouse tracking without macOS speed-dependent acceleration curves.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                LabeledSliderRow(
                    "Pointer Sensitivity",
                    valueText: String(format: "%.2g×", utility.configuration.pointerSensitivity),
                    value: Binding(
                        get: { utility.configuration.pointerSensitivity },
                        set: { utility.configuration.pointerSensitivity = MouseFixConfiguration.clampPointerSensitivity($0) }
                    ),
                    in: MouseFixConfiguration.minPointerSensitivity...MouseFixConfiguration.maxPointerSensitivity,
                    step: 0.05
                )

                HStack {
                    Text(utility.pointerStatusDescription)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Re-apply") {
                        utility.reapplyPointerSettings()
                    }
                    .controlSize(.small)
                    Button("Restore Default") {
                        utility.restoreSystemPointerDefaults()
                    }
                    .controlSize(.small)
                }
            }
        }
        .disabled(!utility.isEnabled)
    }

    // MARK: - Global Shortcut

    private var shortcutSection: some View {
        SettingsGroup("Shortcut") {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Global Toggle Shortcut")
                        Text("Quickly pause or resume Mouse Fix from any app.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    HotkeyRecorderControl(
                        shortcut: Binding(
                            get: { utility.configuration.toggleShortcut },
                            set: { utility.setToggleShortcut($0) }
                        ),
                        mode: .globalShortcut,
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

    // MARK: - Excluded Apps

    private var excludedAppsSection: some View {
        AppExclusionListSection(
            emptyMessage: "No excluded applications. Mouse Fix is active everywhere.",
            footerText: "Mouse scrolling and buttons pass through untouched in excluded apps (useful for games, CAD tools, or Remote Desktop).",
            choosePanelTitle: "Choose Application to Exclude",
            choosePanelPrompt: "Exclude",
            removeTooltip: "Remove exclusion",
            bundleIdentifiers: utility.configuration.excludedBundleIdentifiers,
            onAdd: { utility.addExcludedBundle($0) },
            onRemove: { utility.removeExcludedBundle($0) }
        )
    }

    // MARK: - Diagnostics & Interactive Test Pad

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
                Text("Session Activity")
                Spacer()
                Text("\(utility.sessionScrollCount) \(utility.sessionScrollCount == 1 ? "scroll" : "scrolls") · \(utility.sessionActionCount) \(utility.sessionActionCount == 1 ? "gesture" : "gestures")")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                if utility.sessionScrollCount > 0 || utility.sessionActionCount > 0 {
                    Button("Reset") {
                        utility.resetSessionCounts()
                    }
                    .controlSize(.small)
                }
            }

            if let lastAction = utility.lastTriggeredActionTitle {
                HStack {
                    Text("Last Gesture Triggered")
                    Spacer()
                    Text(lastAction)
                        .foregroundStyle(.secondary)
                }
            }

            MouseFixTestPadView()
        }
    }
}

// MARK: - Mouse Binding Editor Row

private struct MouseBindingRowView: View {
    @Binding var binding: MouseButtonBinding
    let onDelete: () -> Void

    private static let defaultCustomShortcut = GlobalHotkey(keyCode: 13, modifiers: [.command]) // ⌘W

    private var actionKindSelection: Binding<ActionKind> {
        Binding(
            get: {
                ActionKind(action: binding.action)
            },
            set: { newKind in
                switch newKind {
                case .preset(let preset):
                    binding.action = preset
                case .customShortcut:
                    if !binding.action.isKeyboardShortcut {
                        binding.action = .keyboardShortcut(Self.defaultCustomShortcut)
                    }
                }
            }
        )
    }

    private var shortcutBinding: Binding<GlobalHotkey?> {
        Binding(
            get: { binding.action.shortcutPayload },
            set: { newShortcut in
                if let newShortcut {
                    binding.action = .keyboardShortcut(newShortcut)
                }
            }
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Toggle("", isOn: $binding.isEnabled)
                    .labelsHidden()
                    .toggleStyle(.checkbox)

                Picker("Button", selection: $binding.button) {
                    ForEach(MouseButton.allCases) { button in
                        Text(button.shortTitle).tag(button)
                    }
                }
                .labelsHidden()
                .frame(width: 92)

                Picker("Trigger", selection: $binding.trigger) {
                    ForEach(MouseButtonTrigger.allCases) { trigger in
                        Text(trigger.title).tag(trigger)
                    }
                }
                .labelsHidden()
                .frame(width: 134)

                Image(systemName: "arrow.right")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Picker("Action", selection: actionKindSelection) {
                    ForEach(MouseAction.builtInPresets, id: \.self) { preset in
                        Text(preset.title).tag(ActionKind.preset(preset))
                    }
                    Divider()
                    Text("Keyboard Shortcut…").tag(ActionKind.customShortcut)
                }
                .labelsHidden()

                Spacer(minLength: 4)

                Button(role: .destructive, action: onDelete) {
                    Image(systemName: "minus.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("Remove binding")
            }

            if binding.action.isKeyboardShortcut {
                HStack(spacing: 8) {
                    Spacer()
                        .frame(width: 24)
                    Text("Shortcut:")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    HotkeyRecorderControl(
                        shortcut: shortcutBinding,
                        mode: .actionShortcut,
                        placeholder: "Record Shortcut",
                        allowClear: false
                    )
                    Spacer()
                }
            }
        }
        .opacity(binding.isEnabled ? 1.0 : 0.55)
    }

    private enum ActionKind: Hashable {
        case preset(MouseAction)
        case customShortcut

        init(action: MouseAction) {
            if action.isKeyboardShortcut {
                self = .customShortcut
            } else {
                self = .preset(action)
            }
        }
    }
}

// MARK: - Interactive Mouse & Scroll Test Pad

private struct MouseFixTestPadView: View {
    @State private var statusText: String = "Scroll or click extra mouse buttons here to test"
    @State private var eventCount: Int = 0
    @State private var isHighlighted: Bool = false

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(isHighlighted ? Color.accentColor.opacity(0.14) : Color.primary.opacity(0.04))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(
                            isHighlighted ? Color.accentColor.opacity(0.55) : Color.primary.opacity(0.12),
                            lineWidth: 1
                        )
                )

            HStack(spacing: 8) {
                Image(systemName: eventCount > 0 ? "checkmark.circle.fill" : "computermouse")
                    .foregroundStyle(eventCount > 0 ? Color.accentColor : .secondary)
                Text(statusText)
                    .font(.caption)
                    .foregroundStyle(eventCount > 0 ? .primary : .secondary)
                    .lineLimit(1)
                Spacer()
                if eventCount > 0 {
                    Text("\(eventCount)")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(Color.primary.opacity(0.08)))
                }
            }
            .padding(.horizontal, 12)

            MouseTestCatcherRepresentable { summary in
                eventCount += 1
                statusText = summary
                withAnimation(.easeOut(duration: 0.1)) {
                    isHighlighted = true
                }
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(350))
                    withAnimation(.easeOut(duration: 0.22)) {
                        isHighlighted = false
                    }
                }
            }
        }
        .frame(height: 36)
    }
}

private struct MouseTestCatcherRepresentable: NSViewRepresentable {
    let onEvent: (String) -> Void

    func makeNSView(context: Context) -> TestCatcherNSView {
        let view = TestCatcherNSView()
        view.onEvent = onEvent
        return view
    }

    func updateNSView(_ nsView: TestCatcherNSView, context: Context) {
        nsView.onEvent = onEvent
    }

    final class TestCatcherNSView: NSView {
        var onEvent: ((String) -> Void)?

        override func otherMouseDown(with event: NSEvent) {
            let label = MouseButton(rawValue: event.buttonNumber)?.shortTitle ?? "Button \(event.buttonNumber + 1)"
            onEvent?("\(label) received (raw button #\(event.buttonNumber))")
        }

        override func scrollWheel(with event: NSEvent) {
            let mode = event.hasPreciseScrollingDeltas ? "Smooth" : "Stepped"
            let dy = String(format: "%.1f", event.scrollingDeltaY)
            let dx = String(format: "%.1f", event.scrollingDeltaX)
            onEvent?("\(mode) scroll ΔY \(dy), ΔX \(dx)")
        }
    }
}
