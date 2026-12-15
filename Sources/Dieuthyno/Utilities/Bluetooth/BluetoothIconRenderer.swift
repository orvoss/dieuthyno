import AppKit
import SwiftUI

/// Visual state for the Bluetooth menu bar rune icon.
public enum BluetoothIconState: String, Equatable, Sendable {
    case off
    case onIdle
    case connected
}

/// Renders a crisp, monochrome template Bluetooth rune `NSImage` for the macOS menu bar
/// and a matching SwiftUI vector `View` for popovers and Settings headers.
enum BluetoothIconRenderer {
    @MainActor
    static func menuBarTemplateImage(state: BluetoothIconState) -> NSImage {
        let size = NSSize(width: 16, height: 16)
        let image = NSImage(size: size, flipped: false) { bounds in
            NSColor.labelColor.setStroke()
            NSColor.labelColor.setFill()

            let cx = bounds.midX
            let topY = bounds.maxY - 2.0
            let bottomY = bounds.minY + 2.0
            let midY = bounds.midY
            let halfHeight = (topY - bottomY) / 2.0
            let wingX = cx + halfHeight * 0.62
            let leftWingX = cx - halfHeight * 0.56

            let rune = NSBezierPath()
            rune.lineWidth = 1.45
            rune.lineCapStyle = .round
            rune.lineJoinStyle = .round

            // Vertical spine + upper/lower diamond loops + crossing diagonals.
            rune.move(to: NSPoint(x: leftWingX, y: midY + halfHeight * 0.48))
            rune.line(to: NSPoint(x: wingX, y: midY - halfHeight * 0.48))
            rune.line(to: NSPoint(x: cx, y: bottomY))
            rune.line(to: NSPoint(x: cx, y: topY))
            rune.line(to: NSPoint(x: wingX, y: midY + halfHeight * 0.48))
            rune.line(to: NSPoint(x: leftWingX, y: midY - halfHeight * 0.48))
            rune.stroke()

            switch state {
            case .connected:
                let dotRadius: CGFloat = 1.15
                let leftDot = NSRect(
                    x: bounds.minX + 1.0,
                    y: midY - dotRadius,
                    width: dotRadius * 2,
                    height: dotRadius * 2
                )
                let rightDot = NSRect(
                    x: bounds.maxX - 1.0 - dotRadius * 2,
                    y: midY - dotRadius,
                    width: dotRadius * 2,
                    height: dotRadius * 2
                )
                NSBezierPath(ovalIn: leftDot).fill()
                NSBezierPath(ovalIn: rightDot).fill()

            case .off:
                let slash = NSBezierPath()
                slash.lineWidth = 1.4
                slash.lineCapStyle = .round
                slash.move(to: NSPoint(x: bounds.minX + 2.2, y: bounds.maxY - 2.2))
                slash.line(to: NSPoint(x: bounds.maxX - 2.2, y: bounds.minY + 2.2))
                slash.stroke()

            case .onIdle:
                break
            }

            return true
        }
        image.isTemplate = true
        return image
    }
}

/// Crisp vector Bluetooth rune view for SwiftUI popover and settings headers.
struct BluetoothRuneView: View {
    let isOff: Bool
    let isConnected: Bool

    var body: some View {
        ZStack {
            BluetoothRuneShape()
                .stroke(style: StrokeStyle(lineWidth: 1.55, lineCap: .round, lineJoin: .round))

            if isConnected && !isOff {
                HStack {
                    Circle().frame(width: 2.5, height: 2.5)
                    Spacer()
                    Circle().frame(width: 2.5, height: 2.5)
                }
            }

            if isOff {
                Path { path in
                    path.move(to: CGPoint(x: 1.5, y: 1.5))
                    path.addLine(to: CGPoint(x: 13.5, y: 13.5))
                }
                .stroke(style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
            }
        }
        .frame(width: 15, height: 15)
    }
}

private struct BluetoothRuneShape: Shape {
    func path(in rect: CGRect) -> Path {
        let cx = rect.midX
        let topY = rect.minY + 1.2
        let bottomY = rect.maxY - 1.2
        let midY = rect.midY
        let halfH = (bottomY - topY) / 2.0
        let rightX = cx + halfH * 0.62
        let leftX = cx - halfH * 0.56

        var path = Path()
        path.move(to: CGPoint(x: leftX, y: midY - halfH * 0.48))
        path.addLine(to: CGPoint(x: rightX, y: midY + halfH * 0.48))
        path.addLine(to: CGPoint(x: cx, y: bottomY))
        path.addLine(to: CGPoint(x: cx, y: topY))
        path.addLine(to: CGPoint(x: rightX, y: midY - halfH * 0.48))
        path.addLine(to: CGPoint(x: leftX, y: midY + halfH * 0.48))
        return path
    }
}
