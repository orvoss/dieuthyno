import AppKit
import Foundation
import Observation
import DieuthynoCore
import SwiftUI

@MainActor
@Observable
private final class HoldCmdQHUDModel {
    var appName: String = ""
    var appIcon: NSImage?
    var progress: Double = 0
    var isCommitted: Bool = false
}

/// Translucent floating macOS HUD displayed while the user holds ⌘Q to quit a guarded app.
@MainActor
public final class HoldCmdQHUDController {
    private static let panelSize = NSSize(width: 248, height: 74)

    private let model = HoldCmdQHUDModel()
    private var panel: FloatingOverlayPanel?
    private nonisolated(unsafe) var dismissTask: Task<Void, Never>?
    private var fadeGeneration: UInt64 = 0

    public init() {}

    deinit {
        dismissTask?.cancel()
    }

    public func show(appName: String, appIcon: NSImage?, progress: Double) {
        fadeGeneration &+= 1
        dismissTask?.cancel()
        dismissTask = nil

        model.appName = appName
        model.appIcon = appIcon
        model.progress = min(max(progress, 0), 1)
        model.isCommitted = false

        let targetPanel = ensurePanel()
        if !targetPanel.isVisible || targetPanel.alphaValue < 0.99 {
            if let frame = preferredPanelFrame() {
                targetPanel.setFrame(frame, display: true)
            }
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0
                targetPanel.animator().alphaValue = 1
            }
            targetPanel.alphaValue = 1
            targetPanel.orderFrontRegardless()
        }
    }

    public func showCommittedAndDismiss(appName: String, appIcon: NSImage?) {
        fadeGeneration &+= 1
        dismissTask?.cancel()

        model.appName = appName
        model.appIcon = appIcon
        model.progress = 1
        model.isCommitted = true

        let targetPanel = ensurePanel()
        if !targetPanel.isVisible || targetPanel.alphaValue < 0.99 {
            if let frame = preferredPanelFrame() {
                targetPanel.setFrame(frame, display: true)
            }
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0
                targetPanel.animator().alphaValue = 1
            }
            targetPanel.alphaValue = 1
            targetPanel.orderFrontRegardless()
        }

        dismissTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(220))
            guard !Task.isCancelled, let self else { return }
            self.fadeOutPanel(duration: 0.18)
        }
    }

    public func hide(animated: Bool = true) {
        dismissTask?.cancel()
        dismissTask = nil

        guard let panel, panel.isVisible else { return }
        if animated {
            fadeOutPanel(duration: 0.15)
        } else {
            fadeGeneration &+= 1
            panel.alphaValue = 0
            panel.orderOut(nil)
        }
    }

    public func cleanup() {
        fadeGeneration &+= 1
        dismissTask?.cancel()
        dismissTask = nil
        panel?.orderOut(nil)
        panel?.close()
        panel = nil
    }

    // MARK: - Private

    private func fadeOutPanel(duration: TimeInterval) {
        guard let panel else { return }
        fadeGeneration &+= 1
        let generation = fadeGeneration
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = duration
            panel.animator().alphaValue = 0
        }, completionHandler: {
            Task { @MainActor [weak self] in
                guard let self, self.fadeGeneration == generation else { return }
                self.panel?.orderOut(nil)
            }
        })
    }

    private func preferredPanelFrame() -> NSRect? {
        let screen = NSScreen.main
            ?? NSScreen.screens.first(where: { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) })
            ?? NSScreen.screens.first
        guard let screen else { return nil }

        let visible = screen.visibleFrame
        let size = Self.panelSize
        let origin = NSPoint(
            x: visible.midX - size.width / 2.0,
            y: visible.minY + 104
        )
        return NSRect(origin: origin, size: size)
    }

    private func ensurePanel() -> FloatingOverlayPanel {
        if let existing = panel {
            return existing
        }

        let initialFrame = preferredPanelFrame() ?? NSRect(origin: .zero, size: Self.panelSize)
        let newPanel = FloatingOverlayPanel(contentRect: initialFrame, level: .statusBar, ignoresMouseEvents: true)
        newPanel.contentView = NSHostingView(rootView: HoldCmdQHUDView(model: model))

        self.panel = newPanel
        return newPanel
    }
}

private struct HoldCmdQHUDView: View {
    let model: HoldCmdQHUDModel

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                Circle()
                    .stroke(Color.primary.opacity(0.14), lineWidth: 3)
                    .frame(width: 42, height: 42)

                Circle()
                    .trim(from: 0, to: CGFloat(min(max(model.progress, 0), 1)))
                    .stroke(
                        model.isCommitted ? Color.red : Color.accentColor,
                        style: StrokeStyle(lineWidth: 3, lineCap: .round)
                    )
                    .rotationEffect(.degrees(-90))
                    .frame(width: 42, height: 42)

                if let icon = model.appIcon {
                    Image(nsImage: icon)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                        .frame(width: 26, height: 26)
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                } else {
                    Image(systemName: "app.fill")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
            }

            VStack(alignment: .leading, spacing: 5) {
                Text(model.isCommitted ? "Quitting \(model.appName)" : "Hold ⌘Q to quit \(model.appName)")
                    .font(.system(size: 12.5, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.tail)

                GeometryReader { proxy in
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(Color.primary.opacity(0.14))
                        Capsule()
                            .fill(model.isCommitted ? Color.red : Color.accentColor)
                            .frame(width: max(0, proxy.size.width * CGFloat(min(max(model.progress, 0), 1))))
                    }
                }
                .frame(height: 5)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(width: 248, height: 74)
        .background(VisualEffectBackground(material: .hudWindow, blendingMode: .behindWindow))
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.16), lineWidth: 0.75)
        )
    }
}
