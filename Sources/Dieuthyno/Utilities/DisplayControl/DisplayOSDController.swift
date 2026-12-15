import AppKit
import Foundation
import DieuthynoCore
import SwiftUI

/// Native-style translucent macOS floating OSD HUD displayed briefly when adjusting external
/// monitor brightness or speaker volume with keyboard media keys.
@MainActor
public final class DisplayOSDController {
    private struct OSDPayload {
        let symbolName: String
        let title: String
        let value: Double
        let isMuted: Bool
    }

    private var panel: FloatingOverlayPanel?
    private var hostingView: NSHostingView<DisplayOSDView>?
    private nonisolated(unsafe) var dismissTask: Task<Void, Never>?

    public init() {}

    deinit {
        dismissTask?.cancel()
    }

    public func show(
        symbolName: String,
        displayName: String,
        value: Double,
        isMuted: Bool = false,
        on displayID: CGDirectDisplayID
    ) {
        dismissTask?.cancel()

        let screen = NSScreen.screens.first(where: { screen in
            let number = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
            return number == displayID
        }) ?? NSScreen.main

        guard let screen else { return }

        let width: CGFloat = 200
        let height: CGFloat = 92
        let visible = screen.visibleFrame
        let origin = NSPoint(
            x: visible.midX - width / 2.0,
            y: visible.minY + 86
        )
        let frame = NSRect(origin: origin, size: NSSize(width: width, height: height))

        let payload = OSDPayload(
            symbolName: symbolName,
            title: displayName,
            value: min(max(value, 0), 1),
            isMuted: isMuted
        )

        let targetPanel = ensurePanel(frame: frame)
        targetPanel.setFrame(frame, display: true)
        let osdView = DisplayOSDView(
            symbolName: payload.symbolName,
            title: payload.title,
            value: payload.value,
            isMuted: payload.isMuted
        )
        if let existingHosting = hostingView {
            existingHosting.rootView = osdView
            existingHosting.frame = NSRect(origin: .zero, size: frame.size)
        } else {
            let newHosting = NSHostingView(rootView: osdView)
            newHosting.frame = NSRect(origin: .zero, size: frame.size)
            targetPanel.contentView = newHosting
            hostingView = newHosting
        }
        targetPanel.alphaValue = 1
        targetPanel.orderFrontRegardless()

        dismissTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(1_150))
            guard !Task.isCancelled, let self, let panel = self.panel else { return }
            panel.hideAnimated(duration: 0.22)
        }
    }

    public func cleanup() {
        dismissTask?.cancel()
        dismissTask = nil
        panel?.orderOut(nil)
        panel?.contentView = nil
        panel?.close()
        panel = nil
        hostingView = nil
    }

    private func ensurePanel(frame: NSRect) -> FloatingOverlayPanel {
        if let existing = panel {
            return existing
        }

        let newPanel = FloatingOverlayPanel(contentRect: frame, level: .statusBar, ignoresMouseEvents: true)
        self.panel = newPanel
        return newPanel
    }
}

private struct DisplayOSDView: View {
    let symbolName: String
    let title: String
    let value: Double
    let isMuted: Bool

    private let segmentCount = 16

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: symbolName)
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(isMuted ? .secondary : .primary)

                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.system(size: 11.5, weight: .semibold))
                        .lineLimit(1)
                    Text(isMuted ? "Muted" : "\(Int((value * 100).rounded()))%")
                        .font(.system(size: 10.5))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }

                Spacer(minLength: 0)
            }

            HStack(spacing: 3) {
                ForEach(0..<segmentCount, id: \.self) { index in
                    let threshold = Double(index + 1) / Double(segmentCount)
                    let filled = !isMuted && (value >= threshold - 0.025) && value > 0.005
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .fill(filled ? Color.primary.opacity(0.9) : Color.primary.opacity(0.18))
                        .frame(height: 6)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(width: 200, height: 92)
        .background(VisualEffectBackground(material: .hudWindow, blendingMode: .behindWindow))
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.16), lineWidth: 0.75)
        )
    }
}
