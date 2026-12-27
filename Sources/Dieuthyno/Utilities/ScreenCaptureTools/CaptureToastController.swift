import AppKit
import Foundation
import DieuthynoCore
import SwiftUI

/// Content displayed in the floating capture confirmation HUD.
public enum CaptureToastContent {
    case text(title: String, subtitle: String?, symbolName: String, tint: Color)
    case color(PickedColor, formattedValue: String, formatLabel: String)
}

/// Subtle translucent floating HUD panel that confirms OCR or color copy actions
/// without stealing focus, then fades out automatically after ~1.6 seconds.
@MainActor
public final class CaptureToastController {
    private static let displayDurationMilliseconds = 1_600
    private static let maxWidth: CGFloat = 360
    private static let fadeInDuration: TimeInterval = 0.14
    private static let fadeOutDuration: TimeInterval = 0.24

    private var panel: FloatingOverlayPanel?
    private var hostingView: NSHostingView<CaptureToastView>?
    private nonisolated(unsafe) var dismissTask: Task<Void, Never>?

    public init() {}

    deinit {
        dismissTask?.cancel()
    }

    public func show(_ content: CaptureToastContent) {
        dismissTask?.cancel()
        dismissTask = nil

        let toastPanel = ensurePanel()
        let rootView = CaptureToastView(content: content)
        let hosting: NSHostingView<CaptureToastView>
        if let existing = hostingView {
            existing.rootView = rootView
            hosting = existing
        } else {
            let created = NSHostingView(rootView: rootView)
            toastPanel.contentView = created
            hostingView = created
            hosting = created
        }

        hosting.layoutSubtreeIfNeeded()
        var fittingSize = hosting.fittingSize
        if fittingSize.width > Self.maxWidth {
            // Fixed-size content never truncates, so lay long text out again at the maximum width.
            hosting.rootView = CaptureToastView(content: content, width: Self.maxWidth)
            hosting.layoutSubtreeIfNeeded()
            fittingSize = hosting.fittingSize
        }
        let size = NSSize(
            width: max(180, min(fittingSize.width, Self.maxWidth)),
            height: max(40, fittingSize.height)
        )
        hosting.frame = NSRect(origin: .zero, size: size)

        toastPanel.positionOnActiveScreen(size: size, placement: .topCenter(offsetFromTop: 16))
        toastPanel.showAnimated(duration: Self.fadeInDuration)

        dismissTask = Task { @MainActor [weak self, weak toastPanel] in
            try? await Task.sleep(for: .milliseconds(Self.displayDurationMilliseconds))
            guard !Task.isCancelled, let self, let toastPanel, self.panel === toastPanel else {
                return
            }
            toastPanel.hideAnimated(duration: Self.fadeOutDuration)
        }
    }

    public func dismiss() {
        dismissTask?.cancel()
        dismissTask = nil
        panel?.orderOut(nil)
    }

    // MARK: - Private

    private func ensurePanel() -> FloatingOverlayPanel {
        if let existing = panel {
            return existing
        }

        let created = FloatingOverlayPanel(level: .statusBar, ignoresMouseEvents: true)
        panel = created
        return created
    }
}

// MARK: - SwiftUI HUD View

private struct CaptureToastView: View {
    let content: CaptureToastContent
    var width: CGFloat?

    var body: some View {
        if let width {
            card.frame(width: width)
        } else {
            card.fixedSize()
        }
    }

    private var card: some View {
        HStack(spacing: 10) {
            switch content {
            case .text(let title, let subtitle, let symbolName, let tint):
                ZStack {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(tint.opacity(0.16))
                        .frame(width: 28, height: 28)
                    Image(systemName: symbolName)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(tint)
                }

                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.system(size: 12.5, weight: .semibold))
                        .lineLimit(1)
                    if let subtitle, !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                }

            case .color(let color, let formattedValue, let formatLabel):
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(Color(red: color.red, green: color.green, blue: color.blue, opacity: color.alpha))
                    .frame(width: 28, height: 28)
                    .overlay(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.18), lineWidth: 1)
                    )

                VStack(alignment: .leading, spacing: 1) {
                    Text(formattedValue)
                        .font(.system(size: 12.5, weight: .semibold, design: .monospaced))
                        .lineLimit(1)
                    Text("Copied \(formatLabel)")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(.regularMaterial)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.75)
        )
    }
}
