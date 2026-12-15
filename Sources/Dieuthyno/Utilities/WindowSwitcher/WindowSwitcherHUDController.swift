import AppKit
import Foundation
import Observation
import DieuthynoCore
import SwiftUI

@MainActor
@Observable
private final class WindowSwitcherHUDModel {
    var items: [SwitcherWindowItem] = []
    var selectedIndex: Int = 0
    var scope: WindowFilterScope = .allSpaces
    var showThumbnails: Bool = false
    var iconsByPID: [Int32: NSImage] = [:]
    var thumbnailsByWindowID: [UInt32: NSImage] = [:]
    var columnCount: Int = 1
    var openedAtUptime: Double = 0

    var selectedItem: SwitcherWindowItem? {
        guard items.indices.contains(selectedIndex) else { return nil }
        return items[selectedIndex]
    }

    var selectedItemID: String? {
        selectedItem?.id
    }
}

/// Manages the translucent floating macOS Window Switcher HUD panel (`NSPanel`).
@MainActor
public final class WindowSwitcherHUDController {
    public var onSelectIndex: ((Int) -> Void)?
    public var onConfirmIndex: ((Int) -> Void)?
    public var onDismissRequested: (() -> Void)?

    public private(set) var isVisible: Bool = false
    public var currentColumnCount: Int { model.columnCount }

    private let model = WindowSwitcherHUDModel()
    private var panel: FloatingOverlayPanel?
    private var hostingView: NSHostingView<WindowSwitcherHUDView>?
    private nonisolated(unsafe) var outsideClickMonitor: Any?
    private nonisolated(unsafe) var localClickMonitor: Any?

    private static let horizontalPadding: CGFloat = 18
    private static let verticalChromeHeight: CGFloat = 86 // header + footer + dividers + padding
    private static let gridSpacing: CGFloat = 10

    public init() {}

    deinit {
        if let outsideClickMonitor {
            NSEvent.removeMonitor(outsideClickMonitor)
        }
        if let localClickMonitor {
            NSEvent.removeMonitor(localClickMonitor)
        }
    }

    public func show(
        items: [SwitcherWindowItem],
        selectedIndex: Int,
        scope: WindowFilterScope,
        showThumbnails: Bool,
        iconsByPID: [Int32: NSImage],
        thumbnailsByWindowID: [UInt32: NSImage] = [:]
    ) {
        guard !items.isEmpty else {
            hide()
            return
        }

        let screen = activeScreen()
        let visibleFrame = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)

        let layout = computeLayout(
            itemCount: items.count,
            showThumbnails: showThumbnails,
            screenVisibleFrame: visibleFrame
        )

        model.items = items
        model.selectedIndex = min(max(selectedIndex, 0), items.count - 1)
        model.scope = scope
        model.showThumbnails = showThumbnails
        model.iconsByPID = iconsByPID
        model.thumbnailsByWindowID = thumbnailsByWindowID
        model.columnCount = layout.columns
        model.openedAtUptime = ProcessInfo.processInfo.systemUptime

