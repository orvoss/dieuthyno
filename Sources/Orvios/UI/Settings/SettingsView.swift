import Observation
import OrviosNotch
import SwiftUI

public enum SettingsSection: Hashable {
    case general
    case notch(NotchSettingsTab)
    case utility(String)
}

@MainActor
@Observable
public final class SettingsNavigationState {
    public var selection: SettingsSection? = .general

    public init(selection: SettingsSection? = .general) {
        self.selection = selection
    }
}

public struct SettingsView: View {
    @Bindable var navigation: SettingsNavigationState
    @Bindable var registry: UtilityRegistry
    @Bindable var preferences: AppPreferences
    @Bindable var launchAtLogin: LaunchAtLoginManager
    @Bindable var updateManager: AppUpdateManager
    @Bindable var boringNotchBridge: BoringNotchBridge
    let onQuit: () -> Void

    public init(
        navigation: SettingsNavigationState,
        registry: UtilityRegistry,
        preferences: AppPreferences,
        launchAtLogin: LaunchAtLoginManager,
        updateManager: AppUpdateManager,
        boringNotchBridge: BoringNotchBridge,
        onQuit: @escaping () -> Void
    ) {
        self.navigation = navigation
        self.registry = registry
        self.preferences = preferences
        self.launchAtLogin = launchAtLogin
        self.updateManager = updateManager
        self.boringNotchBridge = boringNotchBridge
        self.onQuit = onQuit
    }

    public var body: some View {
        let _ = registry.stateRevision

        NavigationSplitView {
            List(selection: $navigation.selection) {
                Section("orvios") {
                    Label("General", systemImage: "gearshape")
                        .tag(SettingsSection.general)
                }

                Section("Notch") {
                    ForEach(NotchSettingsTab.allCases) { tab in
                        NotchSettingsSidebarLabel(tab: tab)
                            .tag(SettingsSection.notch(tab))
                    }
                }

                Section("Utilities") {
                    ForEach(registry.entries.filter { $0.id != "notch" }) { entry in
                        let utility = entry.utility
                        HStack(spacing: 6) {
                            Label(utility.descriptor.name, systemImage: utility.descriptor.symbolName)
                            Spacer(minLength: 4)
                            if preferences.isUtilityEffectivelyPinned(utility.id) {
                                Image(systemName: "pin.fill")
                                    .font(.system(size: 9, weight: .semibold))
                                    .foregroundStyle(Color.accentColor)
                                    .help("Shown in Menu Bar")
                            }
                            statusIndicator(for: utility)
                        }
                        .tag(SettingsSection.utility(utility.id))
                    }
                }
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 175, ideal: 190, max: 220)
        } detail: {
            detailContent
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .environment(preferences)
        .frame(minWidth: 620, minHeight: 440)
    }

    @ViewBuilder
    private var detailContent: some View {
        switch navigation.selection ?? .general {
        case .general:
            GeneralSettingsView(
                preferences: preferences,
                registry: registry,
                launchAtLogin: launchAtLogin,
                updateManager: updateManager,
                boringNotchBridge: boringNotchBridge,
                onSelectUtility: { utilityID in
                    if utilityID == "notch" {
                        navigation.selection = .notch(.general)
                    } else {
                        navigation.selection = .utility(utilityID)
                    }
                },
                onQuit: onQuit
            )

        case .notch(let tab):
            NotchSettingsDetailView(tab: tab)

        case .utility(let utilityID):
            if let utility = registry.utility(withID: utilityID) {
                utility.makeSettingsView()
            } else {
                Text("Utility not found.")
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private func statusIndicator(for utility: any OrviosUtility) -> some View {
        switch utility.healthState {
        case .active:
            Circle()
                .fill(Color.green)
                .frame(width: 7, height: 7)
        case .needsPermission, .error:
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 10))
                .foregroundStyle(.orange)
        case .disabled:
            Circle()
                .fill(Color.secondary.opacity(0.35))
                .frame(width: 7, height: 7)
        }
    }
}
