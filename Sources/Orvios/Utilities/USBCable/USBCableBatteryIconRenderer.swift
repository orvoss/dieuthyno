import AppKit
import CoreText

/// Draws a macOS-style battery glyph with the charge percentage knocked out of the fill,
/// matching the native "Show Percentage" battery icon in the menu bar.
///
/// Everything is drawn as Core Graphics paths with the `.destinationOut` blend mode. AppKit text
/// and image drawing don't reliably honour a CG blend mode, which left the digits painted on top
/// of the fill instead of cut out of it (invisible in a template image).
@MainActor
enum USBCableBatteryIconRenderer {
    static func menuBarTemplateImage(percent: Int, isCharging: Bool, isPluggedIn: Bool) -> NSImage {
        let clamped = min(max(percent, 0), 100)
        let bodySize = CGSize(width: 25, height: 12)
        let tipWidth: CGFloat = 1.5
        let tipGap: CGFloat = 1.0
        let size = NSSize(width: ceil(bodySize.width + tipGap + tipWidth) + 1, height: 16)
        // How far (in points) to lower the digits below the body's geometric centre.
        let digitsDropFromCentre: CGFloat = 1.0

        let image = NSImage(size: size, flipped: false) { bounds in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            let solid = NSColor.black.cgColor
            let dimmed = NSColor.black.withAlphaComponent(0.4).cgColor

            let body = CGRect(
                x: bounds.minX + 0.5,
                y: (bounds.midY - bodySize.height / 2).rounded(),
                width: bodySize.width,
                height: bodySize.height
            )
            let bodyPath = CGPath(roundedRect: body, cornerWidth: 3.5, cornerHeight: 3.5, transform: nil)

            ctx.saveGState()
            ctx.setBlendMode(.normal)

            // Empty part of the battery: dimmed fill (template images keep alpha).
            ctx.addPath(bodyPath)
            ctx.setFillColor(dimmed)
            ctx.fillPath()

            // Charge level: solid fill clipped to the body shape. Replace (not over) the dimmed fill.
            ctx.saveGState()
            ctx.addPath(bodyPath)
            ctx.clip()
            ctx.setBlendMode(.copy)
            ctx.setFillColor(solid)
            ctx.fill(CGRect(x: body.minX, y: body.minY, width: body.width * CGFloat(clamped) / 100, height: body.height))
            ctx.restoreGState()

            // Terminal nub.
            let tipHeight = (body.height * 0.38).rounded()
            let tip = CGRect(x: body.maxX + tipGap, y: body.midY - tipHeight / 2, width: tipWidth, height: tipHeight)
            ctx.addPath(CGPath(roundedRect: tip, cornerWidth: tipWidth / 2, cornerHeight: tipWidth / 2, transform: nil))
            ctx.setFillColor(dimmed)
            ctx.fillPath()

            // Number (+ bolt or plug), knocked out so the menu bar shows through.
            let indicator: Indicator = isCharging ? .bolt : (isPluggedIn ? .plug : .none)
            let fontSize: CGFloat = clamped >= 100 ? (indicator == .none ? 9.5 : 8.5) : 10
            let font = NSFont.systemFont(ofSize: fontSize, weight: .bold)
            let textPath = digitsPath("\(clamped)", font: font)
            let textBox = textPath.boundingBoxOfPath

            let indicatorSize = indicator.size(forHeight: body.height - 3)
            let spacing: CGFloat = indicator == .none ? 0 : 0.75
            let contentWidth = textBox.width + spacing + indicatorSize.width
            let startX = body.midX - contentWidth / 2

            let cutout = CGMutablePath()
            // Centre the digits' visible ink in the body, then nudge down: exact centring reads
            // as too high in the menu bar (checked against the native battery icon).
            let textYOffset = ((body.midY - textBox.midY - digitsDropFromCentre) * 2).rounded() / 2
            cutout.addPath(
                textPath,
                transform: CGAffineTransform(
                    translationX: (startX - textBox.minX).rounded(.toNearestOrAwayFromZero),
                    y: textYOffset
                )
            )
            if indicator != .none {
                let rect = CGRect(
                    x: startX + textBox.width + spacing,
                    y: body.midY - indicatorSize.height / 2,
                    width: indicatorSize.width,
                    height: indicatorSize.height
                )
                cutout.addPath(indicator.path(in: rect))
            }

            ctx.setBlendMode(.destinationOut)
            ctx.setFillColor(solid)
            ctx.addPath(cutout)
            ctx.fillPath()
            ctx.restoreGState()
            return true
        }
        image.isTemplate = true
        return image
    }

    private enum Indicator {
        case none, bolt, plug

        func size(forHeight height: CGFloat) -> CGSize {
            switch self {
            case .none: return .zero
            case .bolt: return CGSize(width: (height * 0.58).rounded(), height: height)
            case .plug: return CGSize(width: (height * 0.62).rounded(), height: height)
            }
        }

        func path(in r: CGRect) -> CGPath {
            let p = CGMutablePath()
            switch self {
            case .none:
                break
            case .bolt:
                // Classic lightning bolt, drawn in a unit box then scaled into `r`.
                let pts: [(CGFloat, CGFloat)] = [
                    (0.62, 1.00), (0.00, 0.42), (0.44, 0.42),
                    (0.36, 0.00), (1.00, 0.60), (0.56, 0.60),
                ]
                p.addLines(between: pts.map { CGPoint(x: r.minX + $0.0 * r.width, y: r.minY + $0.1 * r.height) })
                p.closeSubpath()
            case .plug:
                // Two prongs on top, rounded head, cord below.
                let w = r.width, h = r.height
                let prongW = max(1, w * 0.18)
                let prongH = h * 0.28
                p.addRect(CGRect(x: r.minX + w * 0.18, y: r.maxY - prongH, width: prongW, height: prongH))
                p.addRect(CGRect(x: r.maxX - w * 0.18 - prongW, y: r.maxY - prongH, width: prongW, height: prongH))
                p.addRoundedRect(
                    in: CGRect(x: r.minX, y: r.minY + h * 0.28, width: w, height: h * 0.46),
                    cornerWidth: w * 0.25,
                    cornerHeight: w * 0.25
                )
                let cordW = max(1, w * 0.26)
                p.addRect(CGRect(x: r.midX - cordW / 2, y: r.minY, width: cordW, height: h * 0.3))
            }
            return p
        }
    }

    /// Glyph outlines for `string`, laid out on a baseline at y = 0.
    private static func digitsPath(_ string: String, font: NSFont) -> CGPath {
        let attributed = NSAttributedString(
            string: string,
            attributes: [.font: font, .kern: -0.3]
        )
        let line = CTLineCreateWithAttributedString(attributed)
        let path = CGMutablePath()
        let runs = CTLineGetGlyphRuns(line) as? [CTRun] ?? []
        for run in runs {
            let count = CTRunGetGlyphCount(run)
            guard count > 0 else { continue }
            // Digits always come from the system font, so no per-run font fallback is needed.
            let runFont = font as CTFont
            var glyphs = [CGGlyph](repeating: 0, count: count)
            var positions = [CGPoint](repeating: .zero, count: count)
            CTRunGetGlyphs(run, CFRange(location: 0, length: count), &glyphs)
            CTRunGetPositions(run, CFRange(location: 0, length: count), &positions)
            for index in 0..<count {
                guard let glyphPath = CTFontCreatePathForGlyph(runFont, glyphs[index], nil) else { continue }
                path.addPath(
                    glyphPath,
                    transform: CGAffineTransform(translationX: positions[index].x, y: positions[index].y)
                )
            }
        }
        return path
    }
}
