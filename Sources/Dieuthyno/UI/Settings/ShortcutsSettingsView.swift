import DieuthynoCore
import DieuthynoNotch
import SwiftUI

/// Every global shortcut in dieuthyno on one page, grouped by the utility that owns it.
struct ShortcutsSettingsView: View {
    @Bindable var registry: UtilityRegistry
    let onSelectUtility: (String) -> Void

    private var notchUtility: (any DieuthynoUtility)? {
        registry.utility(withID: "notch")
    }

    private var entriesWithShortcuts: [RegisteredUtility] {
        registry.entries.filter { !$0.utility.settingsShortcuts.isEmpty }
    }

    var body: some View {
        let _ = registry.metadataRevision

        Form {
            Section {
                Text("Click a shortcut to change it. Each one can also be set on its utility's own page.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            ForEach(entriesWithShortcuts) { entry in
                utilitySection(entry.utility)
            }

            if let notchUtility {
                Section {
                    NotchShortcutRows()
                } header: {
                    header(for: notchUtility)
                }
            }
        }
        .formStyle(.grouped)
    }

    private func utilitySection(_ utility: any DieuthynoUtility) -> some View {
        let shortcuts = utility.settingsShortcuts
        return Section {
            ForEach(shortcuts) { item in
                LabeledContent(item.title) {
                    HotkeyRecorderControl(
                        shortcut: item.shortcut,
                        allowClear: item.allowClear,
                        excludingBindingID: item.id
                    )
                }
            }

            if shortcuts.contains(where: { $0.registrationFailed }) {
                Text("macOS couldn't register a shortcut here because something else already uses it. Try a different combination.")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        } header: {
            header(for: utility)
        }
    }

    private func header(for utility: any DieuthynoUtility) -> some View {
        HStack(spacing: 6) {
            Text(utility.descriptor.name)
            if !utility.isEnabled {
                Text("Off")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("Open Settings") {
                onSelectUtility(utility.id)
            }
            .buttonStyle(.link)
            .font(.caption)
            .accessibilityLabel("Open \(utility.descriptor.name) settings")
        }
    }
}
