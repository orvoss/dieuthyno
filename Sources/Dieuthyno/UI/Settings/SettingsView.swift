import Observation
import DieuthynoCore
import DieuthynoNotch
import SwiftUI

public enum SettingsSection: Hashable {
    case general
    case utilitiesOverview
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

    @State private var searchText: String = ""
    /// Last Notch tab shown, so the single "Notch" sidebar entry reopens where the user left off.
    @State private var selectedNotchTab: NotchSettingsTab = .general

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

    private var trimmedSearch: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var isSearching: Bool { !trimmedSearch.isEmpty }

    public var body: some View {
        let _ = registry.metadataRevision

        NavigationSplitView {
            List(selection: $navigation.selection) {
                dieuthynoSection

                ForEach(UtilityCategory.allCases.filter { $0 != .notch }) { category in
                    let entries = utilities(in: category)
                    if !entries.isEmpty || !isSearching {
                        Section(category.title) {
                            ForEach(entries) { entry in
                                utilityRow(entry.utility)
                            }
                        }
                    }
                }
            }
            .listStyle(.sidebar)
            .searchable(text: $searchText, placement: .sidebar, prompt: "Search")
            .navigationSplitViewColumnWidth(min: 175, ideal: 200, max: 240)
        } detail: {
            detailContent
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .environment(preferences)
        .frame(minWidth: 620, minHeight: 440)
        .onChange(of: navigation.selection) { _, newValue in
            if case .notch(let tab) = newValue {
                selectedNotchTab = tab
            }
        }
        .onAppear {
            if case .notch(let tab) = navigation.selection {
                selectedNotchTab = tab
            }
        }
    }

    // MARK: - Sidebar

    @ViewBuilder
    private var dieuthynoSection: some View {
        let showGeneral = matches("General")
        let showUtilities = matches("Utilities", "Overview", "Manage")
        let showNotch = matches("Notch") || notchUtilityMatches
        // Avoid duplicate tags: the main Notch row already represents `selectedNotchTab`.
        let notchTabs = matchingNotchTabs.filter { !(showNotch && $0 == selectedNotchTab) }

        if showGeneral || showUtilities || showNotch || !notchTabs.isEmpty {
            Section("dieuthyno") {
                if showGeneral {
                    Label("General", systemImage: "gearshape")
                        .tag(SettingsSection.general)
                }

                if showUtilities {
                    Label("Utilities", systemImage: "square.grid.2x2")
                        .tag(SettingsSection.utilitiesOverview)
                }

                if showNotch {
                    HStack(spacing: 6) {
                        Label("Notch", systemImage: UtilityCategory.notch.symbolName)
                        Spacer(minLength: 4)
                        Circle()
                            .fill(isNotchEnabled ? Color.green : Color.secondary.opacity(0.35))
                            .frame(width: 7, height: 7)
                            .help(isNotchEnabled ? "Notch is on" : "Notch is off")
                    }
                    .tag(SettingsSection.notch(selectedNotchTab))
                }

                ForEach(notchTabs) { tab in
                    NotchSettingsSidebarLabel(tab: tab)
                        .padding(.leading, 12)
                        .tag(SettingsSection.notch(tab))
                }
            }
        }
    }

    private func matches(_ candidates: String...) -> Bool {
        guard isSearching else { return true }
        return candidates.contains { $0.localizedCaseInsensitiveContains(trimmedSearch) }
    }

    private var notchUtility: (any DieuthynoUtility)? {
        registry.utility(withID: "notch")
    }

    private var isNotchEnabled: Bool {
        notchUtility?.isEnabled ?? false
    }

    private var notchUtilityMatches: Bool {
        guard isSearching, let descriptor = notchUtility?.descriptor else { return false }
        return descriptor.matches(searchText: trimmedSearch)
    }

    /// Individual Notch tabs surfaced directly in search results (never shown when the search box is empty).
    private var matchingNotchTabs: [NotchSettingsTab] {
        guard isSearching else { return [] }
        return NotchSettingsTab.allCases.filter {
            $0.title.localizedCaseInsensitiveContains(trimmedSearch)
        }
    }

    private func utilities(in category: UtilityCategory) -> [RegisteredUtility] {
        registry.entries.filter { entry in
            let descriptor = entry.utility.descriptor
            guard descriptor.id != "notch", descriptor.category == category else { return false }
            return descriptor.matches(searchText: trimmedSearch)
        }
    }

    private func utilityRow(_ utility: any DieuthynoUtility) -> some View {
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

    // MARK: - Detail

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
                    openUtility(utilityID)
                },
                onOpenUtilitiesOverview: {
                    navigation.selection = .utilitiesOverview
                },
                onQuit: onQuit
            )

