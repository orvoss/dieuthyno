import AppKit
import Foundation
import Observation
import DieuthynoCore
import SwiftUI

@MainActor
@Observable
private final class KeyboardLockHUDModel {
    var remainingCountdownText: String?
    var blockedEventCount: Int = 0
    var showBlockedKeyCount: Bool = true
    var showHardwareKeyNote: Bool = true
    var lockScope: KeyboardLockScope = .allKeyboards
    var unlockShortcutDisplay: String?
}

/// Floating, mouse-clickable translucent macOS HUD displayed while Keyboard Clean Lock is active.
///
/// Sits at `.statusBar` window level across all Spaces and full-screen apps without stealing focus,
/// keeping the **Unlock Keyboard** button immediately clickable with the mouse or trackpad.
@MainActor
public final class KeyboardLockHUDController {
    private static let panelWidth: CGFloat = 456
    private static let compactHeight: CGFloat = 68
    private static let expandedHeight: CGFloat = 94

    public var onUnlockRequested: (() -> Void)?

    private let model = KeyboardLockHUDModel()
    private var panel: FloatingOverlayPanel?
    private var visibilityToken: UInt64 = 0

    public var isVisible: Bool {
        panel?.isVisible == true
    }

    public init() {}

    public func showOrUpdate(
        remainingCountdownText: String?,
        blockedEventCount: Int,
        showBlockedKeyCount: Bool,
        showHardwareKeyNote: Bool,
        lockScope: KeyboardLockScope,
        unlockShortcutDisplay: String? = nil
    ) {
        visibilityToken &+= 1
        let noteVisibilityChanged = model.showHardwareKeyNote != showHardwareKeyNote

        model.remainingCountdownText = remainingCountdownText
        model.blockedEventCount = blockedEventCount
        model.showBlockedKeyCount = showBlockedKeyCount
        model.showHardwareKeyNote = showHardwareKeyNote
        model.lockScope = lockScope
        model.unlockShortcutDisplay = unlockShortcutDisplay

        let targetPanel = ensurePanel()
        let desiredSize = panelSize(showHardwareKeyNote: showHardwareKeyNote)

        if !targetPanel.isVisible || targetPanel.alphaValue < 0.99 {
            if let frame = preferredPanelFrame(size: desiredSize) {
                targetPanel.setFrame(frame, display: true)
            }
            // Cancel any in-flight fade-out animation immediately so a rapid unlock → re-lock
            // never lets a stale fade-out hide the HUD.
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0
                targetPanel.animator().alphaValue = 1
            }
            targetPanel.alphaValue = 1
            targetPanel.orderFrontRegardless()
        } else if noteVisibilityChanged || abs(targetPanel.frame.height - desiredSize.height) > 0.5 {
            var updatedFrame = targetPanel.frame
            let topEdge = updatedFrame.maxY
            updatedFrame.size = desiredSize
            updatedFrame.origin.y = topEdge - desiredSize.height
            targetPanel.setFrame(updatedFrame, display: true)
            targetPanel.invalidateShadow()
        }
    }

    public func hide(animated: Bool = true) {
        visibilityToken &+= 1
        let hideToken = visibilityToken
        guard let panel, panel.isVisible else { return }
        if animated {
            NSAnimationContext.runAnimationGroup({ context in
                context.duration = 0.16
                panel.animator().alphaValue = 0
            }, completionHandler: {
                Task { @MainActor [weak self] in
                    guard let self, self.visibilityToken == hideToken else { return }
                    self.panel?.orderOut(nil)
                }
            })
        } else {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0
                panel.animator().alphaValue = 0
            }
            panel.alphaValue = 0
            panel.orderOut(nil)
        }
    }

    public func cleanup() {
        visibilityToken &+= 1
        panel?.orderOut(nil)
        panel?.close()
        panel = nil
    }

    // MARK: - Private

    private func panelSize(showHardwareKeyNote: Bool) -> NSSize {
        NSSize(
            width: Self.panelWidth,
            height: showHardwareKeyNote ? Self.expandedHeight : Self.compactHeight
        )
    }

    private func preferredPanelFrame(size: NSSize) -> NSRect? {
        let mouseLocation = NSEvent.mouseLocation
        let screen = NSScreen.screens.first(where: { NSMouseInRect(mouseLocation, $0.frame, false) })
            ?? NSScreen.main
            ?? NSScreen.screens.first
        guard let screen else { return nil }

        let visible = screen.visibleFrame
        let margin: CGFloat = 16
        let originX = min(
            max(visible.midX - size.width / 2.0, visible.minX + margin),
            max(visible.minX + margin, visible.maxX - size.width - margin)
        )
        let originY = max(visible.minY + margin, visible.maxY - size.height - 20)
        return NSRect(origin: NSPoint(x: round(originX), y: round(originY)), size: size)
    }

    private func ensurePanel() -> FloatingOverlayPanel {
        if let existing = panel {
            return existing
        }

        let initialSize = panelSize(showHardwareKeyNote: model.showHardwareKeyNote)
        let initialFrame = preferredPanelFrame(size: initialSize) ?? NSRect(origin: .zero, size: initialSize)
        // Mouse-clickable (Unlock button) and draggable, but never key/main, so it never steals focus.
        let newPanel = FloatingOverlayPanel(contentRect: initialFrame, level: .statusBar, ignoresMouseEvents: false)
        newPanel.isMovableByWindowBackground = true
        let view = KeyboardLockHUDView(model: model) { [weak self] in
            self?.onUnlockRequested?()
        }
        newPanel.contentView = NSHostingView(rootView: view)
        self.panel = newPanel
        return newPanel
    }
}

