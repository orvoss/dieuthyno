import AppKit
import SwiftUI

/// Standardized non-activating borderless floating `NSPanel` for HUDs, toasts, and lightweight overlays.
/// Guarantees `isReleasedWhenClosed = false`, full-screen space visibility, screen-under-cursor placement,
/// and smooth fade-in / fade-out transitions.
@MainActor
open class FloatingOverlayPanel: NSPanel {
    public enum Placement: Sendable {
        case topCenter(offsetFromTop: CGFloat = 44)
        case bottomCenter(offsetFromBottom: CGFloat = 88)
        case center
    }

    public init(
        contentRect: NSRect = NSRect(x: 0, y: 0, width: 220, height: 48),
        level: NSWindow.Level = .statusBar,
        ignoresMouseEvents: Bool = true
    ) {
        super.init(
            contentRect: contentRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )

        self.isReleasedWhenClosed = false
        self.isOpaque = false
        self.backgroundColor = .clear
        self.hasShadow = true
        self.level = level
        self.ignoresMouseEvents = ignoresMouseEvents
        self.hidesOnDeactivate = false
        self.animationBehavior = .none
        self.collectionBehavior = [
            .canJoinAllSpaces,
            .fullScreenAuxiliary,
            .ignoresCycle,
            .stationary
        ]
    }

    public override var canBecomeKey: Bool { false }
    public override var canBecomeMain: Bool { false }

    /// Returns the screen currently containing the mouse cursor, falling back to `NSScreen.main`.
    public static func screenUnderCursor() -> NSScreen? {
        let cursor = NSEvent.mouseLocation
        return NSScreen.screens.first { NSMouseInRect(cursor, $0.frame, false) }
            ?? NSScreen.main
            ?? NSScreen.screens.first
    }

    /// Positions the panel on the screen under the cursor using `placement` and `size`.
    public func positionOnActiveScreen(size: CGSize, placement: Placement = .bottomCenter()) {
        guard let screen = Self.screenUnderCursor() else { return }
        let visible = screen.visibleFrame
        let x = round(visible.midX - size.width / 2)
        let y: CGFloat
        switch placement {
        case .topCenter(let offset):
            y = round(visible.maxY - size.height - offset)
        case .bottomCenter(let offset):
            y = round(visible.minY + offset)
        case .center:
            y = round(visible.midY - size.height / 2)
        }
        setFrame(NSRect(x: x, y: y, width: size.width, height: size.height), display: true)
    }

    /// Shows the panel with a brief fade-in animation without stealing focus.
    public func showAnimated(duration: TimeInterval = 0.14) {
        if !isVisible {
            alphaValue = 0
            orderFrontRegardless()
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = duration
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            animator().alphaValue = 1
        }
    }

    /// Fades out and orders the panel out cleanly.
    public func hideAnimated(duration: TimeInterval = 0.16, completion: (@MainActor () -> Void)? = nil) {
        guard isVisible else {
            completion?()
            return
        }
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = duration
            context.timingFunction = CAMediaTimingFunction(name: .easeIn)
            animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if self.alphaValue <= 0.01 {
                    self.orderOut(nil)
                }
                completion?()
            }
        })
    }
}