        let panelRect = centeredRect(size: layout.panelSize, in: visibleFrame)
        let targetPanel = ensurePanel(frame: panelRect)
        targetPanel.setFrame(panelRect, display: true)
        targetPanel.alphaValue = 1
        targetPanel.orderFrontRegardless()
        isVisible = true
        installOutsideClickMonitor()
    }

    public func updateSelection(_ selectedIndex: Int) {
        guard isVisible, model.items.indices.contains(selectedIndex) else { return }
        model.selectedIndex = selectedIndex
    }

    public func updateItems(
        _ items: [SwitcherWindowItem],
        selectedIndex: Int,
        iconsByPID: [Int32: NSImage]? = nil
    ) {
        guard isVisible else { return }
        guard !items.isEmpty else {
            hide()
            return
        }

        model.items = items
        model.selectedIndex = min(max(selectedIndex, 0), items.count - 1)
        if let iconsByPID {
            model.iconsByPID = iconsByPID
        }

        if let screen = panel?.screen ?? activeScreen() {
            let layout = computeLayout(
                itemCount: items.count,
                showThumbnails: model.showThumbnails,
                screenVisibleFrame: screen.visibleFrame
            )
            model.columnCount = layout.columns
            let panelRect = centeredRect(size: layout.panelSize, in: screen.visibleFrame)
            panel?.setFrame(panelRect, display: true)
        }
    }

    public func updateThumbnails(_ thumbnails: [UInt32: NSImage]) {
        guard isVisible else { return }
        model.thumbnailsByWindowID = thumbnails
    }

    public func updateThumbnail(_ image: NSImage, for windowID: UInt32) {
        guard isVisible else { return }
        model.thumbnailsByWindowID[windowID] = image
    }

    public func hide() {
        removeOutsideClickMonitor()
        isVisible = false
        panel?.orderOut(nil)
        model.items = []
        model.thumbnailsByWindowID = [:]
        model.selectedIndex = 0
    }

    public func cleanup() {
        hide()
        panel?.close()
        panel = nil
        hostingView = nil
    }

    // MARK: - Panel Construction & Layout

    private func ensurePanel(frame: NSRect) -> FloatingOverlayPanel {
        if let existing = panel {
            return existing
        }

        let newPanel = FloatingOverlayPanel(contentRect: frame, level: .popUpMenu, ignoresMouseEvents: false)

        let rootView = WindowSwitcherHUDView(
            model: model,
            onSelectIndex: { [weak self] index in
                self?.onSelectIndex?(index)
            },
            onConfirmIndex: { [weak self] index in
                self?.onConfirmIndex?(index)
            }
        )
        let hosting = NSHostingView(rootView: rootView)
        hosting.frame = NSRect(origin: .zero, size: frame.size)
        hosting.autoresizingMask = [.width, .height]
        newPanel.contentView = hosting

        self.panel = newPanel
        self.hostingView = hosting
        return newPanel
    }

    private struct HUDLayout {
        let columns: Int
        let panelSize: NSSize
    }

    private func computeLayout(
        itemCount: Int,
        showThumbnails: Bool,
        screenVisibleFrame: NSRect
    ) -> HUDLayout {
        let cardWidth: CGFloat = showThumbnails ? 192 : 144
        let cardHeight: CGFloat = showThumbnails ? 154 : 104
        let maxColumnsCap = showThumbnails ? 5 : 6
        let maxPanelWidth = max(460, floor(screenVisibleFrame.width * 0.86))
        let maxPanelHeight = max(220, floor(screenVisibleFrame.height * 0.72))

        let maxFittingColumns = max(
            1,
            Int(floor((maxPanelWidth - Self.horizontalPadding * 2 + Self.gridSpacing) / (cardWidth + Self.gridSpacing)))
        )
        let columns = max(1, min(itemCount, min(maxColumnsCap, maxFittingColumns)))
        let rows = Int(ceil(Double(itemCount) / Double(columns)))

        let contentWidth = CGFloat(columns) * cardWidth + CGFloat(max(0, columns - 1)) * Self.gridSpacing
        let minWidth: CGFloat = 460
        let panelWidth = min(maxPanelWidth, max(minWidth, contentWidth + Self.horizontalPadding * 2))

        let gridHeight = CGFloat(rows) * cardHeight + CGFloat(max(0, rows - 1)) * Self.gridSpacing
        let panelHeight = min(maxPanelHeight, gridHeight + Self.verticalChromeHeight + 20)

        return HUDLayout(
            columns: columns,
            panelSize: NSSize(width: panelWidth, height: panelHeight)
        )
    }

    private func centeredRect(size: NSSize, in visibleFrame: NSRect) -> NSRect {
        let originX = floor(visibleFrame.midX - size.width / 2.0)
        let originY = floor(visibleFrame.midY - size.height / 2.0)
        return NSRect(x: originX, y: originY, width: size.width, height: size.height)
    }

    private func activeScreen() -> NSScreen? {
        let mouseLocation = NSEvent.mouseLocation
        if let screen = NSScreen.screens.first(where: { NSMouseInRect(mouseLocation, $0.frame, false) }) {
            return screen
        }
        return NSScreen.main ?? NSScreen.screens.first
    }

    private func installOutsideClickMonitor() {
        if outsideClickMonitor == nil {
            outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self, self.isVisible, let panel = self.panel else { return }
                    if !panel.frame.contains(NSEvent.mouseLocation) {
                        self.onDismissRequested?()
                    }
                }
            }
        }
        if localClickMonitor == nil {
            localClickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
                MainActor.assumeIsolated {
                    guard let self, self.isVisible, let panel = self.panel else { return }
                    if event.window !== panel && !panel.frame.contains(NSEvent.mouseLocation) {
                        self.onDismissRequested?()
                    }
                }
                return event
            }
        }
    }

    private func removeOutsideClickMonitor() {
        if let outsideClickMonitor {
            NSEvent.removeMonitor(outsideClickMonitor)
            self.outsideClickMonitor = nil
        }
        if let localClickMonitor {
            NSEvent.removeMonitor(localClickMonitor)
            self.localClickMonitor = nil
        }
    }
}

