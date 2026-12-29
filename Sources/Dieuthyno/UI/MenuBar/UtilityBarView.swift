import AppKit
import DieuthynoCore
import SwiftUI

struct VisualEffectBackground: NSViewRepresentable {
    var material: NSVisualEffectView.Material = .popover
    var blendingMode: NSVisualEffectView.BlendingMode = .behindWindow

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = blendingMode
        view.state = .active
        view.isEmphasized = true
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.material = material
        nsView.blendingMode = blendingMode
    }
}

/// Tallest a utility popover's scrollable area may grow before it scrolls, based on the main screen
/// so a panel can never overflow the visible desktop (13"/14" laptops included).
@MainActor
private func maxPopoverScrollHeight() -> CGFloat {
    let screenHeight = NSScreen.main?.visibleFrame.height ?? 900
    return min(580, max(260, screenHeight - 140))
}

/// Wraps tall utility popovers in a height-clamped vertical scroll view.
/// Short popovers hug their intrinsic height; tall ones scroll instead of overflowing.
private struct ClampedPopoverScroll<Content: View>: View {
    private let maxHeight: CGFloat?
    private let content: Content

    init(maxHeight: CGFloat? = nil, @ViewBuilder content: () -> Content) {
        self.maxHeight = maxHeight
        self.content = content()
    }

    var body: some View {
        ScrollView(.vertical) {
            content
        }
        .fixedSize(horizontal: true, vertical: false)
        .frame(maxHeight: maxHeight ?? maxPopoverScrollHeight())
    }
}

private struct ContentSizePreferenceKey: PreferenceKey {
    static var defaultValue: CGSize = .zero
    static func reduce(value: inout CGSize, nextValue: () -> CGSize) {
        let next = nextValue()
        if next.width > 0 && next.height > 0 {
            value = next
        }
    }
}

/// Transient hub UI state owned by `StatusBarController`. The hub panel is reused via `orderOut`,
/// so state kept in the view's `@State` would survive dismissal; keeping it here lets the controller
/// reset it on dismiss and drive search focus / Escape handling from its key monitor.
@MainActor
@Observable
public final class HubPanelSessionState {
    public var searchText: String = ""
    public var showInactiveUtilities: Bool = false
    public var showHiddenUtilities: Bool = false
    public var focusSearchNonce: Int = 0
    public var clearFocusNonce: Int = 0

    public init() {}

    public func resetTransientState() {
        searchText = ""
        showInactiveUtilities = false
        showHiddenUtilities = false
        clearFocusNonce += 1
    }

    public func requestSearchFocus() {
        focusSearchNonce += 1
    }
}

public struct UtilityBarView: View {
    @Bindable var registry: UtilityRegistry
    let preferences: AppPreferences
    let launchAtLogin: LaunchAtLoginManager
    @Bindable var updateManager: AppUpdateManager
    @Bindable var session: HubPanelSessionState
    let onOpenSettings: (_ utilityID: String?) -> Void
    let onRequestDismiss: () -> Void
    let onQuit: () -> Void
    let onContentSizeChange: (CGSize) -> Void

    @FocusState private var isSearchFocused: Bool

    private static let hubColumnCount = 4

    public init(
        registry: UtilityRegistry,
        preferences: AppPreferences,
        launchAtLogin: LaunchAtLoginManager,
        updateManager: AppUpdateManager,
        session: HubPanelSessionState,
        onOpenSettings: @escaping (_ utilityID: String?) -> Void,
        onRequestDismiss: @escaping () -> Void,
        onQuit: @escaping () -> Void,
        onContentSizeChange: @escaping (CGSize) -> Void
    ) {
        self.registry = registry
        self.preferences = preferences
        self.launchAtLogin = launchAtLogin
        self.updateManager = updateManager
        self.session = session
        self.onOpenSettings = onOpenSettings
        self.onRequestDismiss = onRequestDismiss
        self.onQuit = onQuit
        self.onContentSizeChange = onContentSizeChange
    }

