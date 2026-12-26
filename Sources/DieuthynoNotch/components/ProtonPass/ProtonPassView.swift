//
//  ProtonPassView.swift
//  boringNotch
//

import AppKit
import Defaults
import SwiftUI

struct ProtonPassView: View {
    @EnvironmentObject var vm: BoringViewModel
    @ObservedObject var manager = ProtonPassManager.shared
    @ObservedObject var coordinator = BoringViewCoordinator.shared

    @State private var hostWindow: NSWindow?
    @State private var focusTrigger: Int = 0
    @State private var copiedInstallCommand: Bool = false
    @State private var unlockCode: String = ""
    @State private var keyMonitor: Any?
    @State private var rightMode: RightPaneMode = .detail
    @State private var pendingConfirmation: PendingConfirmation?
    /// Identifies the open form's running submission, so only its own result closes the form.
    @State private var formSubmission: UUID?

    /// What the right-hand pane currently shows.
    private enum RightPaneMode: Equatable {
        case detail
        case generator
        case form(ProtonPassFormMode)
    }

    private enum PendingConfirmation: Equatable {
        case trash(ProtonPassItem)
        case delete(ProtonPassItem)

        var item: ProtonPassItem {
            switch self {
            case .trash(let item), .delete(let item): return item
            }
        }

        var question: String {
            switch self {
            case .trash(let item): return "Move “\(item.title)” to trash?"
            case .delete(let item): return "Permanently delete “\(item.title)”?"
            }
        }
    }

