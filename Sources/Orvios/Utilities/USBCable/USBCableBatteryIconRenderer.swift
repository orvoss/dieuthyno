import AppKit

/// Draws a macOS-style battery glyph with the charge percentage knocked out of the fill,
/// matching the native "Show Percentage" battery icon in the menu bar.
@MainActor
enum USBCableBatteryIconRenderer {
    static func menuBarTemplateImage(percent: Int, isCharging: Bool, isPluggedIn: Bool) -> NSImage {
        let clamped = min(max(percent, 0), 100)
        let bodySize = NSSize(width: 26, height: 12.5)
        let tipWidth: CGFloat = 1.75
        let tipGap: CGFloat = 1.0
        let size = NSSize(width: ceil(bodySize.width + tipGap + tipWidth) + 1, height: 16)

        let image = NSImage(size: size, flipped: false) { bounds in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }

            let body = NSRect(
                x: bounds.minX + 0.5,
                y: bounds.midY - bodySize.height / 2,
                width: bodySize.width,
                height: bodySize.height
            )
            let cornerRadius: CGFloat = 3.8
            let bodyPath = NSBezierPath(roundedRect: body, xRadius: cornerRadius, yRadius: cornerRadius)

            // Empty part of the battery: dimmed fill (template images keep alpha).
            NSColor.labelColor.withAlphaComponent(0.4).setFill()
            bodyPath.fill()

            // Charge level: solid fill clipped to the body shape.
            NSGraphicsContext.saveGraphicsState()
            bodyPath.addClip()
            let levelWidth = body.width * CGFloat(clamped) / 100
            NSColor.labelColor.setFill()
            NSRect(x: body.minX, y: body.minY, width: levelWidth, height: body.height).fill()
            NSGraphicsContext.restoreGraphicsState()

            // Terminal nub.
            let tipHeight = body.height * 0.36
            let tip = NSRect(
                x: body.maxX + tipGap,
                y: body.midY - tipHeight / 2,
                width: tipWidth,
                height: tipHeight
            )
            NSColor.labelColor.withAlphaComponent(0.4).setFill()
            NSBezierPath(
                roundedRect: tip,
                xRadius: tipWidth / 2,
                yRadius: tipWidth / 2
            ).fill()

            // Knock the number (and bolt) out of the body so the menu bar shows through.
            let showsBolt = isCharging || isPluggedIn
            let text = "\(clamped)" as NSString
            let fontSize: CGFloat = clamped >= 100 ? (showsBolt ? 8.5 : 9.5) : 10.5
            let font = NSFont.systemFont(ofSize: fontSize, weight: .bold)
            let attributes: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: NSColor.black,
                .kern: -0.2,
            ]
            let textSize = text.size(withAttributes: attributes)

            var bolt: NSImage?
            var boltSize = NSSize.zero
            if showsBolt,
               let symbol = NSImage(
                   systemSymbolName: isCharging ? "bolt.fill" : "powerplug.portrait.fill",
                   accessibilityDescription: nil
               )?.withSymbolConfiguration(.init(pointSize: 8, weight: .black))
            {
                bolt = symbol
                boltSize = symbol.size
            }

            let spacing: CGFloat = bolt == nil ? 0 : 0.5
            let contentWidth = textSize.width + spacing + boltSize.width
            var x = body.midX - contentWidth / 2

            context.saveGState()
            context.setBlendMode(.destinationOut)
            // Centre the digits' cap height in the body; draw(at:) places the baseline at origin.y - descender.
            let baselineY = body.midY - font.capHeight / 2
            let textOrigin = NSPoint(x: x, y: baselineY + font.descender)
            text.draw(at: textOrigin, withAttributes: attributes)
            x += textSize.width + spacing
            if let bolt {
                bolt.draw(
                    in: NSRect(
                        x: x,
                        y: body.midY - boltSize.height / 2,
                        width: boltSize.width,
                        height: boltSize.height
                    ),
                    from: .zero,
                    operation: .destinationOut,
                    fraction: 1
                )
            }
            context.restoreGState()
            return true
        }
        image.isTemplate = true
        return image
    }
}
