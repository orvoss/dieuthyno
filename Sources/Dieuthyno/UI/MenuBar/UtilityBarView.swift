import AppKit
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
    private let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        ScrollView(.vertical) {
            content
        }
        .fixedSize(horizontal: true, vertical: false)
        .frame(maxHeight: maxPopoverScrollHeight())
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

public struct UtilityBarView: View {
    @Bindable var registry: UtilityRegistry
    let preferences: AppPreferences
    let launchAtLogin: LaunchAtLoginManager
    @Bindable var updateManager: AppUpdateManager
    let onOpenSettings: (_ utilityID: String?) -> Void
    let onRequestDismiss: () -> Void
    let onQuit: () -> Void
    let onContentSizeChange: (CGSize) -> Void

    @State private var showHiddenUtilities = false

    public init(
        registry: UtilityRegistry,
        preferences: AppPreferences,
        launchAtLogin: LaunchAtLoginManager,
        updateManager: AppUpdateManager,
        onOpenSettings: @escaping (_ utilityID: String?) -> Void,
        onRequestDismiss: @escaping () -> Void,
        onQuit: @escaping () -> Void,
        onContentSizeChange: @escaping (CGSize) -> Void
    ) {
        self.registry = registry
        self.preferences = preferences
        self.launchAtLogin = launchAtLogin
        self.updateManager = updateManager
        self.onOpenSettings = onOpenSettings
        self.onRequestDismiss = onRequestDismiss
        self.onQuit = onQuit
        self.onContentSizeChange = onContentSizeChange
    }