    private var trimmedSearch: String {
        session.searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var isSearching: Bool {
        !trimmedSearch.isEmpty
    }

    public var body: some View {
        // Touch `metadataRevision` so structural/health/enabled changes refresh the icon dock
        // without recomputing all tiles on 1 Hz telemetry ticks.
        let _ = registry.metadataRevision

        VStack(spacing: 0) {
            if let selected = registry.selectedUtility {
                detailView(for: selected)
                    .id(selected.id)
                    .transition(.opacity)
            } else {
                hubView
                    .transition(.opacity)
            }
        }
        .fixedSize()
        .background(VisualEffectBackground(material: .popover, blendingMode: .behindWindow))
        .clipShape(RoundedRectangle(cornerRadius: DieuthynoMetrics.panelCornerRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: DieuthynoMetrics.panelCornerRadius, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.75)
        )
        .background(
            GeometryReader { proxy in
                Color.clear
                    .preference(key: ContentSizePreferenceKey.self, value: proxy.size)
            }
        )
        .onPreferenceChange(ContentSizePreferenceKey.self) { newSize in
            guard newSize.width > 0, newSize.height > 0 else { return }
            onContentSizeChange(newSize)
        }
    }

    // MARK: - Hub

    private var hubView: some View {
        let visibleEntries = hubEntries
        let favoriteEntries = visibleEntries.filter { preferences.isUtilityFavoriteInHub($0.id) }
        let activeEntries = visibleEntries.filter {
            !preferences.isUtilityFavoriteInHub($0.id)
                && ($0.utility.isEnabled || $0.utility.healthState.needsAttention)
        }
        let inactiveEntries = visibleEntries.filter {
            !preferences.isUtilityFavoriteInHub($0.id)
                && !$0.utility.isEnabled
                && !$0.utility.healthState.needsAttention
        }
        let hasPrimaryEntries = !favoriteEntries.isEmpty || !activeEntries.isEmpty
        let attentionEntries = registry.entries.filter { $0.utility.healthState.needsAttention }
        let hiddenCount = hiddenUtilityCount

        return VStack(spacing: 0) {
            hubHeaderBar(hiddenCount: hiddenCount)

            hubSearchBar
                .padding(.horizontal, 12)
                .padding(.bottom, 8)

            if !isSearching, !attentionEntries.isEmpty {
                attentionCallout(entries: attentionEntries)
                    .padding(.horizontal, 12)
                    .padding(.bottom, 8)
            }

            Divider()
                .opacity(0.55)

            if isSearching {
                searchResultsSection
            } else {
                ClampedPopoverScroll(maxHeight: min(440, max(220, maxPopoverScrollHeight() - 120))) {
                    VStack(alignment: .leading, spacing: 10) {
                        if !favoriteEntries.isEmpty {
                            hubSection(
                                title: "Favorites",
                                symbolName: "star.fill",
                                symbolTint: .yellow,
                                entries: favoriteEntries,
                                showFavoriteBadge: false
                            )
                        }

                        if !activeEntries.isEmpty {
                            hubSection(
                                title: favoriteEntries.isEmpty ? nil : "Active",
                                symbolName: nil,
                                symbolTint: nil,
                                entries: activeEntries
                            )
                        }

                        if !inactiveEntries.isEmpty && (session.showInactiveUtilities || !hasPrimaryEntries) {
                            if hasPrimaryEntries {
                                Divider()
                                    .opacity(0.45)
                            }
                            hubSection(
                                title: hasPrimaryEntries ? "Off" : nil,
                                symbolName: nil,
                                symbolTint: nil,
                                entries: inactiveEntries
                            )
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 10)
                    .frame(width: DieuthynoMetrics.widePopoverWidth)
                }

                if (!inactiveEntries.isEmpty && hasPrimaryEntries) || hiddenCount > 0 {
                    Divider()
                        .opacity(0.55)

                    hubFooterBar(
                        inactiveCount: hasPrimaryEntries ? inactiveEntries.count : 0,
                        hiddenCount: hiddenCount
                    )
                }
            }

            if updateManager.shouldShowMenuBarBanner {
                Divider()
                    .opacity(0.7)

                UpdateBarBannerView(updateManager: updateManager)
                    .frame(width: DieuthynoMetrics.widePopoverWidth)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .frame(width: DieuthynoMetrics.widePopoverWidth)
    }

    private var hiddenUtilityCount: Int {
        registry.entries.filter { preferences.isUtilityHiddenInHub($0.id) }.count
    }

    private var hubEntries: [RegisteredUtility] {
        preferences.orderedHubEntries(
            from: registry.entries,
            includeHidden: session.showHiddenUtilities
        )
    }

    private func hubHeaderBar(hiddenCount: Int) -> some View {
        HStack(spacing: 8) {
            Text("dieuthyno")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.primary)

            let activeCount = registry.activeUtilitiesCount
            Text(activeCount == 0 ? "All off" : "\(activeCount) active")
                .font(.system(size: 10.5, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background(
                    Capsule(style: .continuous)
                        .fill(DieuthynoSurface.subtleFill)
                )

            Spacer(minLength: 4)

            DieuthynoIconButton(
                symbolName: "gearshape",
                tooltip: "dieuthyno Settings…"
            ) {
                onOpenSettings(registry.selectedUtilityID)
            }

            moreActionsMenu(hiddenCount: hiddenCount)
        }
        .padding(.horizontal, 12)
        .padding(.top, 10)
        .padding(.bottom, 8)
    }

    private var hubSearchBar: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)

            TextField("Search utilities…", text: $session.searchText)
                .textFieldStyle(.plain)
                .font(.system(size: 12))
                .focused($isSearchFocused)
                .onSubmit {
                    openTopSearchMatch()
                }

            if !session.searchText.isEmpty {
                Button {
                    session.searchText = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("Clear search")
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5.5)
        .background(
            RoundedRectangle(cornerRadius: DieuthynoMetrics.innerCornerRadius, style: .continuous)
                .fill(DieuthynoSurface.subtleFill)
        )
        .overlay(
            RoundedRectangle(cornerRadius: DieuthynoMetrics.innerCornerRadius, style: .continuous)
                .strokeBorder(DieuthynoSurface.hairlineStroke, lineWidth: 0.5)
        )
        .onChange(of: session.focusSearchNonce) { _, _ in
            isSearchFocused = true
        }
        .onChange(of: session.clearFocusNonce) { _, _ in
            isSearchFocused = false
        }
    }

    @ViewBuilder
    private func attentionCallout(entries: [RegisteredUtility]) -> some View {
        if let first = entries.first?.utility {
            let extraCount = entries.count - 1
            Button {
                toggleSelection(for: first.id)
            } label: {
                DieuthynoBanner(tint: .orange, padding: 8) {
                    HStack(spacing: 7) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(.orange)

                        VStack(alignment: .leading, spacing: 1) {
                            Text(
                                extraCount > 0
                                    ? "\(first.descriptor.shortName) & \(extraCount) more need attention"
                                    : "\(first.descriptor.shortName): \(first.healthState.statusLabel)"
                            )
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        }

                        Spacer(minLength: 4)

                        Image(systemName: "chevron.right")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .buttonStyle(.plain)
            .help("Open \(first.descriptor.name) to resolve")
        }
    }

    /// Splits entries into fixed-width rows so every tile column lines up and the section height
    /// is deterministic (no lazy grid measurement while sections toggle).
    private func hubRows(for entries: [RegisteredUtility]) -> [[RegisteredUtility]] {
        let columns = Self.hubColumnCount
        return stride(from: 0, to: entries.count, by: columns).map { start in
            Array(entries[start..<min(start + columns, entries.count)])
        }
    }

    @ViewBuilder
    private func hubSection(
        title: String?,
        symbolName: String?,
        symbolTint: Color?,
        entries: [RegisteredUtility],
        showFavoriteBadge: Bool = true
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if let title {
                HStack(spacing: 4) {
                    if let symbolName {
                        Image(systemName: symbolName)
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(symbolTint ?? .secondary)
                    }
                    Text(title)
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 4)
            }

            VStack(alignment: .leading, spacing: 4) {
                ForEach(hubRows(for: entries), id: \.first?.id) { row in
                    HStack(spacing: 4) {
                        ForEach(row) { entry in
                            tile(for: entry.utility, showFavoriteBadge: showFavoriteBadge)
                                .frame(maxWidth: .infinity)
                        }
                        ForEach(0..<(Self.hubColumnCount - row.count), id: \.self) { _ in
                            Color.clear
                                .frame(maxWidth: .infinity, maxHeight: 1)
                        }
                    }
                }
            }
        }
    }

    private func hubFooterBar(inactiveCount: Int, hiddenCount: Int) -> some View {
        HStack(spacing: 8) {
            if inactiveCount > 0 {
                Button {
                    withAnimation(.spring(response: 0.24, dampingFraction: 0.88)) {
                        session.showInactiveUtilities.toggle()
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: session.showInactiveUtilities ? "chevron.up" : "chevron.down")
                            .font(.system(size: 9, weight: .bold))
                        Text(session.showInactiveUtilities ? "Hide Off" : "Off (\(inactiveCount))")
                            .font(.system(size: 11, weight: .medium))
                    }
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3.5)
                    .background(
                        Capsule(style: .continuous)
                            .fill(DieuthynoSurface.subtleFill)
                    )
                    .contentShape(Capsule(style: .continuous))
                }
                .buttonStyle(.plain)
                .help(session.showInactiveUtilities ? "Collapse turned-off utilities" : "Show turned-off utilities")
            }

            Spacer(minLength: 4)

            if hiddenCount > 0 {
                Button {
                    withAnimation(.spring(response: 0.24, dampingFraction: 0.88)) {
                        session.showHiddenUtilities.toggle()
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: session.showHiddenUtilities ? "eye.slash" : "eye")
                            .font(.system(size: 9.5, weight: .semibold))
                        Text(session.showHiddenUtilities ? "Hide Hidden" : "Hidden (\(hiddenCount))")
                            .font(.system(size: 10.5, weight: .medium))
                    }
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3.5)
                    .background(
                        Capsule(style: .continuous)
                            .fill(DieuthynoSurface.subtleFill)
                    )
                    .contentShape(Capsule(style: .continuous))
                }
                .buttonStyle(.plain)
                .help(session.showHiddenUtilities ? "Hide utilities you've hidden from the dropdown" : "Show utilities you've hidden from the dropdown")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
    }

    /// Entries matching the current search, shared by the results list and Return-to-open.
    private var matchingSearchEntries: [RegisteredUtility] {
        preferences
            .orderedHubEntries(from: registry.entries, includeHidden: true)
            .filter { $0.utility.descriptor.matches(searchText: trimmedSearch) }
    }

    /// Opens (or invokes the direct action of) a search result, exactly like clicking its row.
    private func openSearchEntry(_ entry: RegisteredUtility) {
        session.searchText = ""
        if entry.utility.prefersDirectTileAction {
            onRequestDismiss()
            entry.utility.performDirectAction()
        } else {
            toggleSelection(for: entry.id)
        }
    }

    private func openTopSearchMatch() {
        guard isSearching, let first = matchingSearchEntries.first else { return }
        openSearchEntry(first)
    }

    private var searchResultsSection: some View {
        let matches = matchingSearchEntries

        return Group {
            if matches.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 18))
                        .foregroundStyle(.tertiary)
                    Text("No utilities matching “\(trimmedSearch)”")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
                .frame(width: DieuthynoMetrics.widePopoverWidth)
                .padding(.vertical, 24)
            } else {
                ClampedPopoverScroll(maxHeight: min(380, max(200, maxPopoverScrollHeight() - 120))) {
                    VStack(spacing: 2) {
                        ForEach(matches) { entry in
                            HubSearchResultRow(
                                utility: entry.utility,
                                isHiddenInHub: preferences.isUtilityHiddenInHub(entry.id),
                                onOpen: {
                                    openSearchEntry(entry)
                                },
                                onToggleEnabled: {
                                    toggleUtility(entry.utility)
                                }
                            )
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 8)
                    .frame(width: DieuthynoMetrics.widePopoverWidth)
                }
            }
        }
    }

    private func tile(for utility: any DieuthynoUtility, showFavoriteBadge: Bool = true) -> some View {
        let isSelected = registry.selectedUtilityID == utility.id
        return UtilityIconTileView(
            utility: utility,
            isSelected: isSelected,
            clickBehavior: preferences.tileClickBehavior,
            isPinned: preferences.isUtilityEffectivelyPinned(utility.id),
            isFavorite: preferences.isUtilityFavoriteInHub(utility.id),
            showFavoriteBadge: showFavoriteBadge,
            isHiddenInHub: preferences.isUtilityHiddenInHub(utility.id),
            onPrimaryAction: { optionPressed in
                handlePrimaryTileAction(utility: utility, optionPressed: optionPressed)
            },
            onToggleEnabled: {
                toggleUtility(utility)
            },
            onInspect: {
                toggleSelection(for: utility.id)
            },
            onTogglePin: {
                preferences.toggleUtilityPinned(utility.id)
            },
            onToggleFavorite: {
                preferences.toggleUtilityFavoriteInHub(utility.id)
            },
            onToggleHiddenInHub: {
                preferences.setUtilityHiddenInHub(
                    !preferences.isUtilityHiddenInHub(utility.id),
                    id: utility.id
                )
            },
            onOpenSettings: {
                onOpenSettings(utility.id)
            }
        )
    }

    // MARK: - Drill-down detail

    private func detailView(for selected: any DieuthynoUtility) -> some View {
        VStack(spacing: 0) {
            drillDownHeader(for: selected)

            Divider()
                .opacity(0.65)

            ClampedPopoverScroll {
                selected.makePopoverView(openSettings: {
                    onOpenSettings(selected.id)
                })
            }
        }
    }

    private func drillDownHeader(for selected: any DieuthynoUtility) -> some View {
        let isPinned = preferences.isUtilityEffectivelyPinned(selected.id)
        let isFavorite = preferences.isUtilityFavoriteInHub(selected.id)

        return HStack(spacing: 6) {
            Button {
                withAnimation(.spring(response: 0.24, dampingFraction: 0.88)) {
                    registry.selectedUtilityID = nil
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 10, weight: .bold))
                    Text("Utilities")
                        .font(.system(size: 11.5, weight: .medium))
                }
                .foregroundStyle(.secondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(DieuthynoSurface.subtleFill)
                )
                .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            }
            .buttonStyle(.plain)
            .help("Back to all utilities (Esc)")

            Spacer(minLength: 8)

            DieuthynoIconButton(
                symbolName: isFavorite ? "star.fill" : "star",
                tooltip: isFavorite ? "Remove from Favorites" : "Add to Favorites",
                tint: isFavorite ? .yellow : nil,
                isActive: isFavorite
            ) {
                preferences.toggleUtilityFavoriteInHub(selected.id)
            }

            DieuthynoIconButton(
                symbolName: isPinned ? "pin.fill" : "pin",
                tooltip: isPinned ? "Hide from Menu Bar" : "Show in Menu Bar",
                tint: isPinned ? .accentColor : nil,
                isActive: isPinned
            ) {
                preferences.toggleUtilityPinned(selected.id)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .frame(minWidth: DieuthynoMetrics.popoverWidth)
    }

    private func moreActionsMenu(hiddenCount: Int) -> some View {
        Menu {
            updateMenuSection

            Divider()

            Button("Settings…") {
                onOpenSettings(nil)
            }

            if hiddenCount > 0 {
                Button("Unhide All Utilities (\(hiddenCount))") {
                    preferences.unhideAllHubUtilities()
                    session.showHiddenUtilities = false
                }
            }

            Toggle(
                "Launch at Login",
                isOn: Binding(
                    get: { launchAtLogin.isEnabled },
                    set: { launchAtLogin.setEnabled($0) }
                )
            )

            Divider()

            Button("Quit dieuthyno") {
                onQuit()
            }
        } label: {
            DieuthynoIconMenuLabel(
                symbolName: "ellipsis",
                showsBadgeDot: updateManager.hasUpdate && !updateManager.isBusy
            )
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(updateManager.hasUpdate ? "More Actions (Update Available)" : "More Actions")
    }

    @ViewBuilder
    private var updateMenuSection: some View {
        switch updateManager.status {
        case .updateAvailable:
            let shortSha = updateManager.latestRelease?.shortSha ?? "latest"
            Button("Install Update (\(shortSha))") {
                updateManager.downloadAndInstallUpdate()
            }
            Button("View Release Notes") {
                updateManager.openReleasePage()
            }

        case .downloading(let progress):
            let percent = Int((progress * 100).rounded())
            Button("Downloading Update (\(percent)%)…") {}
                .disabled(true)
            Button("Cancel Update") {
                updateManager.cancelUpdate()
            }

        case .installing:
            Button("Installing Update…") {}
                .disabled(true)

        case .checking:
            Button("Checking for Updates…") {}
                .disabled(true)

        case .idle, .upToDate, .failed:
            Button("Check for Updates…") {
                updateManager.checkForUpdates(userInitiated: true)
            }
        }
    }

    private func handlePrimaryTileAction(utility: any DieuthynoUtility, optionPressed: Bool) {
        if utility.prefersDirectTileAction {
            if optionPressed {
                toggleSelection(for: utility.id)
            } else {
                onRequestDismiss()
                utility.performDirectAction()
            }
            return
        }

        let shouldQuickToggle: Bool
        switch preferences.tileClickBehavior {
        case .openControls:
            shouldQuickToggle = optionPressed
        case .quickToggle:
            shouldQuickToggle = !optionPressed
        }

        if shouldQuickToggle {
            toggleUtility(utility)
        } else {
            toggleSelection(for: utility.id)
        }
    }

    private func toggleUtility(_ utility: any DieuthynoUtility) {
        utility.toggle()
        if utility.healthState.needsAttention {
            withAnimation(.spring(response: 0.24, dampingFraction: 0.88)) {
                registry.selectedUtilityID = utility.id
            }
        } else if preferences.autoCloseAfterQuickToggle {
            onRequestDismiss()
        }
    }

    private func toggleSelection(for utilityID: String) {
        session.searchText = ""
        withAnimation(.spring(response: 0.24, dampingFraction: 0.88)) {
            if registry.selectedUtilityID == utilityID {
                registry.selectedUtilityID = nil
            } else {
                registry.selectedUtilityID = utilityID
            }
        }
    }
}

private struct HubSearchResultRow: View {
    let utility: any DieuthynoUtility
    let isHiddenInHub: Bool
    let onOpen: () -> Void
    let onToggleEnabled: () -> Void

    @State private var isHovering = false

    private var iconTint: Color {
        switch utility.healthState {
        case .active: return .accentColor
        case .needsPermission, .error: return .orange
        case .disabled: return .secondary
        }
    }

    var body: some View {
        HStack(spacing: 9) {
            Button(action: onOpen) {
                HStack(spacing: 9) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(DieuthynoSurface.iconBadgeFill(iconTint))
                            .frame(width: 26, height: 26)
                        Image(systemName: utility.descriptor.symbolName)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(iconTint)
                    }

                    VStack(alignment: .leading, spacing: 1) {
                        HStack(spacing: 5) {
                            Text(utility.descriptor.name)
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(.primary)
                                .lineLimit(1)

                            if isHiddenInHub {
                                Text("Hidden")
                                    .font(.system(size: 9, weight: .medium))
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 4)
                                    .padding(.vertical, 1)
                                    .background(Capsule().fill(DieuthynoSurface.subtleFill))
                            }
                        }

                        Text(
                            utility.healthState.needsAttention
                                ? utility.healthState.statusLabel
                                : utility.descriptor.subtitle
                        )
                        .font(.system(size: 10.5))
                        .foregroundStyle(utility.healthState.needsAttention ? .orange : .secondary)
                        .lineLimit(1)
                    }

                    Spacer(minLength: 4)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Toggle(
                "",
                isOn: Binding(
                    get: { utility.isEnabled },
                    set: { newValue in
                        if newValue != utility.isEnabled {
                            onToggleEnabled()
                        }
                    }
                )
            )
            .labelsHidden()
            .toggleStyle(.switch)
            .controlSize(.mini)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(
            RoundedRectangle(cornerRadius: DieuthynoMetrics.innerCornerRadius, style: .continuous)
                .fill(isHovering ? Color.primary.opacity(0.065) : Color.clear)
        )
        .onHover { isHovering = $0 }
    }
}

private struct UpdateBarBannerView: View {
    @Bindable var updateManager: AppUpdateManager

    var body: some View {
        Group {
            switch updateManager.status {
            case .updateAvailable:
                availableContent
            case .checking:
                checkingContent
            case .downloading(let progress):
                downloadingContent(progress: progress)
            case .installing:
                installingContent
            case .upToDate:
                upToDateContent
            case .failed(let message):
                failedContent(message: message)
            case .idle:
                EmptyView()
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .frame(minWidth: 288, maxWidth: .infinity, alignment: .leading)
    }

    private var availableContent: some View {
        HStack(spacing: 8) {
            Image(systemName: "arrow.down.circle.fill")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Color.accentColor)

            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 4) {
                    Text("Update Available")
                        .font(.system(size: 11.5, weight: .semibold))
                    if let shortSha = updateManager.latestRelease?.shortSha {
                        Text(shortSha)
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                }
                if let title = updateManager.latestRelease?.title, !title.isEmpty {
                    Text(title)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }

            Spacer(minLength: 4)

            Button("Update") {
                updateManager.downloadAndInstallUpdate()
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.mini)

            dismissButton
        }
        .help(updateManager.latestRelease?.title ?? "Install the latest build of dieuthyno")
    }

    private var checkingContent: some View {
        HStack(spacing: 8) {
            ProgressView()
                .controlSize(.small)
                .scaleEffect(0.75)
            Text("Checking for updates…")
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
            Spacer()
        }
    }

    private func downloadingContent(progress: Double) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text("Downloading update…")
                    .font(.system(size: 11.5, weight: .medium))
                Spacer()
                Text("\(Int((progress * 100).rounded()))%")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.secondary)
                Button("Cancel") {
                    updateManager.cancelUpdate()
                }
                .buttonStyle(.borderless)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            }

            ProgressView(value: progress, total: 1.0)
                .progressViewStyle(.linear)
        }
    }

    private var installingContent: some View {
        HStack(spacing: 8) {
            ProgressView()
                .controlSize(.small)
                .scaleEffect(0.75)
            Text("Installing update & relaunching…")
                .font(.system(size: 11.5, weight: .medium))
            Spacer()
        }
    }

    private var upToDateContent: some View {
        HStack(spacing: 8) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 13))
                .foregroundStyle(.green)

            VStack(alignment: .leading, spacing: 1) {
                Text("dieuthyno is up to date")
                    .font(.system(size: 11.5, weight: .medium))
                Text(updateManager.installedBuildLabel)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer()

            dismissButton
        }
    }

    private func failedContent(message: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 13))
                .foregroundStyle(.orange)

            VStack(alignment: .leading, spacing: 1) {
                Text("Update failed")
                    .font(.system(size: 11.5, weight: .semibold))
                Text(message)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }

            Spacer(minLength: 4)

            Button("Retry") {
                if updateManager.hasUpdate {
                    updateManager.downloadAndInstallUpdate()
                } else {
                    updateManager.checkForUpdates(userInitiated: true)
                }
            }
            .buttonStyle(.bordered)
            .controlSize(.mini)

            dismissButton
        }
        .help(message)
    }

    private var dismissButton: some View {
        Button {
            withAnimation(.easeInOut(duration: 0.16)) {
                updateManager.dismissBanner()
            }
        } label: {
            Image(systemName: "xmark")
                .font(.system(size: 9.5, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 18, height: 18)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Dismiss")
    }
}

/// Standalone translucent popover wrapper shown when a user clicks an individually pinned utility in the menu bar.
public struct PinnedUtilityPopoverView: View {
    @Bindable var registry: UtilityRegistry
    let preferences: AppPreferences
    let utilityID: String
    let onOpenSettings: (_ utilityID: String?) -> Void
    let onContentSizeChange: (CGSize) -> Void

    public init(
        registry: UtilityRegistry,
        preferences: AppPreferences,
        utilityID: String,
        onOpenSettings: @escaping (_ utilityID: String?) -> Void,
        onContentSizeChange: @escaping (CGSize) -> Void
    ) {
        self.registry = registry
        self.preferences = preferences
        self.utilityID = utilityID
        self.onOpenSettings = onOpenSettings
        self.onContentSizeChange = onContentSizeChange
    }

    public var body: some View {
        let _ = registry.metadataRevision

        Group {
            if let utility = registry.utility(withID: utilityID) {
                VStack(spacing: 0) {
                    pinnedHeader(for: utility)

                    Divider()
                        .opacity(0.65)

                    ClampedPopoverScroll {
                        utility.makePopoverView(openSettings: {
                            onOpenSettings(utility.id)
                        })
                    }
                }
                .id(utility.id)
            } else {
                EmptyView()
            }
        }
        .fixedSize()
        .background(VisualEffectBackground(material: .popover, blendingMode: .behindWindow))
        .clipShape(RoundedRectangle(cornerRadius: DieuthynoMetrics.panelCornerRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: DieuthynoMetrics.panelCornerRadius, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.75)
        )
        .background(
            GeometryReader { proxy in
                Color.clear
                    .preference(key: ContentSizePreferenceKey.self, value: proxy.size)
            }
        )
        .onPreferenceChange(ContentSizePreferenceKey.self) { newSize in
            guard newSize.width > 0, newSize.height > 0 else { return }
            onContentSizeChange(newSize)
        }
    }

    private func pinnedHeader(for utility: any DieuthynoUtility) -> some View {
        let isFavorite = preferences.isUtilityFavoriteInHub(utility.id)

        return HStack(spacing: 6) {
            HStack(spacing: 4) {
                Image(systemName: "pin.fill")
                    .font(.system(size: 9, weight: .bold))
                Text("Pinned")
                    .font(.system(size: 10.5, weight: .medium))
            }
            .foregroundStyle(.secondary)
            .padding(.horizontal, 8)
            .padding(.vertical, 3.5)
            .background(
                Capsule(style: .continuous)
                    .fill(DieuthynoSurface.subtleFill)
            )

            Spacer(minLength: 8)

            DieuthynoIconButton(
                symbolName: isFavorite ? "star.fill" : "star",
                tooltip: isFavorite ? "Remove from Favorites" : "Add to Favorites",
                tint: isFavorite ? .yellow : nil,
                isActive: isFavorite
            ) {
                preferences.toggleUtilityFavoriteInHub(utility.id)
            }

            DieuthynoIconButton(
                symbolName: "pin.slash",
                tooltip: "Hide from Menu Bar"
            ) {
                preferences.toggleUtilityPinned(utility.id)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .frame(minWidth: DieuthynoMetrics.popoverWidth)
    }
}
