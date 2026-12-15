import AppKit
import Foundation
import DieuthynoCore

/// Displays a non-activating translucent snap destination preview box during drag-to-edge snapping.
@MainActor
public final class SnapPreviewOverlayController {
    private var panel: FloatingOverlayPanel?
    private var currentRect: WindowRect?

    public init() {}

    public func show(quartzRect: WindowRect, primaryScreenHeight: Double) {
        if currentRect == quartzRect, panel?.isVisible == true {
            return
        }
        currentRect = quartzRect

        let cocoa = quartzRect.toCocoaRect(primaryScreenHeight: primaryScreenHeight)
        let targetFrame = NSRect(x: cocoa.x, y: cocoa.y, width: cocoa.width, height: cocoa.height).insetBy(dx: 4, dy: 4)
        guard targetFrame.width > 10, targetFrame.height > 10 else { return }

        let panel = ensurePanel(initialFrame: targetFrame)
        updateLayerColors(for: panel)
        if !panel.isVisible {
            panel.setFrame(targetFrame, display: true)
            panel.showAnimated(duration: 0.12)
        } else {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.12
                panel.animator().setFrame(targetFrame, display: true)
            }
        }
    }

    public func hide() {
        currentRect = nil
        guard let panel, panel.isVisible else { return }
        panel.orderOut(nil)
    }

    public func cleanup() {
        currentRect = nil
        panel?.orderOut(nil)
        panel?.close()
        panel = nil
    }

    private func ensurePanel(initialFrame: NSRect) -> FloatingOverlayPanel {
        if let existing = panel {
            return existing
        }

        let newPanel = FloatingOverlayPanel(contentRect: initialFrame, level: .floating, ignoresMouseEvents: true)
        newPanel.hasShadow = false

        let effectView = NSVisualEffectView(frame: NSRect(origin: .zero, size: initialFrame.size))
        effectView.autoresizingMask = [.width, .height]
        effectView.material = .hudWindow
        effectView.blendingMode = .behindWindow
        effectView.state = .active
        effectView.wantsLayer = true
        effectView.layer?.cornerRadius = 12
        effectView.layer?.masksToBounds = true
        effectView.layer?.borderWidth = 2

        newPanel.contentView = effectView
        updateLayerColors(for: newPanel)
        self.panel = newPanel
        return newPanel
    }

    private func updateLayerColors(for panel: FloatingOverlayPanel) {
        guard let layer = panel.contentView?.layer else { return }
        panel.effectiveAppearance.performAsCurrentDrawingAppearance {
            layer.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.18).cgColor
            layer.borderColor = NSColor.controlAccentColor.withAlphaComponent(0.75).cgColor
        }
    }
}
