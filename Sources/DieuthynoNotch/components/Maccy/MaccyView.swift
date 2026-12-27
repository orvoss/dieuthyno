//
//  MaccyView.swift
//  boringNotch
//
//  Notch clipboard history view backed by Maccy's local SQLite database.
//

import AppKit
import Defaults
import SwiftUI

private enum MaccyPalette {
    static let accent = Color(red: 0.36, green: 0.78, blue: 0.98)
    static let accentSoft = Color(red: 0.36, green: 0.78, blue: 0.98).opacity(0.16)
    static let emerald = Color(red: 0.36, green: 0.85, blue: 0.62)
    static let amber = Color(red: 0.96, green: 0.72, blue: 0.28)
    static let cardFill = Color.white.opacity(0.05)
    static let cardBorder = Color.white.opacity(0.09)
}

struct MaccyView: View {
    @EnvironmentObject var vm: BoringViewModel
    @ObservedObject var manager = MaccyManager.shared
    @State private var searchFocusTrigger: Int = 0
    @State private var keyMonitor: Any?

    private static let relativeDateFormatter: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .abbreviated
        return formatter
    }()

    var body: some View {
        Group {
            if manager.items.isEmpty && manager.errorMessage != nil {
                emptyOrErrorState
            } else {
                mainSplitView
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            manager.handleTabOpened()
            installKeyMonitor()
        }
        .onDisappear {
            removeKeyMonitor()
            manager.handleTabClosed()
        }
        .onReceive(NotificationCenter.default.publisher(for: .maccyFocusSearch)) { _ in
            searchFocusTrigger &+= 1
        }
        .onChange(of: manager.searchQuery) { _, _ in
            manager.syncSelectionWithFilteredItems()
        }
        .onChange(of: manager.selectedFilter) { _, _ in
            manager.syncSelectionWithFilteredItems()
        }
    }

    // MARK: - Main Split View

    private var mainSplitView: some View {
        HStack(spacing: 10) {
            leftListColumn
                .frame(maxWidth: .infinity)

            Rectangle()
                .fill(Color.white.opacity(0.08))
                .frame(width: 1)
                .padding(.vertical, 4)

            rightDetailColumn
                .frame(width: 248)
        }
        .padding(.horizontal, 6)
        .padding(.bottom, 6)
    }

    private var leftListColumn: some View {
        VStack(spacing: 6) {
            // Search + actions header
            HStack(spacing: 6) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.white.opacity(0.45))

                    ProtonPassSearchField(
                        text: $manager.searchQuery,
                        placeholder: "Search Maccy history…",
                        focusTrigger: searchFocusTrigger,
                        onMoveUp: { manager.moveSelection(by: -1) },
                        onMoveDown: { manager.moveSelection(by: 1) },
                        onSubmit: {
                            if let item = manager.selectedItem {
                                let shiftHeld = NSEvent.modifierFlags.contains(.shift)
                                manager.copyItem(item, plainTextOnly: shiftHeld) { vm.close() }
                            }
                        },
                        onEscape: {
                            if !manager.searchQuery.isEmpty {
                                manager.searchQuery = ""
                            } else {
                                vm.close()
                            }
                        },
                        onFocusChange: { focused in
                            vm.isSearchFieldActive = focused
                        }
                    )
                    .frame(height: 18)

                    if !manager.searchQuery.isEmpty {
                        Button {
                            manager.searchQuery = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 11))
                                .foregroundStyle(.white.opacity(0.45))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Clear search")
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(MaccyPalette.cardFill)
                        .overlay(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .stroke(MaccyPalette.cardBorder, lineWidth: 1)
                        )
                )

                Button {
                    manager.refresh(force: true)
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(.white.opacity(manager.isLoading ? 0.9 : 0.65))
                        .frame(width: 24, height: 24)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(Color.white.opacity(0.06))
                        )
                }
                .buttonStyle(.plain)
                .help("Refresh Maccy history")
                .accessibilityLabel("Refresh Maccy history")
            }

            // Filter pills
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    ForEach(MaccyFilter.allCases) { filter in
                        let isSelected = manager.selectedFilter == filter
                        Button {
                            manager.selectedFilter = filter
                        } label: {
                            HStack(spacing: 3) {
                                Image(systemName: filter.iconName)
                                    .font(.system(size: 9, weight: .semibold))
                                Text(filter.label)
                                    .font(.system(size: 10, weight: isSelected ? .semibold : .medium))
                                if filter == .pinned && manager.pinnedCount > 0 {
                                    Text("\(manager.pinnedCount)")
                                        .font(.system(size: 9, weight: .bold, design: .monospaced))
                                        .opacity(0.75)
                                }
                            }
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .foregroundStyle(isSelected ? MaccyPalette.accent : .white.opacity(0.62))
                            .background(
                                Capsule()
                                    .fill(isSelected ? MaccyPalette.accentSoft : Color.white.opacity(0.05))
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            // Items list
            let visible = manager.filteredItems
            if visible.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "doc.on.clipboard")
                        .font(.system(size: 20))
                        .foregroundStyle(.white.opacity(0.28))
                    Text(manager.searchQuery.isEmpty ? "No matching clipboard items" : "No matches for \"\(manager.searchQuery)\"")
                        .font(.system(size: 11))
                        .foregroundStyle(.white.opacity(0.45))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView(.vertical, showsIndicators: false) {
                        LazyVStack(spacing: 3) {
                            ForEach(Array(visible.enumerated()), id: \.element.id) { index, item in
                                clipboardRow(item, index: index, isSelected: manager.selectedItem?.id == item.id)
                                    .id(item.id)
                            }
                        }
                    }
                    .onChange(of: manager.selectedItemID) { _, newID in
                        if let newID {
                            withAnimation(.easeOut(duration: 0.12)) {
                                proxy.scrollTo(newID, anchor: .center)
                            }
                        }
                    }
                }
            }
        }
    }

    private func clipboardRow(_ item: MaccyClipboardItem, index: Int, isSelected: Bool) -> some View {
        let isCopied = manager.lastCopiedItemID == item.id
        return HStack(spacing: 7) {
            // Source app icon or kind badge
            Group {
                if let icon = manager.appIcon(for: item.applicationBundleID) {
                    Image(nsImage: icon)
                        .resizable()
                        .frame(width: 16, height: 16)
                        .clipShape(RoundedRectangle(cornerRadius: 3.5))
                } else {
                    Image(systemName: item.kind.iconName)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(MaccyPalette.accent.opacity(0.85))
                        .frame(width: 16, height: 16)
                }
            }

            // Optional image thumbnail
            if item.kind == .image, let thumb = manager.imageThumbnail(for: item) {
                Image(nsImage: thumb)
                    .resizable()
                    .scaledToFill()
                    .frame(width: 24, height: 24)
                    .clipShape(RoundedRectangle(cornerRadius: 4))
            }

            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 4) {
                    if item.isPinned {
                        Image(systemName: "pin.fill")
                            .font(.system(size: 8.5))
                            .foregroundStyle(MaccyPalette.amber)
                    }
                    Text(item.displayTitle.replacingOccurrences(of: "\n", with: " "))
                        .font(.system(size: 11.5, weight: isSelected ? .semibold : .regular))
                        .foregroundStyle(.white.opacity(isSelected ? 0.96 : 0.84))
                        .lineLimit(1)
                        .truncationMode(.tail)
                }

                HStack(spacing: 5) {
                    Text(item.contentSummary)
                        .font(.system(size: 9.5))
                        .foregroundStyle(.white.opacity(0.42))
                        .lineLimit(1)
                    Text("·")
                        .font(.system(size: 9.5))
                        .foregroundStyle(.white.opacity(0.28))
                    Text(Self.relativeDateFormatter.localizedString(for: item.lastCopiedAt, relativeTo: Date()))
                        .font(.system(size: 9.5))
                        .foregroundStyle(.white.opacity(0.42))
                }
            }

            Spacer(minLength: 4)

            if isCopied {
                Image(systemName: "checkmark")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(MaccyPalette.emerald)
            } else if index < 9 {
                Text("⌘\(index + 1)")
                    .font(.system(size: 9, weight: .medium, design: .monospaced))
                    .foregroundStyle(.white.opacity(isSelected ? 0.6 : 0.3))
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(isSelected ? MaccyPalette.accentSoft : Color.clear)
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .stroke(isSelected ? MaccyPalette.accent.opacity(0.35) : Color.clear, lineWidth: 1)
                )
        )
        .contentShape(Rectangle())
        .onTapGesture(count: 2) {
            manager.selectedItemID = item.id
            manager.copyItem(item) { vm.close() }
        }
        .onTapGesture(count: 1) {
            if manager.selectedItemID == item.id {
                let shiftHeld = NSEvent.modifierFlags.contains(.shift)
                manager.copyItem(item, plainTextOnly: shiftHeld) { vm.close() }
            } else {
                manager.selectedItemID = item.id
            }
        }
    }

    // MARK: - Right Detail Preview

    @ViewBuilder
    private var rightDetailColumn: some View {
        if let item = manager.selectedItem {
            VStack(alignment: .leading, spacing: 8) {
                // Header metadata
                HStack(spacing: 6) {
                    Image(systemName: item.kind.iconName)
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(MaccyPalette.accent)
                    Text(item.kind.label.uppercased())
                        .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.7))
                    if let appName = item.applicationDisplayName {
                        Text("· \(appName)")
                            .font(.system(size: 10))
                            .foregroundStyle(.white.opacity(0.45))
                            .lineLimit(1)
                    }
                    Spacer()
                    if let toast = manager.statusToast {
                        Text(toast)
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(MaccyPalette.emerald)
                            .lineLimit(1)
                    }
                }

                // Preview body
                ScrollView(.vertical, showsIndicators: true) {
                    previewContent(for: item)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(8)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(MaccyPalette.cardFill)
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .stroke(MaccyPalette.cardBorder, lineWidth: 1)
                        )
                )

                // Action bar
                HStack(spacing: 6) {
                    Button {
                        manager.copyItem(item) { vm.close() }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: manager.lastCopiedItemID == item.id ? "checkmark" : "doc.on.doc")
                                .font(.system(size: 10, weight: .semibold))
                            Text(Defaults[.maccyPasteOnSelect] ? "Paste" : "Copy")
                                .font(.system(size: 10.5, weight: .semibold))
                        }
                        .foregroundStyle(.black)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(
                            Capsule().fill(manager.lastCopiedItemID == item.id ? MaccyPalette.emerald : MaccyPalette.accent)
                        )
                    }
                    .buttonStyle(.plain)
                    .help("Copy selected item (Return)")

                    if item.plainText != nil && item.kind != .image {
                        Button {
                            manager.copyItem(item, plainTextOnly: true) { vm.close() }
                        } label: {
                            Text("Plain")
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(.white.opacity(0.8))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 5)
                                .background(Capsule().fill(Color.white.opacity(0.08)))
                        }
                        .buttonStyle(.plain)
                        .help("Copy as plain text (Shift+Return)")
                    }

                    Spacer()

                    Button {
                        manager.sendToShelf(item)
                    } label: {
                        Image(systemName: "tray.and.arrow.down")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.75))
                            .frame(width: 24, height: 24)
                            .background(Circle().fill(Color.white.opacity(0.08)))
                    }
                    .buttonStyle(.plain)
                    .help("Send to Shelf")
                    .accessibilityLabel("Send to Shelf")

                    Button {
                        manager.openMaccyApp()
                    } label: {
                        Image(systemName: "arrow.up.forward.app")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.75))
                            .frame(width: 24, height: 24)
                            .background(Circle().fill(Color.white.opacity(0.08)))
                    }
                    .buttonStyle(.plain)
                    .help("Open Maccy")
                    .accessibilityLabel("Open Maccy")
                }
            }
        } else {
            VStack(spacing: 6) {
                Image(systemName: "clipboard")
                    .font(.system(size: 22))
                    .foregroundStyle(.white.opacity(0.25))
                Text("Select an item to preview")
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.45))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @ViewBuilder
    private func previewContent(for item: MaccyClipboardItem) -> some View {
        switch item.kind {
        case .image:
            if let image = manager.imageThumbnail(for: item) {
                VStack(alignment: .leading, spacing: 6) {
                    Image(nsImage: image)
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: .infinity, maxHeight: 120)
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                    Text("\(Int(image.size.width)) × \(Int(image.size.height)) · \(item.contentSummary)")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.5))
                }
            } else {
                Text("Image preview unavailable")
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.5))
            }
        case .file:
            VStack(alignment: .leading, spacing: 4) {
                ForEach(item.fileURLs, id: \.self) { url in
                    HStack(spacing: 5) {
                        Image(systemName: "doc.fill")
                            .font(.system(size: 10))
                            .foregroundStyle(MaccyPalette.accent)
                        Text(url.lastPathComponent)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.white.opacity(0.9))
                            .lineLimit(1)
                    }
                    Text(url.path)
                        .font(.system(size: 9.5, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.45))
                        .lineLimit(2)
                        .truncationMode(.middle)
                }
            }
        case .link:
            VStack(alignment: .leading, spacing: 6) {
                Text(item.urlString ?? item.displayTitle)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(MaccyPalette.accent)
                    .textSelection(.enabled)
                if let urlStr = item.urlString, let url = URL(string: urlStr) {
                    Button {
                        NSWorkspace.shared.open(url)
                    } label: {
                        Label("Open in Browser", systemImage: "safari")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(.white.opacity(0.8))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Capsule().fill(Color.white.opacity(0.08)))
                    }
                    .buttonStyle(.plain)
                }
            }
        case .text:
            Text(String((item.plainText ?? item.displayTitle).prefix(4000)))
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(.white.opacity(0.88))
                .textSelection(.enabled)
        }
    }

    // MARK: - Empty / Error State

    private var emptyOrErrorState: some View {
        VStack(spacing: 10) {
            Image(systemName: manager.permissionDeniedPath != nil ? "lock.shield" : "doc.on.clipboard")
                .font(.system(size: 24))
                .foregroundStyle(MaccyPalette.accent)

            Text(manager.permissionDeniedPath != nil ? "Maccy Database Access Needed" : "Maccy History Unavailable")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white)

            if let error = manager.errorMessage {
                Text(error)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.white.opacity(0.65))
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 380)
            }

            HStack(spacing: 8) {
                if manager.permissionDeniedPath != nil {
                    Button("Open Full Disk Access") {
                        manager.openFullDiskAccessSettings()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }

                Button("Locate Storage.sqlite…") {
                    manager.pickCustomDatabase()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button("Retry") {
                    manager.refresh(force: true)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Keyboard Shortcuts (⌘1..⌘9, ⌘R)

    private func installKeyMonitor() {
        removeKeyMonitor()
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            MainActor.assumeIsolated {
                guard vm.notchState == .open,
                      BoringViewCoordinator.shared.currentView == .clipboard else {
                    return event
                }
                let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
                guard mods.contains(.command), !mods.contains(.option), !mods.contains(.control) else {
                    return event
                }
                guard let chars = event.charactersIgnoringModifiers?.lowercased() else { return event }

                if chars == "r" {
                    manager.refresh(force: true)
                    return nil
                }
                // Shift turns "1" into "!" on most layouts, so fall back to the unmodified key.
                let digit = Int(chars) ?? event.characters(byApplyingModifiers: []).flatMap { Int($0) }
                if let digit, (1...9).contains(digit) {
                    let visible = manager.filteredItems
                    if digit - 1 < visible.count {
                        let item = visible[digit - 1]
                        let plainTextOnly = mods.contains(.shift)
                        manager.selectedItemID = item.id
                        manager.copyItem(item, plainTextOnly: plainTextOnly) { vm.close() }
                        return nil
                    }
                }
                return event
            }
        }
    }

    private func removeKeyMonitor() {
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
    }
}