private struct KeyboardLockHUDView: View {
    let model: KeyboardLockHUDModel
    let onUnlock: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color.orange.opacity(0.18))
                        .frame(width: 38, height: 38)
                    Image(systemName: "lock.fill")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.orange)
                }

                VStack(alignment: .leading, spacing: 3) {
                    Text("Keyboard Locked for Cleaning")
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)

                    HStack(spacing: 10) {
                        if let countdown = model.remainingCountdownText {
                            HStack(spacing: 3) {
                                Image(systemName: "timer")
                                    .font(.system(size: 10.5, weight: .medium))
                                Text(countdown)
                                    .monospacedDigit()
                            }
                            .foregroundStyle(.orange)
                        }

                        if model.showBlockedKeyCount {
                            HStack(spacing: 3) {
                                Image(systemName: "hand.raised.fill")
                                    .font(.system(size: 10, weight: .medium))
                                Text("\(model.blockedEventCount) \(model.blockedEventCount == 1 ? "key" : "keys") blocked")
                                    .monospacedDigit()
                            }
                            .foregroundStyle(.secondary)
                        }

                        if model.lockScope == .builtInOnly {
                            Text("Built-In Only")
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(
                                    Capsule()
                                        .fill(Color.primary.opacity(0.08))
                                )
                        }
                    }
                    .font(.system(size: 11))
                    .lineLimit(1)
                }

                Spacer(minLength: 6)

                VStack(alignment: .trailing, spacing: 3) {
                    Button {
                        onUnlock()
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "lock.open.fill")
                                .font(.system(size: 11.5, weight: .semibold))
                            Text("Unlock Keyboard")
                                .font(.system(size: 12, weight: .semibold))
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.orange)
                    .controlSize(.small)

                    if let shortcut = model.unlockShortcutDisplay {
                        Text("or press \(shortcut)")
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
            }

            if model.showHardwareKeyNote {
                HStack(spacing: 5) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 10))
                        .foregroundStyle(.orange.opacity(0.85))
                    Text("Hardware Power / Touch ID presses cannot be blocked by macOS.")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(width: 456, height: model.showHardwareKeyNote ? 94 : 68, alignment: .leading)
        .background(VisualEffectBackground(material: .hudWindow, blendingMode: .behindWindow))
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.orange.opacity(0.45), lineWidth: 1)
        )
    }
}
