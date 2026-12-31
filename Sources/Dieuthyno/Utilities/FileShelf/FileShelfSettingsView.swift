import AppKit
import DieuthynoCore
import SwiftUI

public struct FileShelfSettingsView: View {
    @Bindable var utility: FileShelfUtility

    public init(utility: FileShelfUtility) {
        self.utility = utility
    }

    public var body: some View {
        Form {
            headerSection
            UtilityMenuBarPinSection(utilityID: utility.id, utilityName: utility.descriptor.name)
            shortcutSection
            triggersSection
            quickSendSection
            placementSection
            lifecycleSection
        }
        .formStyle(.grouped)
    }

    // MARK: - Sections

    private var headerSection: some View {
        UtilitySettingsHeader(
            title: utility.descriptor.name,
            subtitle: utility.statusLine,
            symbolName: utility.descriptor.symbolName,
            tint: headerTint,
            isEnabled: $utility.isEnabled
        )
    }

    private var shortcutSection: some View {
        SettingsGroup("Global Shortcut") {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Toggle File Shelf")
                    Text("Shows or hides the floating shelf from any Space or full-screen app.")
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
                Text("That shortcut could not be registered because another app or macOS already uses it.")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        }
        .disabled(!utility.isEnabled)
    }

    private var triggersSection: some View {
        SettingsGroup("Auto-Reveal During Drag") {
            Toggle("Shake Pointer to Reveal", isOn: $utility.configuration.revealOnShakeDuringDrag)
            Text("Quickly wiggle the pointer back and forth while dragging to pop open a floating shelf right beside your cursor.")
                .font(.caption)
                .foregroundStyle(.secondary)

            Toggle("Hold Modifier Key During Drag", isOn: $utility.configuration.revealOnModifierDuringDrag)
            if utility.configuration.revealOnModifierDuringDrag {
                Picker("Reveal Modifier", selection: $utility.configuration.dragRevealModifier) {
                    ForEach(ShelfDragModifier.allCases) { modifier in
                        Text(modifier.displayName).tag(modifier)
                    }
                }
            }

            Toggle("Screen-Edge Hover", isOn: $utility.configuration.revealOnEdgeHoverDuringDrag)
            Text("Optionally reveal the shelf when dragging files all the way to a screen edge.")
                .font(.caption)
                .foregroundStyle(.secondary)

            if utility.configuration.revealOnEdgeHoverDuringDrag {
                LabeledSliderRow(
                    "Edge Trigger Zone",
                    valueText: "\(Int(utility.configuration.edgeHoverThresholdPoints.rounded())) pt",
                    value: $utility.configuration.edgeHoverThresholdPoints,
                    in: FileShelfConfiguration.minEdgeHoverThresholdPoints...FileShelfConfiguration.maxEdgeHoverThresholdPoints,
                    step: 2
                )
            }
        }
        .disabled(!utility.isEnabled)
    }

