import DieuthynoCore
import SwiftUI

public struct KeyRemapsSettingsView: View {
    @Bindable var utility: KeyRemapsUtility

    @State private var newSourceKey: HIDKeyCode = .isoSection
    @State private var newDestinationKey: HIDKeyCode = .graveAccent
    @State private var addValidationError: String?

    @State private var editingMappingID: UUID?
    @State private var editSourceKey: HIDKeyCode = .capsLock
    @State private var editDestinationKey: HIDKeyCode = .escape
    @State private var editEnabled: Bool = true
    @State private var editValidationError: String?

    public init(utility: KeyRemapsUtility) {
        self.utility = utility
    }

    public var body: some View {
        Form {
            headerSection
            UtilityMenuBarPinSection(utilityID: utility.id, utilityName: utility.descriptor.name)
            shortcutSection
            capsLockSection
            modifierPresetsSection
            keyboardTargetingSection
            customMappingsSection
            restoreSection
        }
        .formStyle(.grouped)
        .onAppear {
            utility.refreshPermissions()
        }
    }

    // MARK: - Header

    private var headerSection: some View {
        UtilitySettingsHeader(
            title: utility.descriptor.name,
            subtitle: utility.statusLine,
            symbolName: utility.descriptor.symbolName,
            tint: headerTint,
            isEnabled: $utility.isEnabled
        ) {
            Text("Hardware 1-to-1 HID key remaps run directly in macOS HID with zero permissions or background overhead. Accessibility permission is only required when dual-role Hyper Key mode is enabled.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - Caps Lock & Hyper Key

    private var capsLockSection: some View {
        SettingsGroup("Caps Lock & Hyper Key") {
            Picker("Caps Lock Mode", selection: $utility.configuration.capsLockPreset) {
                ForEach(CapsLockPreset.allCases) { preset in
                    Text(preset.displayName).tag(preset)
                }
            }

            Text(utility.configuration.capsLockPreset.subtitle)
                .font(.caption)
                .foregroundStyle(.secondary)

            if utility.configuration.capsLockPreset == .hyperKey {
                if !utility.permissionManager.isTrusted {
                    AccessibilityPermissionRow(
                        permissionManager: utility.permissionManager,
                        grantedDetail: "Hyper Key can inject ⌃⌥⇧⌘ on held chords and emit Escape on quick taps.",
                        deniedDetail: "Accessibility permission is required so Hyper Key can inject ⌃⌥⇧⌘ on held chords and emit Escape on quick taps.",
                        onGrant: { utility.requestAccessibilityPermission() },
                        onReset: { utility.resetAndRequestAccessibilityPermission() }
                    )
                } else if !utility.isHyperTapRunning && utility.isEnabled {
                    HStack {
                        Text("Hyper Key event tap is currently paused.")
                            .font(.caption)
                            .foregroundStyle(.orange)
                        Spacer()
                        Button("Restart Tap") {
                            utility.restartHyperTap()
                        }
                        .controlSize(.small)
                    }
                }

                Toggle("Tap for Escape, Hold for Hyper (⌃⌥⇧⌘)", isOn: $utility.configuration.hyperTapForEscape)

                if utility.configuration.hyperTapForEscape {
                    LabeledSliderRow(
                        "Tap Threshold",
                        valueText: "\(utility.configuration.hyperTapThresholdMs) ms",
                        value: Binding(
                            get: { Double(utility.configuration.hyperTapThresholdMs) },
                            set: { utility.configuration.hyperTapThresholdMs = Int(($0 / 10.0).rounded() * 10.0) }
                        ),
                        in: Double(KeyRemapsConfiguration.minHyperTapThresholdMs)...Double(KeyRemapsConfiguration.maxHyperTapThresholdMs),
                        step: 10
                    )
                }

                Text("Caps Lock is bridged through hardware F18 so macOS never toggles the Caps Lock indicator light.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    // MARK: - Modifier Quick Presets

    private var modifierPresetsSection: some View {
        SettingsGroup("Modifier Quick Presets") {
            Toggle("Swap Fn / Globe and Left Control", isOn: $utility.configuration.swapFnAndLeftControl)

            Picker("Right Command (Right ⌘)", selection: $utility.configuration.rightCommandPreset) {
                ForEach(RightCommandPreset.allCases) { preset in
                    Text(preset.displayName).tag(preset)
                }
            }

            Picker("Right Option (Right ⌥)", selection: $utility.configuration.rightOptionPreset) {
                ForEach(RightOptionPreset.allCases) { preset in
                    Text(preset.displayName).tag(preset)
                }
            }
        }
    }

    // MARK: - Keyboard Targeting

    private var keyboardTargetingSection: some View {
        SettingsGroup("Keyboard Targeting") {
            Picker("Apply Remaps To", selection: $utility.configuration.keyboardScope) {
                ForEach(KeyboardTargetScope.allCases) { scope in
                    Label(scope.displayName, systemImage: scope.symbolName).tag(scope)
                }
            }

            Text(utility.configuration.keyboardScope.subtitle)
                .font(.caption)
                .foregroundStyle(.secondary)

            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(detectedKeyboardsSummary)
                        .font(.subheadline)
                    Text("Backend: \(utility.activeBackend.displayName)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Re-apply Now") {
                    utility.refreshKeyboardsAndReapply()
                }
                .controlSize(.small)
            }

            if !utility.detectedKeyboards.isEmpty {
                ForEach(utility.detectedKeyboards) { keyboard in
                    let matched = utility.configuration.keyboardScope.matches(keyboard)
                    HStack(spacing: 8) {
                        Image(systemName: keyboard.isBuiltIn ? "laptopcomputer" : "keyboard")
                            .foregroundStyle(matched ? Color.accentColor : .secondary)
                            .frame(width: 16)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(keyboard.displayName)
                                .font(.callout)
                            Text(keyboardMetadataCaption(for: keyboard))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(matched ? "Targeted" : "Skipped")
                            .font(.caption)
                            .foregroundStyle(matched ? Color.accentColor : .secondary)
                    }
                }
            }
        }
    }

    // MARK: - Custom 1-to-1 HID Mappings

    private var customMappingsSection: some View {
        SettingsGroup("Custom 1-to-1 HID Key Mappings") {
            if utility.configuration.customMappings.isEmpty {
                Text("No custom mappings added yet. Use the pickers below to map any source key to a destination key.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(utility.configuration.customMappings) { mapping in
                    if editingMappingID == mapping.id {
                        editCustomMappingRow(mapping)
                    } else {
                        customMappingRow(mapping)
                    }
                }
            }

            Divider()

            VStack(alignment: .leading, spacing: 8) {
                Text("Add Mapping")
                    .font(.subheadline.weight(.medium))

                HStack(spacing: 8) {
                    keyPicker(title: "From", selection: $newSourceKey)
                    Image(systemName: "arrow.right")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    keyPicker(title: "To", selection: $newDestinationKey)

                    Button("Add") {
                        addNewCustomMapping()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }

                if let addValidationError {
                    Text(addValidationError)
                        .font(.caption)
                        .foregroundStyle(.orange)
                } else if let conflict = utility.configuration.conflictingPresetName(for: newSourceKey) {
                    Label("Overridden while “\(conflict)” preset is active.", systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }
            .padding(.vertical, 2)
        }
    }

    private func customMappingRow(_ mapping: CustomKeyMapping) -> some View {
        HStack(spacing: 10) {
            Toggle(
                "",
                isOn: Binding(
                    get: { mapping.isEnabled },
                    set: { utility.setCustomMappingEnabled(id: mapping.id, isEnabled: $0) }
                )
            )
            .labelsHidden()
            .toggleStyle(.switch)
            .controlSize(.small)

            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(mapping.source.displayName)
                        .font(.callout.weight(.medium))
                    Image(systemName: "arrow.right")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Text(mapping.destination.displayName)
                        .font(.callout.weight(.medium))
                }
                Text("\(mapping.source.hexString) → \(mapping.destination.hexString)")
                    .font(.caption2.monospaced())
                    .foregroundStyle(.secondary)
                if mapping.isEnabled, let conflict = utility.configuration.conflictingPresetName(for: mapping.source) {
                    Label("Overridden by \(conflict) preset", systemImage: "exclamationmark.triangle.fill")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                }
            }
            .opacity(mapping.isEnabled ? 1.0 : 0.55)

            Spacer()

            Button("Edit") {
                beginEditing(mapping)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)

            Button(role: .destructive) {
                if editingMappingID == mapping.id {
                    editingMappingID = nil
                    editValidationError = nil
                }
                utility.removeCustomMapping(id: mapping.id)
            } label: {
                Image(systemName: "trash")
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .help("Remove custom mapping")
        }
    }

    private func editCustomMappingRow(_ mapping: CustomKeyMapping) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                keyPicker(title: "From", selection: $editSourceKey)
                Image(systemName: "arrow.right")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                keyPicker(title: "To", selection: $editDestinationKey)
            }

            if let editValidationError {
                Text(editValidationError)
                    .font(.caption)
                    .foregroundStyle(.orange)
            } else if editEnabled, let conflict = utility.configuration.conflictingPresetName(for: editSourceKey) {
                Label("Overridden while “\(conflict)” preset is active.", systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }

            HStack(spacing: 8) {
                Toggle("Enabled", isOn: $editEnabled)
                    .controlSize(.small)
                Spacer()
                Button("Cancel") {
                    editingMappingID = nil
                    editValidationError = nil
                }
                .controlSize(.small)
                Button("Save") {
                    saveEditing(mappingID: mapping.id)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
        }
        .padding(.vertical, 4)
    }

    private func keyPicker(title: String, selection: Binding<HIDKeyCode>) -> some View {
        Picker(title, selection: selection) {
            ForEach(HIDKeyCategory.allCases) { category in
                Section(category.displayName) {
                    ForEach(HIDKeyCode.catalogEntries(in: category)) { entry in
                        Text(entry.displayName).tag(entry.code)
                    }
                }
            }
        }
        .labelsHidden()
        .pickerStyle(.menu)
        .controlSize(.small)
    }

    // MARK: - Global Shortcut

    private var shortcutSection: some View {
        SettingsGroup("Global Shortcut") {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Toggle Key Remaps")
                    Text("Temporarily disables all remaps and restores keyboards, or re-enables them.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                HotkeyRecorderControl(
                    shortcut: $utility.configuration.toggleShortcut,
                    excludingBindingID: utility.settingsShortcuts.first?.id
                )
            }

            if utility.hotkeyRegistrationFailed {
                Text("That shortcut is already in use by another app. Try a different combination.")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        }
    }

    // MARK: - Reset & Restore

    private var restoreSection: some View {
        SettingsGroup("Clean Restore") {
            Text("dieuthyno snapshots every keyboard's existing HID mappings before modifying them and restores them automatically when disabled or when quitting.")
                .font(.caption)
                .foregroundStyle(.secondary)

            HStack(spacing: 10) {
                Button("Reset to Defaults") {
                    utility.resetPresets()
                }
                .controlSize(.small)

                Button("Clear All & Restore Keyboards", role: .destructive) {
                    editingMappingID = nil
                    editValidationError = nil
                    addValidationError = nil
                    utility.resetAllRemapsAndRestore()
                }
                .controlSize(.small)
            }
        }
    }

    // MARK: - Actions & Formatting

    private func addNewCustomMapping() {
        switch utility.addCustomMapping(source: newSourceKey, destination: newDestinationKey, isEnabled: true) {
        case .success:
            addValidationError = nil
        case .failure(let error):
            addValidationError = error.errorDescription
        }
    }

    private func beginEditing(_ mapping: CustomKeyMapping) {
        editingMappingID = mapping.id
        editSourceKey = mapping.source
        editDestinationKey = mapping.destination
        editEnabled = mapping.isEnabled
        editValidationError = nil
    }

    private func saveEditing(mappingID: UUID) {
        switch utility.updateCustomMapping(
            id: mappingID,
            source: editSourceKey,
            destination: editDestinationKey,
            isEnabled: editEnabled
        ) {
        case .success:
            editingMappingID = nil
            editValidationError = nil
        case .failure(let error):
            editValidationError = error.errorDescription
        }
    }

    private var detectedKeyboardsSummary: String {
        let total = utility.detectedKeyboards.count
        if total == 0 {
            return "No HID keyboards enumerated"
        }
        let builtInCount = utility.detectedKeyboards.filter(\.isBuiltIn).count
        let externalCount = total - builtInCount
        return "\(total) keyboard\(total == 1 ? "" : "s") detected (\(builtInCount) built-in, \(externalCount) external)"
    }

    private func keyboardMetadataCaption(for keyboard: KeyboardDeviceDescriptor) -> String {
        let kind = keyboard.isBuiltIn ? "Built-in" : "External"
        if let transport = keyboard.transport, !transport.isEmpty {
            return "\(kind) · \(transport)"
        }
        return kind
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
}