    public var body: some View {
        // Touch `metadataRevision` so structural/health/enabled changes refresh the icon dock
        // without recomputing all 25 tiles on 1 Hz telemetry ticks.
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
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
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

    // MARK: - Hub (tile grid)

    private var hubView: some View {
        VStack(spacing: 0) {
            iconDockStrip

            if hiddenUtilityCount > 0 {
                Divider()
                    .opacity(0.5)

                hiddenToggleStrip
            }

            if updateManager.shouldShowMenuBarBanner {
                Divider()
                    .opacity(0.75)

                UpdateBarBannerView(updateManager: updateManager)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
    }

    private var hiddenUtilityCount: Int {
        registry.entries.filter { preferences.isUtilityHiddenInHub($0.id) }.count
    }

    private var hubEntries: [RegisteredUtility] {
        preferences.orderedHubEntries(
            from: registry.entries,
            includeHidden: showHiddenUtilities
        )
    }

    private var hiddenToggleStrip: some View {
        HStack(spacing: 6) {
            Button {
                withAnimation(.spring(response: 0.24, dampingFraction: 0.88)) {
                    showHiddenUtilities.toggle()
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: showHiddenUtilities ? "eye.slash" : "eye")
                        .font(.system(size: 9.5, weight: .semibold))
                    Text(showHiddenUtilities ? "Hide Hidden" : "Show Hidden (\(hiddenUtilityCount))")
                        .font(.system(size: 10.5, weight: .medium))
                }
                .foregroundStyle(.secondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(
                    Capsule(style: .continuous)
                        .fill(Color.primary.opacity(0.06))
                )
                .contentShape(Capsule(style: .continuous))
            }
            .buttonStyle(.plain)
            .help(showHiddenUtilities ? "Hide utilities you've hidden from the hub" : "Show utilities you've hidden from the hub")

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
    }

    private var iconDockStrip: some View {
        HStack(spacing: 6) {
            utilityIconsContainer

            Rectangle()
                .fill(Color.primary.opacity(0.12))
                .frame(width: 1, height: 36)
                .padding(.horizontal, 2)

            hubActionsStack
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
    }

    @ViewBuilder
    private var utilityIconsContainer: some View {
        let entries = hubEntries
        let count = entries.count
        if count <= 5 {
            HStack(spacing: 4) {
                ForEach(entries) { entry in
                    tile(for: entry.utility)
                }
            }
        } else {
            let columnCount = count == 6 ? 3 : (count <= 8 ? 4 : 5)
            let columns = Array(repeating: GridItem(.fixed(68), spacing: 4), count: columnCount)
            LazyVGrid(columns: columns, spacing: 6) {
                ForEach(entries) { entry in
                    tile(for: entry.utility)
                }
            }
        }
    }

    private func tile(for utility: any DieuthynoUtility) -> some View {
        let isSelected = registry.selectedUtilityID == utility.id
        return UtilityIconTileView(
            utility: utility,
            isSelected: isSelected,
            clickBehavior: preferences.tileClickBehavior,
            isPinned: preferences.isUtilityEffectivelyPinned(utility.id),
            isFavorite: preferences.isUtilityFavoriteInHub(utility.id),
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
                .opacity(0.75)

            ClampedPopoverScroll {
                selected.makePopoverView(openSettings: {
                    onOpenSettings(selected.id)
                })
            }

            Divider()
                .opacity(0.6)

            UtilityPopoverPinFooter(
                utilityID: selected.id,
                preferences: preferences
            )
        }
    }

    private func drillDownHeader(for selected: any DieuthynoUtility) -> some View {
        HStack(spacing: 8) {
            Button {
                withAnimation(.spring(response: 0.24, dampingFraction: 0.88)) {
                    registry.selectedUtilityID = nil
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 10, weight: .bold))
                    Text("All Utilities")
                        .font(.system(size: 11.5, weight: .medium))
                }
                .foregroundStyle(.secondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(Color.primary.opacity(0.05))
                )
                .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            }
            .buttonStyle(.plain)
            .help("Back to all utilities")

            Spacer(minLength: 8)

            Text(selected.descriptor.shortName)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(.primary)
                .lineLimit(1)

            HubActionIconButton(
                symbolName: "gearshape",
                tooltip: "\(selected.descriptor.name) Settings…"
            ) {
                onOpenSettings(selected.id)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .frame(minWidth: 288)
    }

    private var hubActionsStack: some View {
        VStack(spacing: 4) {
            HubActionIconButton(
                symbolName: "gearshape",
                tooltip: "dieuthyno Settings…"
            ) {
                onOpenSettings(registry.selectedUtilityID)
            }

            Menu {
                updateMenuSection

                Divider()

                Button("Settings…") {
                    onOpenSettings(nil)
                }

                if hiddenUtilityCount > 0 {
                    Button("Unhide All Utilities (\(hiddenUtilityCount))") {
                        preferences.unhideAllHubUtilities()
                        showHiddenUtilities = false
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
                ZStack(alignment: .topTrailing) {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 26, height: 22)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(Color.primary.opacity(0.05))
                        )

                    if updateManager.hasUpdate && !updateManager.isBusy {
                        Circle()
                            .fill(Color.accentColor)
                            .frame(width: 6, height: 6)
                            .offset(x: 1, y: -1)
                    }
                }
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help(updateManager.hasUpdate ? "More Actions (Update Available)" : "More Actions")
        }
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
        withAnimation(.spring(response: 0.24, dampingFraction: 0.88)) {
            if registry.selectedUtilityID == utilityID {
                registry.selectedUtilityID = nil
            } else {
                registry.selectedUtilityID = utilityID
            }
        }
    }
}

private struct HubActionIconButton: View {
    let symbolName: String
    let tooltip: String
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbolName)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(isHovering ? .primary : .secondary)
                .frame(width: 26, height: 22)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(Color.primary.opacity(isHovering ? 0.11 : 0.05))
                )
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        .help(tooltip)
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
                    ClampedPopoverScroll {
                        utility.makePopoverView(openSettings: {
                            onOpenSettings(utility.id)
                        })
                    }

                    Divider()
                        .opacity(0.6)

                    UtilityPopoverPinFooter(
                        utilityID: utility.id,
                        preferences: preferences
                    )
                }
                .id(utility.id)
            } else {
                EmptyView()
            }
        }
        .fixedSize()
        .background(VisualEffectBackground(material: .popover, blendingMode: .behindWindow))
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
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
}
