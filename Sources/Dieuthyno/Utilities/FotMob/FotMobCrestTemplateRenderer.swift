import AppKit
import CoreGraphics
import Foundation

/// Renders a full-color team crest into a crisp monochrome macOS menu bar template `NSImage`
/// so it matches the exact tint, weight, and adaptive light/dark styling of system menu bar icons.
enum FotMobCrestTemplateRenderer {
    static let defaultPointSize: CGFloat = 16.0

    /// Converts a source `CGImage` crest into a retina-ready (`2x`) template `CGImage`.
    ///
    /// Preserves transparent cutouts for silhouette crests and maps normalized luminance into
    /// template alpha for multi-color shields so internal emblem details remain legible at 16pt.
    static func makeTemplateCGImage(
        from sourceImage: CGImage,
        pixelDimension: Int = 32
    ) -> CGImage? {
        let workDimension = min(128, max(32, max(sourceImage.width, sourceImage.height)))
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue

        // 1. Rasterize source into a normalized RGBA8 buffer to locate tight non-transparent bounds.
        var workPixels = [UInt8](repeating: 0, count: workDimension * workDimension * 4)
        guard let workCtx = CGContext(
            data: &workPixels,
            width: workDimension,
            height: workDimension,
            bitsPerComponent: 8,
            bytesPerRow: workDimension * 4,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else { return nil }

        workCtx.interpolationQuality = .high
        let srcW = CGFloat(sourceImage.width)
        let srcH = CGFloat(sourceImage.height)
        guard srcW > 0, srcH > 0 else { return nil }
        let fitScale = min(CGFloat(workDimension) / srcW, CGFloat(workDimension) / srcH)
        let drawW = srcW * fitScale
        let drawH = srcH * fitScale
        workCtx.draw(
            sourceImage,
            in: CGRect(
                x: (CGFloat(workDimension) - drawW) / 2,
                y: (CGFloat(workDimension) - drawH) / 2,
                width: drawW,
                height: drawH
            )
        )

        var minX = workDimension
        var minY = workDimension
        var maxX = -1
        var maxY = -1
        for y in 0..<workDimension {
            let rowOffset = y * workDimension * 4
            for x in 0..<workDimension {
                let alpha = workPixels[rowOffset + x * 4 + 3]
                if alpha > 12 {
                    if x < minX { minX = x }
                    if x > maxX { maxX = x }
                    if y < minY { minY = y }
                    if y > maxY { maxY = y }
                }
            }
        }
        guard maxX >= minX, maxY >= minY, let rasterizedWork = workCtx.makeImage() else {
            return nil
        }

        let cropRect = CGRect(
            x: minX,
            y: minY,
            width: maxX - minX + 1,
            height: maxY - minY + 1
        )
        let trimmedImage = rasterizedWork.cropping(to: cropRect) ?? rasterizedWork

        // 2. Scale the trimmed crest cleanly into the final template pixel canvas.
        let outDim = max(16, pixelDimension)
        var outPixels = [UInt8](repeating: 0, count: outDim * outDim * 4)
        guard let outCtx = CGContext(
            data: &outPixels,
            width: outDim,
            height: outDim,
            bitsPerComponent: 8,
            bytesPerRow: outDim * 4,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else { return nil }

        outCtx.interpolationQuality = .high
        let inset: CGFloat = 1.0
        let available = CGFloat(outDim) - inset * 2
        let trimW = CGFloat(trimmedImage.width)
        let trimH = CGFloat(trimmedImage.height)
        let finalScale = min(available / max(1, trimW), available / max(1, trimH))
        let finalW = trimW * finalScale
        let finalH = trimH * finalScale
        outCtx.draw(
            trimmedImage,
            in: CGRect(
                x: (CGFloat(outDim) - finalW) / 2,
                y: (CGFloat(outDim) - finalH) / 2,
                width: finalW,
                height: finalH
            )
        )

        // 3. Build a 256-bin luminance histogram across visible pixels to measure internal contrast.
        var histogram = [Int](repeating: 0, count: 256)
        var visibleCount = 0
        let pixelCount = outDim * outDim
        for idx in 0..<pixelCount {
            let base = idx * 4
            let a = outPixels[base + 3]
            guard a >= 24 else { continue }
            let alphaF = Float(a) / 255.0
            let r = min(1.0, (Float(outPixels[base]) / 255.0) / alphaF)
            let g = min(1.0, (Float(outPixels[base + 1]) / 255.0) / alphaF)
            let b = min(1.0, (Float(outPixels[base + 2]) / 255.0) / alphaF)
            let lum = 0.2126 * r + 0.7152 * g + 0.0722 * b
            let bin = min(255, max(0, Int((lum * 255.0).rounded())))
            histogram[bin] += 1
            visibleCount += 1
        }
        guard visibleCount > 0 else { return nil }

        let p10Target = max(1, visibleCount / 10)
        let p90Target = max(1, (visibleCount * 9) / 10)
        var cumulative = 0
        var p10: Float = 0
        var p90: Float = 1
        var foundP10 = false
        for bin in 0..<256 {
            cumulative += histogram[bin]
            if !foundP10 && cumulative >= p10Target {
                p10 = Float(bin) / 255.0
                foundP10 = true
            }
            if cumulative >= p90Target {
                p90 = Float(bin) / 255.0
                break
            }
        }

        let spread = p90 - p10
        let preserveFlatSilhouette = spread < 0.16

        // 4. Encode as a pure-black alpha-mask template image.
        for idx in 0..<pixelCount {
            let base = idx * 4
            let a = outPixels[base + 3]
            if a == 0 {
                outPixels[base] = 0
                outPixels[base + 1] = 0
                outPixels[base + 2] = 0
                outPixels[base + 3] = 0
                continue
            }

            let finalAlpha: UInt8
            if preserveFlatSilhouette {
                finalAlpha = a
            } else {
                let alphaF = Float(a) / 255.0
                let r = min(1.0, (Float(outPixels[base]) / 255.0) / alphaF)
                let g = min(1.0, (Float(outPixels[base + 1]) / 255.0) / alphaF)
                let b = min(1.0, (Float(outPixels[base + 2]) / 255.0) / alphaF)
                let lum = 0.2126 * r + 0.7152 * g + 0.0722 * b
                let normalized = min(1.0, max(0.0, (lum - p10) / max(0.01, spread)))
                // Smoothstep contrast curve makes internal emblem markings pop at 16pt.
                let curved = normalized * normalized * (3.0 - 2.0 * normalized)
                let toneWeight = 0.28 + 0.72 * curved
                finalAlpha = UInt8(clamping: Int((alphaF * toneWeight * 255.0).rounded()))
            }

            outPixels[base] = 0
            outPixels[base + 1] = 0
            outPixels[base + 2] = 0
            outPixels[base + 3] = finalAlpha
        }

        return outCtx.makeImage()
    }

    @MainActor
    static func makeMenuBarTemplateImage(
        from image: NSImage,
        pointSize: CGFloat = defaultPointSize
    ) -> NSImage? {
        guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let templateCG = makeTemplateCGImage(from: cgImage, pixelDimension: Int((pointSize * 2).rounded()))
        else {
            return nil
        }
        let result = NSImage(cgImage: templateCG, size: NSSize(width: pointSize, height: pointSize))
        result.isTemplate = true
        return result
    }
}