    private var quickSendSection: some View {
        SettingsGroup("Quick Send") {
            Toggle("Show Quick Send Button", isOn: $utility.configuration.showQuickSendDock)
            Text("Shows a lightning button below the floating shelf. Drag files over it or click to expand circular quick-send targets.")
                .font(.caption)
                .foregroundStyle(.secondary)

            if utility.configuration.showQuickSendDock {
                if utility.configuration.quickSendActions.isEmpty {
                    Text("No quick-send targets configured. Add apps or system services below.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(Array(utility.configuration.quickSendActions.enumerated()), id: \.element.id) { index, action in
                        HStack(spacing: 10) {
                            Image(nsImage: utility.icon(forQuickAction: action, size: 22))
                                .resizable()
                                .interpolation(.high)
                                .aspectRatio(contentMode: .fit)
                                .frame(width: 22, height: 22)

                            VStack(alignment: .leading, spacing: 1) {
                                Text(action.displayName)
                                Text(action.subtitle)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }

                            Spacer()

                            HStack(spacing: 4) {
                                Button {
                                    utility.moveQuickSendAction(id: action.id, offset: -1)
                                } label: {
                                    Image(systemName: "chevron.up")
                                        .font(.system(size: 10, weight: .semibold))
                                }
                                .buttonStyle(.borderless)
                                .disabled(index == 0)
                                .help("Move up")

                                Button {
                                    utility.moveQuickSendAction(id: action.id, offset: 1)
                                } label: {
                                    Image(systemName: "chevron.down")
                                        .font(.system(size: 10, weight: .semibold))
                                }
                                .buttonStyle(.borderless)
                                .disabled(index == utility.configuration.quickSendActions.count - 1)
                                .help("Move down")

                                Button {
                                    utility.removeQuickSendAction(id: action.id)
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .foregroundStyle(.secondary)
                                }
                                .buttonStyle(.plain)
                                .help("Remove target")
                            }
                        }
                    }
                }

                HStack(spacing: 8) {
                    Button {
                        utility.addQuickSendApplicationsViaOpenPanel()
                    } label: {
                        Label("Add App…", systemImage: "plus")
                    }
                    .controlSize(.small)
                    .disabled(utility.configuration.quickSendActions.count >= ShelfQuickAction.maxActions)

                    let missingBuiltIns = ShelfQuickAction.builtInActions.filter { candidate in
                        !utility.configuration.quickSendActions.contains(where: { $0.id == candidate.id })
                    }
                    if !missingBuiltIns.isEmpty && utility.configuration.quickSendActions.count < ShelfQuickAction.maxActions {
                        Menu("Add Service") {
                            ForEach(missingBuiltIns) { builtIn in
                                Button(builtIn.displayName) {
                                    utility.addQuickSendAction(builtIn)
                                }
                            }
                        }
                        .controlSize(.small)
                    }

                    Spacer()

                    if utility.configuration.quickSendActions != ShelfQuickAction.defaultActions {
                        Button("Reset to Defaults") {
                            utility.resetQuickSendActions()
                        }
                        .controlSize(.small)
                    }
                }
            }
        }
        .disabled(!utility.isEnabled)
    }

    private var placementSection: some View {
        SettingsGroup("Placement & Appearance") {
            Picker("Shelf Position", selection: $utility.configuration.preferredEdge) {
                ForEach(ShelfEdge.allCases) { edge in
                    Text(edge.displayName).tag(edge)
                }
            }

            Picker("Shelf Size", selection: $utility.configuration.sizePreset) {
                ForEach(ShelfSizePreset.allCases) { preset in
                    Text(preset.displayName).tag(preset)
                }
            }

            Picker("Multi-Display Placement", selection: $utility.configuration.displayFollowMode) {
                ForEach(ShelfDisplayFollowMode.allCases) { mode in
                    Text(mode.displayName).tag(mode)
                }
            }

            Toggle("Click Tile Toggles Shelf Directly", isOn: $utility.configuration.openShelfOnTileClick)
            Text("Clicking the File Shelf tile or pinned menu bar icon toggles the floating shelf immediately. Right-click or Option-click still opens controls.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .disabled(!utility.isEnabled)
    }

    private var lifecycleSection: some View {
        SettingsGroup("Staging & Lifecycle") {
            Toggle("Group Multi-File Drops into Stack", isOn: $utility.configuration.groupMultiFileDrops)
            Text("When dropping two or more items at once, keep them grouped together so you can drag them out as a batch.")
                .font(.caption)
                .foregroundStyle(.secondary)

            Toggle("Remove Items After Dragging Out", isOn: $utility.configuration.removeAfterDragOut)

            Toggle("Auto-Hide Shelf When Empty", isOn: $utility.configuration.autoHideWhenEmpty)

            Picker("Auto-Expire Staged Items", selection: $utility.configuration.autoExpireMinutes) {
                ForEach(FileShelfConfiguration.supportedAutoExpireMinutes, id: \.self) { minutes in
                    Text(FileShelfConfiguration.expireDisplayLabel(for: minutes)).tag(minutes)
                }
            }

            Toggle("Persist Staged Items Across Restarts", isOn: $utility.configuration.persistAcrossRestarts)

            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Currently Staged")
                    Text("\(utility.stagedItemCount) \(utility.stagedItemCount == 1 ? "item" : "items"). Local files are referenced in place and are never deleted when cleared.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Button("Clear Shelf") {
                    utility.clearAll()
                }
                .controlSize(.small)
                .disabled(utility.items.isEmpty)
            }
        }
        .disabled(!utility.isEnabled)
    }

    private var headerTint: Color {
        switch utility.healthState {
        case .active:
            return .blue
        case .needsPermission, .error:
            return .orange
        case .disabled:
            return .secondary
        }
    }
}