    var body: some View {
        Group {
            switch manager.authState {
            case .idle, .checking:
                checkingStateView
            case .notInstalled:
                notInstalledStateView
            case .notAuthenticated:
                notAuthenticatedStateView
            case .loggingIn(let url, let isFinishing):
                loggingInStateView(url: url, isFinishing: isFinishing)
            case .sessionLocked:
                sessionLockedStateView
            case .error(let message):
                errorStateView(message: message)
            case .authenticated:
                authenticatedSplitView
            }
        }
        .padding(.horizontal, 8)
        .padding(.top, 4)
        .padding(.bottom, 6)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(
            ProtonPassWindowAccessor { window in
                if hostWindow !== window {
                    hostWindow = window
                    if vm.notchState == .open && coordinator.currentView == .protonPass {
                        ProtonPassWindowFocus.enableKeyFocusAndMakeKey(for: window)
                        focusTrigger += 1
                    }
                }
            }
        )
        .onAppear {
            manager.handleTabOpened()
            installKeyMonitor()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) {
                if vm.notchState == .open && coordinator.currentView == .protonPass {
                    ProtonPassWindowFocus.enableKeyFocusAndMakeKey(for: hostWindow)
                    focusTrigger += 1
                }
            }
        }
        .onDisappear {
            removeKeyMonitor()
            manager.handleTabHidden()
            vm.isSearchFieldActive = false
            ProtonPassWindowFocus.disableKeyFocusIfAppropriate(
                for: hostWindow,
                currentView: coordinator.currentView,
                isOpen: vm.notchState == .open
            )
        }
        .onReceive(NotificationCenter.default.publisher(for: .protonPassDidCopy)) { note in
            vm.isSearchFieldActive = false
            let viaShortcut = (note.userInfo?["viaShortcut"] as? Bool) ?? false
            if viaShortcut {
                // Keyboard flow (⌘1–⌘4): stay key so the next shortcut keeps working. The notch stays open
                // for the keep-open countdown; clicking the target app hands focus over for pasting.
                return
            }
            // Mouse / Return flow: immediately return keyboard focus to the user's browser/app so Cmd+V works,
            // while the notch remains open for the keep-open countdown.
            ProtonPassWindowFocus.disableKeyFocusKeepOpen(for: hostWindow)
        }
        .onChange(of: manager.selectedItemId) {
            pendingConfirmation = nil
        }
        .onReceive(NotificationCenter.default.publisher(for: .protonPassFocusSearch)) { _ in
            if vm.notchState == .open && coordinator.currentView == .protonPass {
                ProtonPassWindowFocus.enableKeyFocusAndMakeKey(for: hostWindow)
                focusTrigger += 1
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { note in
            guard let resignedWindow = note.object as? NSWindow, resignedWindow === hostWindow else { return }
            vm.isSearchFieldActive = false
        }
        .onChange(of: manager.authState) { _, newState in
            if case .sessionLocked = newState,
               vm.notchState == .open && coordinator.currentView == .protonPass {
                ProtonPassWindowFocus.enableKeyFocusAndMakeKey(for: hostWindow)
                focusTrigger += 1
            }
        }
    }

    // MARK: - Authenticated Split-Pane View

    private var authenticatedSplitView: some View {
        HStack(spacing: 10) {
            leftSearchPane
                .frame(width: 232)

            Rectangle()
                .fill(Color.white.opacity(0.08))
                .frame(width: 1)
                .padding(.vertical, 2)

            rightContentPane
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @ViewBuilder
    private var rightContentPane: some View {
        switch rightMode {
        case .detail:
            rightDetailPane
        case .generator:
            ProtonPassGeneratorView(
                onCopy: { manager.copyGeneratedSecret($0) },
                onVisibilityChange: { manager.setGeneratedSecretVisible($0) },
                onClose: { rightMode = .detail }
            )
        case .form(let mode):
            ProtonPassItemFormView(
                mode: mode,
                vaults: manager.writableVaults,
                defaultShareId: manager.defaultWriteShareId,
                status: manager.actionStatus,
                isSubmitting: formSubmission != nil,
                onSubmit: { submitForm(mode, $0) },
                onCancel: {
                    vm.isSearchFieldActive = false
                    rightMode = .detail
                },
                onFocusChange: { focused in vm.isSearchFieldActive = focused },
                onDismissStatus: { manager.dismissActionStatus() }
            )
            .id(mode)
        }
    }

    private func submitForm(_ mode: ProtonPassFormMode, _ values: ProtonPassFormValues) {
        guard formSubmission == nil else { return }
        let submission = UUID()
        formSubmission = submission
        let onFinish: (Bool) -> Void = { succeeded in
            guard formSubmission == submission else { return }
            formSubmission = nil
            if succeeded, case .form = rightMode {
                rightMode = .detail
            }
        }

        switch mode {
        case .newLogin:
            manager.createLogin(
                shareId: values.shareId,
                title: values.title,
                username: values.username,
                email: values.email,
                password: values.password,
                url: values.url,
                onFinish: onFinish
            )
        case .newNote:
            manager.createNote(shareId: values.shareId, title: values.title, note: values.note, onFinish: onFinish)
        case .newAlias:
            manager.createAlias(
                shareId: values.shareId,
                prefix: values.aliasPrefix,
                title: values.title,
                onFinish: onFinish
            )
        case .edit(let item):
            manager.updateItem(
                item,
                title: values.title,
                username: values.username,
                email: values.email,
                onFinish: onFinish
            )
        }
    }

    private func openForm(_ mode: ProtonPassFormMode) {
        manager.dismissActionStatus()
        pendingConfirmation = nil
        formSubmission = nil
        rightMode = .form(mode)
    }

    // MARK: - Toolbar (generator, new item, lock, refresh)

    private var toolbarButtons: some View {
        HStack(spacing: 5) {
            Menu {
                Button("New Login") { openForm(.newLogin) }
                Button("New Note") { openForm(.newNote) }
                Button("New Hide-My-Email Alias") { openForm(.newAlias) }
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.6))
                    .frame(width: 22, height: 22)
                    .background(RoundedRectangle(cornerRadius: 5).fill(Color.white.opacity(0.06)))
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .disabled(manager.writableVaults.isEmpty)
            .help("Create a login, note or alias")
            .accessibilityLabel("Create a login, note or alias")

            ProtonPassHeaderIconButton(
                systemName: "wand.and.stars",
                help: "Password generator",
                tint: rightMode == .generator ? ProtonPassPalette.violetBright : .white.opacity(0.6)
            ) {
                pendingConfirmation = nil
                rightMode = rightMode == .generator ? .detail : .generator
            }

            ProtonPassHeaderIconButton(systemName: "lock.fill", help: "Lock Proton Pass") {
                rightMode = .detail
                manager.lockSession()
            }

            Button {
                manager.refresh(force: true)
            } label: {
                ProtonPassRefreshIcon(isSpinning: manager.isLoading)
                    .frame(width: 22, height: 22)
                    .background(
                        RoundedRectangle(cornerRadius: 5)
                            .fill(Color.white.opacity(0.06))
                    )
            }
            .buttonStyle(.plain)
            .help("Refresh vaults (⌘R)")
            .accessibilityLabel("Refresh vaults")
        }
    }

    private func itemActionsMenu(for item: ProtonPassItem) -> some View {
        Menu {
            Button(item.pinned ? "Unpin" : "Pin") {
                manager.setPinned(item, pinned: !item.pinned)
            }
            Button(item.isFavorite ? "Remove from Favorites" : "Add to Favorites") {
                manager.setFavorite(item, favorite: !item.isFavorite)
            }
            Button("Edit…") {
                openForm(.edit(item))
            }
            Divider()
            Button("Move to Trash") {
                pendingConfirmation = .trash(item)
            }
            Button("Delete Permanently…") {
                pendingConfirmation = .delete(item)
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 10.5, weight: .bold))
                .foregroundStyle(.white.opacity(0.6))
                .frame(width: 22, height: 22)
                .background(RoundedRectangle(cornerRadius: 5).fill(Color.white.opacity(0.06)))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Item actions")
    }

    private func confirmationBar(_ pending: PendingConfirmation) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 10))
                .foregroundStyle(ProtonPassPalette.amber)
            Text(pending.question)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(.white.opacity(0.9))
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 4)
            Button("CANCEL") { pendingConfirmation = nil }
                .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                .buttonStyle(.plain)
                .foregroundStyle(.white.opacity(0.75))
            Button("CONFIRM") {
                switch pending {
                case .trash(let item): manager.trashItem(item)
                case .delete(let item): manager.deleteItem(item)
                }
                pendingConfirmation = nil
            }
            .font(.system(size: 9.5, weight: .bold, design: .monospaced))
            .buttonStyle(.plain)
            .foregroundStyle(ProtonPassPalette.coral)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(
            RoundedRectangle(cornerRadius: 6)
                .fill(ProtonPassPalette.amber.opacity(0.1))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(ProtonPassPalette.amber.opacity(0.35), lineWidth: 1))
        )
    }

    // MARK: - Left Pane (Search + Category Filter + List)

    private var leftSearchPane: some View {
        VStack(spacing: 6) {
            // Search box
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.45))

                ProtonPassSearchField(
                    text: $manager.searchQuery,
                    placeholder: "Search Proton Pass...",
                    focusTrigger: focusTrigger,
                    onMoveUp: { manager.selectPreviousItem() },
                    onMoveDown: { manager.selectNextItem() },
                    onSubmit: { manager.copyPrimaryAction() },
                    onEscape: { handleEscape() },
                    onFocusChange: { focused in
                        vm.isSearchFieldActive = focused
                    }
                )
                .frame(height: 18)

                if manager.isLoading {
                    ProgressView()
                        .controlSize(.mini)
                        .scaleEffect(0.75)
                } else if !manager.searchQuery.isEmpty {
                    Button {
                        manager.searchQuery = ""
                        focusTrigger += 1
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(.white.opacity(0.42))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 7)
                    .fill(Color.white.opacity(0.07))
                    .overlay(
                        RoundedRectangle(cornerRadius: 7)
                            .stroke(
                                vm.isSearchFieldActive
                                    ? ProtonPassPalette.violet.opacity(0.6)
                                    : Color.white.opacity(0.1),
                                lineWidth: 1
                            )
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: 7))
            .onTapGesture {
                ProtonPassWindowFocus.enableKeyFocusAndMakeKey(for: hostWindow)
                focusTrigger += 1
            }

            // Compact filter row: vault switcher (multiple vaults) + type pills (multiple item types)
            let categories = manager.availableCategories
            let hasMultipleVaults = manager.vaults.count > 1
            if categories.count > 2 || hasMultipleVaults {
                HStack(spacing: 4) {
                    if hasMultipleVaults {
                        vaultSwitcherMenu
                    }

                    if categories.count > 2 {
                        categoryPills(categories)
                    } else {
                        Spacer(minLength: 0)
                    }
                }
            }

            // Partial vault error banner or offline-cache status banner
            if case .authenticated = manager.authState {
                if let err = manager.errorMessage, !err.isEmpty {
                    partialErrorBanner(err)
                } else if manager.isShowingCachedData {
                    offlineCacheBanner
                }
            }

            // Results list
            let results = manager.filteredItems
            // Resolve the selection once; the row builder only compares ids (O(1) per row).
            let selectedID = manager.selectedItemId ?? results.first?.id
            if results.isEmpty {
                VStack(spacing: 4) {
                    Spacer()
                    Image(systemName: manager.searchQuery.isEmpty ? "tray" : "magnifyingglass")
                        .font(.system(size: 15))
                        .foregroundStyle(.white.opacity(0.3))
                    Text(manager.searchQuery.isEmpty ? "No items in vaults" : "No matches")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.white.opacity(0.45))
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView(.vertical, showsIndicators: false) {
                        LazyVStack(spacing: 3) {
                            ForEach(results) { item in
                                itemRow(item: item, isSelected: item.id == selectedID)
                                    .id(item.id)
                            }
                        }
                        .padding(.bottom, 2)
                    }
                    .onChange(of: manager.selectedItemId) { _, newId in
                        if let newId {
                            withAnimation(.easeOut(duration: 0.15)) {
                                proxy.scrollTo(newId, anchor: .center)
                            }
                        }
                    }
                }
            }
        }
    }

    private func vaultMenuTitle(_ vault: ProtonPassVault) -> String {
        var title = vault.menuLabel
        if let updated = vault.lastUpdated {
            title += " · " + updated.formatted(.relative(presentation: .named))
        }
        return title
    }

    private var selectedVaultName: String? {
        guard let shareId = manager.selectedVaultShareId else { return nil }
        return manager.vaults.first(where: { $0.shareId == shareId })?.name
    }

    private var vaultSwitcherMenu: some View {
        let isFiltered = manager.selectedVaultShareId != nil
        return Menu {
            Button {
                manager.selectedVaultShareId = nil
            } label: {
                if !isFiltered {
                    Label("All Vaults", systemImage: "checkmark")
                } else {
                    Text("All Vaults")
                }
            }

            Divider()

            ForEach(manager.vaults) { vault in
                Button {
                    manager.selectedVaultShareId = vault.shareId
                } label: {
                    if manager.selectedVaultShareId == vault.shareId {
                        Label(vaultMenuTitle(vault), systemImage: "checkmark")
                    } else {
                        Text(vaultMenuTitle(vault))
                    }
                }
            }
        } label: {
            HStack(spacing: 3) {
                Image(systemName: "tray.2.fill")
                    .font(.system(size: 8.5, weight: .semibold))
                Text(selectedVaultName ?? "All")
                    .font(.system(size: 9.5, weight: isFiltered ? .bold : .medium, design: .monospaced))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: 72, alignment: .leading)
                Image(systemName: "chevron.down")
                    .font(.system(size: 6.5, weight: .bold))
                    .opacity(0.7)
            }
            .foregroundStyle(isFiltered ? .white : .white.opacity(0.52))
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(
                Capsule()
                    .fill(isFiltered ? ProtonPassPalette.violet.opacity(0.32) : Color.white.opacity(0.05))
                    .overlay(
                        Capsule()
                            .stroke(
                                isFiltered ? ProtonPassPalette.violet.opacity(0.65) : Color.white.opacity(0.08),
                                lineWidth: 1
                            )
                    )
            )
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Filter by vault")
    }

    private func partialErrorBanner(_ message: String) -> some View {
        HStack(spacing: 5) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 9.5))
                .foregroundStyle(ProtonPassPalette.amber)

            Text(message)
                .font(.system(size: 9.5, weight: .medium))
                .foregroundStyle(ProtonPassPalette.amber.opacity(0.92))
                .lineLimit(1)
                .truncationMode(.tail)
                .help(message)

            Spacer(minLength: 2)

            Button {
                manager.errorMessage = nil
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(ProtonPassPalette.amber.opacity(0.8))
                    .frame(width: 14, height: 14)
            }
            .buttonStyle(.plain)
            .help("Dismiss")
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 4)
        .background(
            RoundedRectangle(cornerRadius: 6)
                .fill(ProtonPassPalette.amber.opacity(0.12))
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(ProtonPassPalette.amber.opacity(0.35), lineWidth: 1)
                )
        )
    }

    private var offlineCacheBanner: some View {
        HStack(spacing: 5) {
            if manager.isLoading {
                Image(systemName: "arrow.triangle.2.circlepath")
                    .font(.system(size: 8.5, weight: .semibold))
                    .foregroundStyle(ProtonPassPalette.violetBright)
                Text("Offline save · Updating…")
                    .font(.system(size: 9, weight: .medium))
                    .foregroundStyle(.white.opacity(0.68))
                    .lineLimit(1)
            } else {
                Image(systemName: "icloud.slash")
                    .font(.system(size: 8.5, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.5))
                if let savedAt = manager.lastUpdated {
                    Text("Offline save · \(savedAt.formatted(.relative(presentation: .named)))")
                        .font(.system(size: 9, weight: .medium))
                        .foregroundStyle(.white.opacity(0.58))
                        .lineLimit(1)
                        .truncationMode(.tail)
                } else {
                    Text("Offline save")
                        .font(.system(size: 9, weight: .medium))
                        .foregroundStyle(.white.opacity(0.58))
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 2)

            if !manager.isLoading {
                Button("RETRY") {
                    manager.refresh(force: true)
                }
                .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                .buttonStyle(.plain)
                .foregroundStyle(ProtonPassPalette.violetBright)
            }
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 3.5)
        .background(
            RoundedRectangle(cornerRadius: 6)
                .fill(manager.isLoading ? ProtonPassPalette.violet.opacity(0.12) : Color.white.opacity(0.05))
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(
                            manager.isLoading ? ProtonPassPalette.violet.opacity(0.32) : Color.white.opacity(0.1),
                            lineWidth: 1
                        )
                )
        )
    }

    private func categoryPills(_ categories: [ProtonPassFilterCategory]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 4) {
                ForEach(categories) { category in
                    let isSelected = manager.selectedCategory == category
                    Button {
                        withAnimation(.easeOut(duration: 0.14)) {
                            manager.selectedCategory = category
                        }
                    } label: {
                        Text(category.label)
                            .font(.system(size: 9.5, weight: isSelected ? .bold : .medium, design: .monospaced))
                            .foregroundStyle(isSelected ? .white : .white.opacity(0.52))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(
                                Capsule()
                                    .fill(
                                        isSelected
                                            ? ProtonPassPalette.violet.opacity(0.32)
                                            : Color.white.opacity(0.05)
                                    )
                                    .overlay(
                                        Capsule()
                                            .stroke(
                                                isSelected
                                                    ? ProtonPassPalette.violet.opacity(0.65)
                                                    : Color.white.opacity(0.08),
                                                lineWidth: 1
                                            )
                                    )
                            )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func itemRow(item: ProtonPassItem, isSelected: Bool) -> some View {
        Button {
            manager.selectItem(item)
        } label: {
            HStack(spacing: 8) {
                ProtonPassItemBadge(item: item, size: 24)

                VStack(alignment: .leading, spacing: 1.5) {
                    HStack(spacing: 4) {
                        Text(item.title)
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(.white.opacity(isSelected ? 0.98 : 0.85))
                            .lineLimit(1)
                            .truncationMode(.tail)

                        Spacer(minLength: 2)

                        if item.pinned {
                            Image(systemName: "pin.fill")
                                .font(.system(size: 7.5, weight: .bold))
                                .foregroundStyle(.white.opacity(0.4))
                        }

                        if item.sharedWithMe {
                            Image(systemName: "person.2.fill")
                                .font(.system(size: 7.5, weight: .bold))
                                .foregroundStyle(ProtonPassPalette.emerald.opacity(0.7))
                        }

                        if item.hasTotp {
                            Text("2FA")
                                .font(.system(size: 8, weight: .bold, design: .monospaced))
                                .foregroundStyle(ProtonPassPalette.violetBright)
                                .padding(.horizontal, 4)
                                .padding(.vertical, 1.5)
                                .background(
                                    RoundedRectangle(cornerRadius: 3)
                                        .fill(ProtonPassPalette.violet.opacity(0.22))
                                )
                        }
                    }

                    if let subtitle = item.primarySubtitle {
                        Text(subtitle)
                            .font(.system(size: 10, weight: .regular))
                            .foregroundStyle(.white.opacity(isSelected ? 0.62 : 0.42))
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: 6)
                    .fill(isSelected ? ProtonPassPalette.violet.opacity(0.18) : Color.clear)
                    .overlay(
                        RoundedRectangle(cornerRadius: 6)
                            .stroke(
                                isSelected ? ProtonPassPalette.violet.opacity(0.5) : Color.clear,
                                lineWidth: 1
                            )
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.plain)
    }

    // MARK: - Right Pane (Header + Click-to-Copy Boxes)

    @ViewBuilder
    private var rightDetailPane: some View {
        if let item = manager.selectedItem {
            VStack(spacing: 7) {
                // Item header
                HStack(spacing: 8) {
                    ProtonPassItemBadge(item: item, size: 26)

                    VStack(alignment: .leading, spacing: 1) {
                        Text(item.title)
                            .font(.system(size: 12.5, weight: .bold))
                            .foregroundStyle(.white.opacity(0.96))
                            .lineLimit(1)

                        HStack(spacing: 5) {
                            Text(item.vaultName)
                                .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                                .foregroundStyle(.white.opacity(0.45))
                                .lineLimit(1)

                            Text("·")
                                .font(.system(size: 9.5))
                                .foregroundStyle(.white.opacity(0.25))

                            Text(item.type.displayName)
                                .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                                .foregroundStyle(item.type.accentColor.opacity(0.85))
                        }

                        ProtonPassMetaBadges(item: item)
                    }

                    Spacer(minLength: 4)

                    if let deadline = manager.keepOpenDeadline {
                        ProtonPassKeepOpenPill(deadline: deadline) {
                            manager.cancelKeepOpen(andCloseNotch: true)
                        }
                        .transition(.scale(scale: 0.85).combined(with: .opacity))
                    }

                    itemActionsMenu(for: item)

                    toolbarButtons
                }

                if let pending = pendingConfirmation, pending.item.id == item.id {
                    confirmationBar(pending)
                }

                if let status = manager.actionStatus {
                    ProtonPassActionBanner(status: status) { manager.dismissActionStatus() }
                }

                // Credential copy boxes
                if let detail = manager.selectedDetail {
                    let fields = detail.copyableFields
                    if fields.isEmpty {
                        VStack(spacing: 4) {
                            Spacer()
                            Text("No copyable fields in this item")
                                .font(.system(size: 11))
                                .foregroundStyle(.white.opacity(0.45))
                            Spacer()
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        ScrollView(.vertical, showsIndicators: false) {
                            VStack(spacing: 6) {
                                ForEach(fields) { field in
                                    CredentialCopyBox(
                                        field: field,
                                        isCopied: manager.copiedFieldId == field.id,
                                        isRevealed: manager.revealedFieldIDs.contains(field.id),
                                        fallbackTOTP: field.kind == .totp ? manager.fallbackTOTP(for: item.id, fieldId: field.id) : nil,
                                        onCopy: {
                                            manager.copyField(field, for: item)
                                        },
                                        onToggleReveal: {
                                            manager.toggleReveal(fieldId: field.id)
                                        },
                                        onOpenURL: field.kind == .url ? { rawURL in
                                            openURL(rawURL)
                                        } : nil
                                    )
                                    .id("\(item.id)::\(field.id)")
                                }
                            }
                            .padding(.bottom, 2)
                        }
                    }
                } else {
                    let previewFields = item.offlinePreviewFields
                    if !previewFields.isEmpty {
                        ScrollView(.vertical, showsIndicators: false) {
                            VStack(spacing: 6) {
                                ForEach(previewFields) { field in
                                    CredentialCopyBox(
                                        field: field,
                                        isCopied: manager.copiedFieldId == field.id,
                                        isRevealed: false,
                                        fallbackTOTP: nil,
                                        onCopy: {
                                            manager.copyField(field, for: item)
                                        },
                                        onToggleReveal: {},
                                        onOpenURL: field.kind == .url ? { rawURL in
                                            openURL(rawURL)
                                        } : nil
                                    )
                                    .id("\(item.id)::\(field.id)")
                                }

                                if manager.isLoadingDetail {
                                    HStack(spacing: 7) {
                                        ProgressView()
                                            .controlSize(.mini)
                                            .scaleEffect(0.8)
                                        Text("DECRYPTING SECRETS...")
                                            .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                                            .foregroundStyle(.white.opacity(0.55))
                                        Spacer()
                                    }
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 8)
                                    .background(
                                        RoundedRectangle(cornerRadius: 7)
                                            .fill(ProtonPassPalette.cardFill)
                                            .overlay(
                                                RoundedRectangle(cornerRadius: 7)
                                                    .stroke(ProtonPassPalette.cardBorder, lineWidth: 1)
                                            )
                                    )
                                } else if let err = manager.detailErrorMessage {
                                    HStack(spacing: 8) {
                                        Image(systemName: "lock.slash")
                                            .font(.system(size: 10.5, weight: .semibold))
                                            .foregroundStyle(ProtonPassPalette.coral)
                                        Text(err)
                                            .font(.system(size: 10))
                                            .foregroundStyle(ProtonPassPalette.coral)
                                            .lineLimit(2)
                                        Spacer(minLength: 4)
                                        Button("RETRY") {
                                            manager.ensureDetailLoaded(for: item)
                                        }
                                        .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                                        .buttonStyle(.plain)
                                        .foregroundStyle(.white)
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 4)
                                        .background(RoundedRectangle(cornerRadius: 5).fill(Color.white.opacity(0.12)))
                                    }
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 8)
                                    .background(
                                        RoundedRectangle(cornerRadius: 7)
                                            .fill(ProtonPassPalette.coral.opacity(0.08))
                                            .overlay(
                                                RoundedRectangle(cornerRadius: 7)
                                                    .stroke(ProtonPassPalette.coral.opacity(0.28), lineWidth: 1)
                                            )
                                    )
                                }
                            }
                            .padding(.bottom, 2)
                        }
                    } else if manager.isLoadingDetail {
                        HStack(spacing: 8) {
                            ProgressView()
                                .controlSize(.small)
                            Text("DECRYPTING ITEM...")
                                .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                                .foregroundStyle(.white.opacity(0.55))
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else if let err = manager.detailErrorMessage {
                        VStack(spacing: 8) {
                            Spacer()
                            Text(err)
                                .font(.system(size: 11))
                                .foregroundStyle(ProtonPassPalette.coral)
                                .multilineTextAlignment(.center)
                            Button("Retry") {
                                manager.ensureDetailLoaded(for: item)
                            }
                            .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                            .buttonStyle(.plain)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(RoundedRectangle(cornerRadius: 5).fill(Color.white.opacity(0.12)))
                            Spacer()
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
            }
        } else {
            VStack(spacing: 8) {
                HStack {
                    Spacer()
                    toolbarButtons
                }
                if let status = manager.actionStatus {
                    ProtonPassActionBanner(status: status) { manager.dismissActionStatus() }
                }
                Spacer()
                Image(systemName: "key.fill")
                    .font(.system(size: 20))
                    .foregroundStyle(ProtonPassPalette.violet.opacity(0.45))
                Text("Select an item to copy credentials")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.white.opacity(0.45))
                Spacer()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    // MARK: - Non-Authenticated / Setup States

    private var checkingStateView: some View {
        HStack(spacing: 10) {
            ProgressView()
                .controlSize(.small)
            Text("LOADING PROTON PASS VAULTS...")
                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                .foregroundStyle(.white.opacity(0.68))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var notInstalledStateView: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                protonIconBadge
                VStack(alignment: .leading, spacing: 2) {
                    Text("INSTALL PROTON PASS CLI")
                        .font(.system(size: 11.5, weight: .bold, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.94))
                    Text("dieuthyno uses Proton's official pass-cli to read your vaults securely.")
                        .font(.system(size: 11))
                        .foregroundStyle(.white.opacity(0.55))
                }
                Spacer()
            }

            HStack(spacing: 8) {
                Text("brew install protonpass/tap/pass-cli")
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundStyle(ProtonPassPalette.violetBright)
                    .lineLimit(1)

                Spacer()

                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString("brew install protonpass/tap/pass-cli", forType: .string)
                    copiedInstallCommand = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                        copiedInstallCommand = false
                    }
                } label: {
                    Text(copiedInstallCommand ? "COPIED ✓" : "COPY")
                        .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                        .foregroundStyle(copiedInstallCommand ? ProtonPassPalette.emerald : .white)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(RoundedRectangle(cornerRadius: 5).fill(Color.white.opacity(0.12)))
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 7)
                    .fill(Color.white.opacity(0.05))
                    .overlay(RoundedRectangle(cornerRadius: 7).stroke(Color.white.opacity(0.1), lineWidth: 1))
            )

            HStack(spacing: 8) {
                Button {
                    manager.refresh(force: true)
                } label: {
                    Text("RECHECK")
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(RoundedRectangle(cornerRadius: 6).fill(ProtonPassPalette.violet))
                }
                .buttonStyle(.plain)

                Button {
                    if let url = URL(string: "https://protonpass.github.io/pass-cli/") {
                        NSWorkspace.shared.open(url)
                    }
                } label: {
                    Text("INSTALL DOCS ↗")
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.72))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(RoundedRectangle(cornerRadius: 6).fill(Color.white.opacity(0.09)))
                }
                .buttonStyle(.plain)

                Spacer()
            }
        }
        .padding(14)
        .background(setupCardBackground)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var notAuthenticatedStateView: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                protonIconBadge

                VStack(alignment: .leading, spacing: 3) {
                    Text("SIGN IN TO PROTON PASS")
                        .font(.system(size: 11.5, weight: .bold, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.95))
                    Text("One-time browser login via pass-cli. Your session stays saved in macOS Keychain.")
                        .font(.system(size: 11))
                        .foregroundStyle(.white.opacity(0.58))
                        .lineLimit(2)
                }

                Spacer()
            }

            if let err = manager.errorMessage, !err.isEmpty {
                Text(err)
                    .font(.system(size: 10.5))
                    .foregroundStyle(ProtonPassPalette.coral)
                    .lineLimit(2)
            }

            HStack(spacing: 8) {
                Button {
                    manager.startBrowserLogin()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "safari.fill")
                            .font(.system(size: 11))
                        Text("SIGN IN VIA BROWSER")
                            .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(RoundedRectangle(cornerRadius: 6).fill(ProtonPassPalette.violet))
                }
                .buttonStyle(.plain)

                Button {
                    manager.refresh(force: true)
                } label: {
                    Text("RETRY")
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.8))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(RoundedRectangle(cornerRadius: 6).fill(Color.white.opacity(0.1)))
                }
                .buttonStyle(.plain)

                Spacer()
            }
        }
        .padding(14)
        .background(setupCardBackground)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func loggingInStateView(url: String?, isFinishing: Bool) -> some View {
        HStack(spacing: 12) {
            ProgressView()
                .controlSize(.small)

            VStack(alignment: .leading, spacing: 3) {
                Text(isFinishing ? "SAVING SESSION..." : "WAITING FOR BROWSER SIGN-IN...")
                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.95))
                Text(
                    isFinishing
                        ? "Completing authentication and loading your vaults."
                        : "Finish signing in at account.proton.me in your browser."
                )
                .font(.system(size: 10.5))
                .foregroundStyle(.white.opacity(0.55))
            }

            Spacer()

            if let url, let parsed = URL(string: url), !isFinishing, isTrustedProtonLoginURL(parsed) {
                Button("OPEN LINK") {
                    NSWorkspace.shared.open(parsed)
                }
                .font(.system(size: 10, weight: .bold, design: .monospaced))
                .buttonStyle(.plain)
                .foregroundStyle(.white)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(RoundedRectangle(cornerRadius: 6).fill(ProtonPassPalette.violet))
            }

            Button("CANCEL") {
                manager.cancelBrowserLogin()
            }
            .font(.system(size: 10, weight: .semibold, design: .monospaced))
            .buttonStyle(.plain)
            .foregroundStyle(.white.opacity(0.75))
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 6).fill(Color.white.opacity(0.1)))
        }
        .padding(14)
        .background(setupCardBackground)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var sessionLockedStateView: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                protonIconBadge
                VStack(alignment: .leading, spacing: 2) {
                    Text(manager.isAppLocked ? "PROTON PASS LOCKED" : "PROTON PASS SESSION LOCKED")
                        .font(.system(size: 11.5, weight: .bold, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.94))
                    Text(
                        manager.isAppLocked
                            ? "Unlock to load your vaults again. Cached secrets were wiped from memory."
                            : "Enter your pass-cli lock code to unlock, or run 'pass-cli session unlock'."
                    )
                        .font(.system(size: 10.5))
                        .foregroundStyle(.white.opacity(0.55))
                }
                Spacer()
            }

            HStack(spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "lock.fill")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.45))

                    ProtonPassSecureField(
                        text: $unlockCode,
                        placeholder: "Lock code",
                        focusTrigger: focusTrigger,
                        onSubmit: { submitUnlock() },
                        onEscape: {
                            vm.isSearchFieldActive = false
                            manager.cancelKeepOpen(andCloseNotch: true)
                        },
                        onFocusChange: { focused in
                            vm.isSearchFieldActive = focused
                        }
                    )
                    .frame(height: 18)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .background(
                    RoundedRectangle(cornerRadius: 7)
                        .fill(Color.white.opacity(0.07))
                        .overlay(
                            RoundedRectangle(cornerRadius: 7)
                                .stroke(
                                    vm.isSearchFieldActive
                                        ? ProtonPassPalette.violet.opacity(0.6)
                                        : Color.white.opacity(0.1),
                                    lineWidth: 1
                                )
                        )
                )
                .contentShape(RoundedRectangle(cornerRadius: 7))
                .onTapGesture {
                    ProtonPassWindowFocus.enableKeyFocusAndMakeKey(for: hostWindow)
                    focusTrigger += 1
                }

                Button("UNLOCK") {
                    submitUnlock()
                }
                .font(.system(size: 10, weight: .bold, design: .monospaced))
                .buttonStyle(.plain)
                .foregroundStyle(.white)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(RoundedRectangle(cornerRadius: 6).fill(ProtonPassPalette.violet))
                .disabled(unlockCode.isEmpty || manager.isLoading)

                if manager.isBiometricUnlockAvailable {
                    Button {
                        manager.unlockWithBiometrics()
                    } label: {
                        Image(systemName: "touchid")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(.white.opacity(0.85))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(RoundedRectangle(cornerRadius: 6).fill(Color.white.opacity(0.1)))
                    }
                    .buttonStyle(.plain)
                    .help("Unlock with Touch ID")
                    .disabled(manager.isLoading)
                }

                // For when the session was unlocked in Terminal instead.
                Button("RETRY") {
                    manager.unlockWithBiometrics()
                }
                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                .buttonStyle(.plain)
                .foregroundStyle(.white.opacity(0.8))
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color.white.opacity(0.1)))
                .disabled(manager.isLoading)
            }

            if let err = manager.errorMessage, !err.isEmpty {
                Text(err)
                    .font(.system(size: 10))
                    .foregroundStyle(ProtonPassPalette.coral)
                    .lineLimit(2)
            }
        }
        .padding(14)
        .background(setupCardBackground)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func errorStateView(message: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 17))
                .foregroundStyle(ProtonPassPalette.amber)

            VStack(alignment: .leading, spacing: 3) {
                Text("PROTON PASS ERROR")
                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.92))
                Text(message)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.white.opacity(0.62))
                    .lineLimit(3)
            }

            Spacer()

            VStack(spacing: 6) {
                Button("RETRY") {
                    manager.refresh(force: true)
                }
                .font(.system(size: 10, weight: .bold, design: .monospaced))
                .buttonStyle(.plain)
                .foregroundStyle(.white)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(RoundedRectangle(cornerRadius: 5).fill(ProtonPassPalette.violet))

                Button("SIGN IN") {
                    manager.startBrowserLogin()
                }
                .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                .buttonStyle(.plain)
                .foregroundStyle(.white.opacity(0.75))
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(RoundedRectangle(cornerRadius: 5).fill(Color.white.opacity(0.1)))
            }
        }
        .padding(14)
        .background(setupCardBackground)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var protonIconBadge: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8)
                .fill(ProtonPassPalette.violet.opacity(0.18))
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .stroke(ProtonPassPalette.violet.opacity(0.45), lineWidth: 1)
                )
            Image(systemName: "key.fill")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(ProtonPassPalette.violetBright)
        }
        .frame(width: 34, height: 34)
    }

    private var setupCardBackground: some View {
        RoundedRectangle(cornerRadius: 8)
            .fill(Color.white.opacity(0.045))
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .stroke(Color.white.opacity(0.09), lineWidth: 1)
            )
    }

    // MARK: - Actions & Keyboard Shortcuts

    private func submitUnlock() {
        let code = unlockCode
        unlockCode = ""
        manager.unlockSession(code: code)
    }

    private func handleEscape() {
        if rightMode != .detail {
            vm.isSearchFieldActive = false
            rightMode = .detail
            focusTrigger += 1
        } else if pendingConfirmation != nil {
            pendingConfirmation = nil
        } else if !manager.searchQuery.isEmpty {
            manager.searchQuery = ""
        } else {
            vm.isSearchFieldActive = false
            manager.cancelKeepOpen(andCloseNotch: true)
        }
    }

    private func openURL(_ raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let candidate = trimmed.contains("://") ? trimmed : "https://\(trimmed)"
        guard let url = URL(string: candidate),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host, !host.isEmpty else { return }
        NSWorkspace.shared.open(url)
    }

    private func isTrustedProtonLoginURL(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https",
              let host = url.host?.lowercased() else { return false }
        return host == "account.proton.me"
            || host.hasSuffix(".proton.me")
            || host.hasSuffix(".proton.ch")
            || host.hasSuffix(".protonmail.com")
    }

    private func installKeyMonitor() {
        removeKeyMonitor()
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard vm.notchState == .open,
                  coordinator.currentView == .protonPass,
                  hostWindow?.isKeyWindow == true else {
                return event
            }

            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting(.capsLock)
            let chars = event.charactersIgnoringModifiers?.lowercased() ?? ""

            if flags == .command {
                switch chars {
                case "1":
                    manager.copyShortcutIndex(1)
                    return nil
                case "2":
                    manager.copyShortcutIndex(2)
                    return nil
                case "3":
                    manager.copyShortcutIndex(3)
                    return nil
                case "4":
                    manager.copyShortcutIndex(4)
                    return nil
                case "r":
                    manager.refresh(force: true)
                    return nil
                case "f":
                    ProtonPassWindowFocus.enableKeyFocusAndMakeKey(for: hostWindow)
                    focusTrigger += 1
                    return nil
                default:
                    break
                }
            }

            if flags.isEmpty && event.keyCode == 53 { // Escape
                handleEscape()
                return nil
            }

            return event
        }
    }

    private func removeKeyMonitor() {
        if let monitor = keyMonitor {
            NSEvent.removeMonitor(monitor)
            keyMonitor = nil
        }
    }
}
