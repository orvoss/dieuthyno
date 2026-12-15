import AppKit
import CoreGraphics
import Foundation
import DieuthynoCore
import ScreenCaptureKit
import SwiftUI

/// Optional floating preview panel shown right below the menu bar / notch when expanding hidden icons.
///
/// ScreenCaptureKit is strictly invoked lazily only when the user expands while
/// `useFloatingBarForNotch` is enabled AND Screen Recording permission is already granted.
@MainActor
public final class MenuBarFloatingBarController {
    public var onDismissed: (() -> Void)?

    private var panel: MenuBarFloatingBarPanel?
    private var hostingView: NSHostingView<MenuBarFloatingBarContentView>?

    private nonisolated(unsafe) var captureTask: Task<Void, Never>?
    private nonisolated(unsafe) var globalClickMonitor: Any?

    public var isVisible: Bool {
        panel?.isVisible == true
    }

    public init() {}

    deinit {
        captureTask?.cancel()
        if let globalClickMonitor {
            NSEvent.removeMonitor(globalClickMonitor)
        }
    }

    public func contains(screenPoint: NSPoint) -> Bool {
        guard let panel, panel.isVisible else { return false }
        return panel.frame.contains(screenPoint)
    }

    /// Returns `true` only for displays with a physical camera housing / notch.
    public static func screenHasNotch(_ screen: NSScreen) -> Bool {
        if screen.safeAreaInsets.top > 0 {
            return true
        }
        if let topLeft = screen.auxiliaryTopLeftArea, !topLeft.isEmpty {
            return true
        }
        return false
    }

    /// Lazily captures the active notched screen's menu bar strip via ScreenCaptureKit and displays it
    /// in a translucent floating pill panel centered right below the menu bar / notch.
    public func showMenuBarPreview(toggleButtonScreenRect: NSRect?) {
        guard ScreenRecordingPermissionManager.shared.refresh() else {
            dismiss()
            return
        }

        guard let initialScreen = Self.resolveTargetScreen(anchorRect: toggleButtonScreenRect),
              Self.screenHasNotch(initialScreen)
        else {
            dismiss()
            return
        }

        captureTask?.cancel()
        captureTask = Task { @MainActor [weak self] in
            // Allow macOS a brief layout pass after shrinking the divider spacer so newly
            // revealed third-party status items are visible in the captured strip.
            try? await Task.sleep(for: .milliseconds(70))
            guard !Task.isCancelled, let self else { return }
            guard ScreenRecordingPermissionManager.shared.refresh() else { return }

            let targetScreen = Self.resolveTargetScreen(anchorRect: toggleButtonScreenRect)
            guard let targetScreen,
                  Self.screenHasNotch(targetScreen),
                  let displayID = Self.displayID(for: targetScreen)
            else {
                self.dismiss()
                return
            }

            guard let capture = await self.captureMenuBarStrip(
                displayID: displayID,
                screen: targetScreen,
                toggleButtonScreenRect: toggleButtonScreenRect
            ) else { return }

            guard !Task.isCancelled else { return }
            self.present(image: capture.image, displaySize: capture.pointSize, on: targetScreen)
        }
    }

    /// Dismisses the floating preview panel and cancels any pending capture task.
    public func dismiss() {
        captureTask?.cancel()
        captureTask = nil
        removeClickOutsideMonitor()
        panel?.orderOut(nil)
    }

    // MARK: - Lazy ScreenCaptureKit Capture

    private struct MenuBarStripCapture {
        let image: NSImage
        let pointSize: CGSize
    }

