import DieuthynoCore
import SwiftUI

/// Dedicated management page for every utility: search, filter by category, pin, configure and enable/disable.
public struct UtilitiesOverviewView: View {
    @Bindable var registry: UtilityRegistry
    @Bindable var preferences: AppPreferences
    let onSelectUtility: (String) -> Void

    @State private var searchText: String = ""
    @State private var categoryFilter: UtilityCategory?

    public init(
        registry: UtilityRegistry,
        preferences: AppPreferences,
        onSelectUtility: @escaping (String) -> Void
    ) {
        self.registry = registry
        self.preferences = preferences
        self.onSelectUtility = onSelectUtility
    }

    public var body: some View {
        let _ = registry.metadataRevision

        let utilities = registry.utilities
        let activeCount = utilities.filter { $0.healthState.isHealthyActive }.count
        let pinnedCount = utilities.filter { preferences.isUtilityEffectivelyPinned($0.id) }.count

        VStack(spacing: 0) {
            summaryBar(active: activeCount, pinned: pinnedCount, total: utilities.count)
            Divider()
            filterBar(pinned: pinnedCount)
            Divider()
            content
        }
    }

    // MARK: - Summary & filters

    private func summaryBar(active: Int, pinned: Int, total: Int) -> some View {
        HStack(spacing: 12) {
            summaryTile(value: active, label: "Active", symbol: "checkmark.circle.fill", tint: .green)
            summaryTile(value: pinned, label: "Pinned", symbol: "pin.fill", tint: .accentColor)
            summaryTile(value: total, label: "Total", symbol: "square.grid.2x2.fill", tint: .secondary)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
    }

    private func summaryTile(value: Int, label: String, symbol: String, tint: Color) -> some View {
        HStack(spacing: 8) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(tint)
            VStack(alignment: .leading, spacing: 0) {
                Text("\(value)")
                    .font(.title3.weight(.semibold))
                    .monospacedDigit()
                Text(label)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.primary.opacity(0.05))
        )
    }

    private func filterBar(pinned: Int) -> some View {
        HStack(spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField("Search Utilities", text: $searchText)
                    .textFieldStyle(.plain)
                if !searchText.isEmpty {
                    Button {
                        searchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(Color.primary.opacity(0.06))
            )

            Picker("Category", selection: $categoryFilter) {
                Text("All").tag(UtilityCategory?.none)
                ForEach(UtilityCategory.allCases) { category in
                    Text(category.title).tag(UtilityCategory?.some(category))
                }
            }
            .labelsHidden()
            .frame(maxWidth: 170)

            Menu {
                Button("Unpin All from Menu Bar") {
                    preferences.unpinAllUtilities()
                }
                .disabled(pinned == 0)

                Button("Unhide All in Hub") {
                    preferences.unhideAllHubUtilities()
                }
                .disabled(preferences.hiddenHubUtilityIDs.isEmpty)
            } label: {
                Label("Bulk Actions", systemImage: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
    }

    // MARK: - List

    private var visibleUtilities: [any DieuthynoUtility] {
        registry.utilities.filter { utility in
            if let categoryFilter, utility.descriptor.category != categoryFilter { return false }
            return utility.descriptor.matches(searchText: searchText)
        }
    }

    @ViewBuilder
    private var content: some View {
        let visible = visibleUtilities
        if visible.isEmpty {
            VStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 26))
                    .foregroundStyle(.secondary)
                Text("No utilities match your search.")
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            List {
                ForEach(UtilityCategory.allCases) { category in
                    let group = visible.filter { $0.descriptor.category == category }
                    if !group.isEmpty {
                        Section {
                            ForEach(group, id: \.id) { utility in
                                row(for: utility)
                            }
                        } header: {
                            Label(category.title, systemImage: category.symbolName)
                        }
                    }
                }
            }
            .listStyle(.inset)
        }
    }

    private func row(for utility: any DieuthynoUtility) -> some View {
        let descriptor = utility.descriptor
        let isPinned = preferences.isUtilityEffectivelyPinned(utility.id)
        let isFavorite = preferences.isUtilityFavoriteInHub(utility.id)
        let isHidden = preferences.isUtilityHiddenInHub(utility.id)

        return HStack(spacing: 10) {
            Image(systemName: descriptor.symbolName)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(utility.healthState.isHealthyActive ? descriptor.category.tint : .secondary)
                .frame(width: 26, height: 26)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(Color.primary.opacity(0.06))
                )

            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(descriptor.name)
                    if isHidden {
                        Text("Hidden")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Capsule().fill(Color.primary.opacity(0.06)))
                    }
                    if utility.healthState.needsAttention {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 10))
                            .foregroundStyle(.orange)
                            .help(utility.healthState.statusLabel)
                    }
                }
                Text(descriptor.subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            DieuthynoIconButton(
                symbolName: isFavorite ? "star.fill" : "star",
                tooltip: isFavorite ? "Remove from Favorites" : "Favorite in Hub",
                tint: isFavorite ? .yellow : nil,
                isActive: isFavorite
            ) {
                preferences.toggleUtilityFavoriteInHub(utility.id)
            }

            DieuthynoIconButton(
                symbolName: isPinned ? "pin.fill" : "pin",
                tooltip: isPinned ? "Hide from Menu Bar" : "Show in Menu Bar",
                tint: isPinned ? .accentColor : nil,
                isActive: isPinned
            ) {
                preferences.toggleUtilityPinned(utility.id)
            }

            DieuthynoIconButton(
                symbolName: isHidden ? "eye.slash.fill" : "eye",
                tooltip: isHidden ? "Show in Hub" : "Hide from Hub",
                tint: isHidden ? .orange : nil,
                isActive: isHidden
            ) {
                preferences.setUtilityHiddenInHub(!isHidden, id: utility.id)
            }

            Button("Configure") {
                onSelectUtility(utility.id)
            }
            .controlSize(.small)

            Toggle(
                descriptor.name,
                isOn: Binding(
                    get: { utility.isEnabled },
                    set: { utility.isEnabled = $0 }
                )
            )
            .labelsHidden()
            .toggleStyle(.switch)
            .controlSize(.small)
        }
        .padding(.vertical, 2)
    }
}