// MARK: - SwiftUI HUD View

private struct WindowSwitcherHUDView: View {
    var model: WindowSwitcherHUDModel
    let onSelectIndex: (Int) -> Void
    let onConfirmIndex: (Int) -> Void

    @State private var hoveredIndex: Int?

    private var cardWidth: CGFloat {
        model.showThumbnails ? 192 : 144
    }

    private var cardHeight: CGFloat {
        model.showThumbnails ? 154 : 104
    }

    private var gridColumns: [GridItem] {
        Array(repeating: GridItem(.fixed(cardWidth), spacing: 10), count: max(1, model.columnCount))
    }

    var body: some View {
        VStack(spacing: 0) {
            headerBar

            Divider()
                .opacity(0.35)

            ScrollViewReader { proxy in
                ScrollView(.vertical, showsIndicators: true) {
                    LazyVGrid(columns: gridColumns, spacing: 10) {
                        ForEach(Array(model.items.enumerated()), id: \.element.id) { index, item in
                            WindowSwitcherCardView(
                                item: item,
                                icon: model.iconsByPID[item.pid],
                                thumbnail: item.windowID.flatMap { model.thumbnailsByWindowID[$0] },
                                showThumbnail: model.showThumbnails,
                                isSelected: index == model.selectedIndex,
                                isHovered: hoveredIndex == index,
                                width: cardWidth,
                                height: cardHeight
                            )
                            .id(item.id)
                            .onHover { hovering in
                                let elapsed = ProcessInfo.processInfo.systemUptime - model.openedAtUptime
                                if hovering {
                                    hoveredIndex = index
                                    if elapsed > 0.14 {
                                        onSelectIndex(index)
                                    }
                                } else if hoveredIndex == index {
                                    hoveredIndex = nil
                                }
                            }
                            .onTapGesture {
                                onConfirmIndex(index)
                            }
                        }
                    }
                    .padding(.horizontal, 18)
                    .padding(.vertical, 12)
                }
                .onChange(of: model.selectedItemID) { _, newID in
                    guard let newID else { return }
                    withAnimation(.easeOut(duration: 0.12)) {
                        proxy.scrollTo(newID, anchor: .center)
                    }
                }
            }

            Divider()
                .opacity(0.35)

            footerHintBar
        }
        .background(VisualEffectBackground(material: .hudWindow, blendingMode: .behindWindow))
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.16), lineWidth: 0.75)
        )
    }

    private var headerBar: some View {
        HStack(spacing: 8) {
            if let selected = model.selectedItem {
                if let icon = model.iconsByPID[selected.pid] {
                    Image(nsImage: icon)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: 16, height: 16)
                }
                Text(selected.appName)
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(1)

                if selected.displayTitle != selected.appName {
                    Text("·")
                        .foregroundStyle(.secondary)
                    Text(selected.displayTitle)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            } else {
                Text("Window Switcher")
                    .font(.system(size: 12, weight: .semibold))
            }

            Spacer(minLength: 8)

            Text(model.scope.displayName)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 7)
                .padding(.vertical, 2.5)
                .background(
                    Capsule(style: .continuous)
                        .fill(Color.primary.opacity(0.08))
                )

            Text("\(model.items.count)")
                .font(.system(size: 10.5, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .padding(.horizontal, 6)
                .padding(.vertical, 2.5)
                .background(
                    Capsule(style: .continuous)
                        .fill(Color.primary.opacity(0.08))
                )
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private var footerHintBar: some View {
        HStack(spacing: 10) {
            hintItem(key: "W", label: "Close")
            hintSeparator
            hintItem(key: "M", label: "Minimize")
            hintSeparator
            hintItem(key: "H", label: "Hide")
            hintSeparator
            hintItem(key: "Q", label: "Quit")
            hintSeparator
            hintItem(key: "⎋", label: "Cancel")

            Spacer(minLength: 8)

            hintItem(key: "↩", label: "Switch")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    private func hintItem(key: String, label: String) -> some View {
        HStack(spacing: 4) {
            Text(key)
                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                .foregroundStyle(.primary.opacity(0.85))
                .padding(.horizontal, 4.5)
                .padding(.vertical, 1.5)
                .background(
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(Color.primary.opacity(0.11))
                )
            Text(label)
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
        }
    }

    private var hintSeparator: some View {
        Text("·")
            .font(.system(size: 10.5))
            .foregroundStyle(.tertiary)
    }
}

private struct WindowSwitcherCardView: View {
    let item: SwitcherWindowItem
    let icon: NSImage?
    let thumbnail: NSImage?
    let showThumbnail: Bool
    let isSelected: Bool
    let isHovered: Bool
    let width: CGFloat
    let height: CGFloat

    var body: some View {
        Group {
            if showThumbnail {
                thumbnailCardBody
            } else {
                compactCardBody
            }
        }
        .frame(width: width, height: height)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(cardFill)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(cardBorder, lineWidth: isSelected ? 2 : 0.75)
        )
        .contentShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
    }

    private var thumbnailCardBody: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                if let icon {
                    Image(nsImage: icon)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: 16, height: 16)
                        .opacity(item.isHidden || item.isMinimized ? 0.65 : 1)
                }

                Text(item.appName)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                Spacer(minLength: 2)

                statusBadges
            }

            ZStack {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(Color.primary.opacity(0.07))

                if let thumbnail {
                    Image(nsImage: thumbnail)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .padding(3)
                } else {
                    VStack(spacing: 4) {
                        if let icon {
                            Image(nsImage: icon)
                                .resizable()
                                .interpolation(.high)
                                .frame(width: 34, height: 34)
                                .opacity(0.85)
                        }
                        if item.isMinimized {
                            Text("Minimized")
                                .font(.system(size: 9.5, weight: .medium))
                                .foregroundStyle(.secondary)
                        } else if item.isHidden {
                            Text("Hidden")
                                .font(.system(size: 9.5, weight: .medium))
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Text(item.displayTitle)
                .font(.system(size: 10.5, weight: isSelected ? .medium : .regular))
                .foregroundStyle(isSelected ? .primary : .secondary)
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .padding(9)
    }

    private var compactCardBody: some View {
        VStack(spacing: 6) {
            ZStack(alignment: .topTrailing) {
                Group {
                    if let icon {
                        Image(nsImage: icon)
                            .resizable()
                            .interpolation(.high)
                            .frame(width: 40, height: 40)
                            .opacity(item.isHidden || item.isMinimized ? 0.6 : 1)
                    } else {
                        Image(systemName: "macwindow")
                            .font(.system(size: 28))
                            .foregroundStyle(.secondary)
                            .frame(width: 40, height: 40)
                    }
                }
                .frame(maxWidth: .infinity)

                if item.isMinimized || item.isHidden {
                    statusBadges
                }
            }

            VStack(spacing: 2) {
                Text(item.appName)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                Text(item.displayTitle)
                    .font(.system(size: 10.5))
                    .foregroundStyle(isSelected ? Color.primary.opacity(0.9) : Color.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 10)
    }

    @ViewBuilder
    private var statusBadges: some View {
        HStack(spacing: 3) {
            if item.isMinimized {
                Image(systemName: "minus.circle.fill")
                    .font(.system(size: 10))
                    .foregroundStyle(.orange)
                    .help("Minimized")
            }
            if item.isHidden {
                Image(systemName: "eye.slash.fill")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .help("Hidden App")
            }
        }
    }

    private var cardFill: Color {
        if isSelected {
            return Color.accentColor.opacity(0.22)
        }
        if isHovered {
            return Color.primary.opacity(0.08)
        }
        return Color.primary.opacity(0.04)
    }

    private var cardBorder: Color {
        if isSelected {
            return Color.accentColor
        }
        if isHovered {
            return Color.primary.opacity(0.18)
        }
        return Color.primary.opacity(0.08)
    }
}