    private func captureMenuBarStrip(
        displayID: CGDirectDisplayID,
        screen: NSScreen,
        toggleButtonScreenRect: NSRect?
    ) async -> MenuBarStripCapture? {
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(
                false,
                onScreenWindowsOnly: true
            )
            guard let scDisplay = content.displays.first(where: { $0.displayID == displayID }) else {
                return nil
            }

            let excludedWindows: [SCWindow]
            if let ownWindowNumber = panel?.windowNumber, ownWindowNumber > 0 {
                let targetWindowID = CGWindowID(ownWindowNumber)
                excludedWindows = content.windows.filter { $0.windowID == targetWindowID }
            } else {
                excludedWindows = []
            }

            let filter = SCContentFilter(display: scDisplay, excludingWindows: excludedWindows)
            let sourceRect = Self.computeMenuBarSourceRect(
                displayWidth: CGFloat(scDisplay.width),
                screen: screen,
                toggleButtonScreenRect: toggleButtonScreenRect
            )
            guard sourceRect.width >= 24, sourceRect.height >= 16 else {
                return nil
            }

            let scale = max(1.0, screen.backingScaleFactor)
            let streamConfig = SCStreamConfiguration()
            streamConfig.sourceRect = sourceRect
            streamConfig.width = max(1, Int((sourceRect.width * scale).rounded()))
            streamConfig.height = max(1, Int((sourceRect.height * scale).rounded()))
            streamConfig.scalesToFit = true
            streamConfig.showsCursor = false

            let cgImage = try await SCScreenshotManager.captureImage(
                contentFilter: filter,
                configuration: streamConfig
            )
            let pointSize = CGSize(width: sourceRect.width, height: sourceRect.height)
            let nsImage = NSImage(cgImage: cgImage, size: pointSize)
            return MenuBarStripCapture(image: nsImage, pointSize: pointSize)
        } catch {
            return nil
        }
    }

    private static func computeMenuBarSourceRect(
        displayWidth: CGFloat,
        screen: NSScreen,
        toggleButtonScreenRect: NSRect?
    ) -> CGRect {
        let rawMenuBarHeight = max(
            NSStatusBar.system.thickness,
            screen.safeAreaInsets.top,
            screen.frame.maxY - screen.visibleFrame.maxY
        )
        let menuBarHeight = min(max(rawMenuBarHeight, 24), 48)

        let rightBound: CGFloat
        if let toggleRect = toggleButtonScreenRect,
           screen.frame.contains(NSPoint(x: toggleRect.midX, y: toggleRect.midY)) {
            let localToggleMinX = toggleRect.minX - screen.frame.minX
            rightBound = localToggleMinX > 120 ? min(displayWidth, localToggleMinX) : displayWidth
        } else {
            rightBound = displayWidth
        }

        let minStripX: CGFloat
        if let topRightArea = screen.auxiliaryTopRightArea {
            let localNotchRightEdge = topRightArea.minX - screen.frame.minX
            if rightBound - localNotchRightEdge >= 120 {
                minStripX = max(0, localNotchRightEdge)
            } else {
                minStripX = max(0, rightBound - min(displayWidth * 0.55, 620))
            }
        } else {
            minStripX = max(0, rightBound - min(displayWidth * 0.55, 620))
        }

        let width = min(max(rightBound - minStripX, 0), min(displayWidth - 24, 680))
        let startX = max(0, rightBound - width)
        return CGRect(x: floor(startX), y: 0, width: floor(width), height: ceil(menuBarHeight))
    }

    // MARK: - Floating Panel Presentation

    private func present(image: NSImage, displaySize: CGSize, on screen: NSScreen) {
        let maxContentWidth = max(200, min(screen.visibleFrame.width - 64, 680))
        let scaledWidth = min(displaySize.width, maxContentWidth)
        let aspectScale = displaySize.width > 0 ? (scaledWidth / displaySize.width) : 1
        let fittedImageSize = CGSize(
            width: round(displaySize.width * aspectScale),
            height: round(displaySize.height * aspectScale)
        )

        let rootView = MenuBarFloatingBarContentView(
            image: image,
            imageSize: fittedImageSize,
            onDismiss: { [weak self] in
                self?.dismiss()
                self?.onDismissed?()
            }
        )

        let panelPaddingHorizontal: CGFloat = 46 // horizontal padding + close button
        let panelPaddingVertical: CGFloat = 14
        let panelSize = CGSize(
            width: ceil(fittedImageSize.width + panelPaddingHorizontal),
            height: ceil(fittedImageSize.height + panelPaddingVertical)
        )

        if let existingHosting = hostingView, let existingPanel = panel {
            existingHosting.rootView = rootView
            position(panel: existingPanel, size: panelSize, on: screen)
            existingPanel.orderFrontRegardless()
            existingPanel.invalidateShadow()
        } else {
            let hosting = NSHostingView(rootView: rootView)
            let newPanel = MenuBarFloatingBarPanel(
                contentRect: NSRect(origin: .zero, size: panelSize)
            )
            newPanel.contentView = hosting
            position(panel: newPanel, size: panelSize, on: screen)
            newPanel.orderFrontRegardless()
            self.hostingView = hosting
            self.panel = newPanel
        }

        installClickOutsideMonitor()
    }

    private func position(panel: NSPanel, size: CGSize, on screen: NSScreen) {
        let visibleFrame = screen.visibleFrame
        let margin: CGFloat = 12
        let gapBelowMenuBar: CGFloat = 6

        var originX = screen.frame.midX - size.width / 2
        let minX = visibleFrame.minX + margin
        let maxX = max(minX, visibleFrame.maxX - size.width - margin)
        originX = min(max(originX, minX), maxX)

        // Account for safeAreaInsets.top (notch height) so auto-hidden notch menu bars are never overlapped.
        let topBarInset = max(screen.safeAreaInsets.top, NSStatusBar.system.thickness)
        let topBoundary = min(visibleFrame.maxY, screen.frame.maxY - topBarInset)
        let originY = max(visibleFrame.minY + margin, topBoundary - size.height - gapBelowMenuBar)
        let frame = NSRect(x: round(originX), y: round(originY), width: size.width, height: size.height)
        panel.setFrame(frame, display: true)
    }

    // MARK: - Click-Outside Dismissal

    private func installClickOutsideMonitor() {
        removeClickOutsideMonitor()
        globalClickMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown]
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, let panel = self.panel, panel.isVisible else { return }
                let mouseLocation = NSEvent.mouseLocation
                if panel.frame.contains(mouseLocation) {
                    return
                }
                self.dismiss()
                self.onDismissed?()
            }
        }
    }

    private func removeClickOutsideMonitor() {
        if let globalClickMonitor {
            NSEvent.removeMonitor(globalClickMonitor)
            self.globalClickMonitor = nil
        }
    }

    // MARK: - Screen Resolution

    private static func resolveTargetScreen(anchorRect: NSRect?) -> NSScreen? {
        if let anchorRect {
            let anchorCenter = NSPoint(x: anchorRect.midX, y: anchorRect.midY)
            if let screen = NSScreen.screens.first(where: { $0.frame.contains(anchorCenter) }) {
                return screen
            }
        }
        let mouseLocation = NSEvent.mouseLocation
        if let screen = NSScreen.screens.first(where: { NSMouseInRect(mouseLocation, $0.frame, false) }) {
            return screen
        }
        return NSScreen.main ?? NSScreen.screens.first
    }

    private static func displayID(for screen: NSScreen) -> CGDirectDisplayID? {
        (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }
}

private final class MenuBarFloatingBarPanel: NSPanel {
    init(contentRect: NSRect) {
        super.init(
            contentRect: contentRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )

        isFloatingPanel = true
        level = .statusBar
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isMovable = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        animationBehavior = .utilityWindow
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

private struct MenuBarFloatingBarContentView: View {
    let image: NSImage
    let imageSize: CGSize
    let onDismiss: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Image(nsImage: image)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .frame(width: imageSize.width, height: imageSize.height)
                .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))

            Button(action: onDismiss) {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help("Dismiss menu bar preview")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.14), lineWidth: 1)
        )
    }
}