        case .utilitiesOverview:
            UtilitiesOverviewView(
                registry: registry,
                preferences: preferences,
                onSelectUtility: { utilityID in
                    openUtility(utilityID)
                }
            )

        case .notch(let tab):
            NotchSettingsContainerView(
                tab: tab,
                isEnabled: isNotchEnabled,
                statusLabel: notchUtility?.healthState.statusLabel ?? "Unavailable",
                canToggle: notchUtility != nil,
                onSetEnabled: { enabled in
                    notchUtility?.isEnabled = enabled
                },
                onSelectTab: { newTab in
                    navigation.selection = .notch(newTab)
                }
            )

        case .utility(let utilityID):
            if let utility = registry.utility(withID: utilityID) {
                utility.makeSettingsView()
            } else {
                Text("Utility not found.")
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func openUtility(_ utilityID: String) {
        if utilityID == "notch" {
            navigation.selection = .notch(selectedNotchTab)
        } else {
            navigation.selection = .utility(utilityID)
        }
    }

    @ViewBuilder
    private func statusIndicator(for utility: any DieuthynoUtility) -> some View {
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

/// Unified Notch settings page: header with master toggle, tab pill bar, and the selected tab's content.
struct NotchSettingsContainerView: View {
    let tab: NotchSettingsTab
    let isEnabled: Bool
    let statusLabel: String
    let canToggle: Bool
    let onSetEnabled: (Bool) -> Void
    let onSelectTab: (NotchSettingsTab) -> Void

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            tabBar
            Divider()

            if !isEnabled {
                HStack(spacing: 8) {
                    Image(systemName: "info.circle.fill")
                        .foregroundStyle(.secondary)
                    Text("Notch is turned off. Turn it on to use these settings.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 8)
                .background(Color.primary.opacity(0.05))
            }

            NotchSettingsDetailView(tab: tab)
                .opacity(isEnabled ? 1 : 0.45)
                .disabled(!isEnabled)
                .animation(.easeInOut(duration: 0.15), value: isEnabled)
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Image(systemName: UtilityCategory.notch.symbolName)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(isEnabled ? Color.accentColor : .secondary)
                .frame(width: 30, height: 30)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.primary.opacity(0.06))
                )

            VStack(alignment: .leading, spacing: 1) {
                Text("Notch")
                    .font(.headline)
                HStack(spacing: 5) {
                    Circle()
                        .fill(isEnabled ? Color.green : Color.secondary.opacity(0.45))
                        .frame(width: 7, height: 7)
                    Text(statusLabel)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Spacer()

            if canToggle {
                Toggle(
                    "Notch",
                    isOn: Binding(
                        get: { isEnabled },
                        set: { onSetEnabled($0) }
                    )
                )
                .labelsHidden()
                .toggleStyle(.switch)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
    }

    private var tabBar: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(NotchSettingsTab.primaryTabs) { candidate in
                        pill(for: candidate)
                            .id(candidate)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 8)
            }
            .onAppear {
                proxy.scrollTo(tab, anchor: .center)
            }
            .onChange(of: tab) { _, newTab in
                withAnimation(.easeInOut(duration: 0.2)) {
                    proxy.scrollTo(newTab, anchor: .center)
                }
            }
        }
    }

    private func pill(for candidate: NotchSettingsTab) -> some View {
        let isSelected = candidate == tab
        return Button {
            onSelectTab(candidate)
        } label: {
            HStack(spacing: 5) {
                if candidate == .omnia {
                    NotchSettingsSidebarLabel(tab: candidate)
                        .labelStyle(.titleAndIcon)
                } else {
                    Image(systemName: candidate.symbolName)
                        .font(.system(size: 11, weight: .semibold))
                    Text(candidate.title)
                        .font(.system(size: 12, weight: isSelected ? .semibold : .regular))
                }
            }
            .foregroundStyle(isSelected ? Color.white : Color.primary)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(
                Capsule()
                    .fill(isSelected ? Color.accentColor : Color.primary.opacity(0.07))
            )
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
