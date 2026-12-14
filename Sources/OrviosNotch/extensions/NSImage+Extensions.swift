//
//  Image2Color.swift
//  boringNotch
//
//  Created by Richard Kunkli on 07/08/2024.
//

import SwiftUI
import AppKit
import Cocoa
import Foundation
import CoreImage
import CoreGraphics
import CoreImage.CIFilterBuiltins

extension NSImage {

    
    func averageColor(completion: @escaping (NSColor?) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            guard let cgImage = self.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
                DispatchQueue.main.async {
                    completion(nil)
                }
                return
            }
            
            // Downsample to a tiny bitmap: averaging 256 pixels is visually equivalent
            // to averaging full-resolution artwork, at a fraction of the cost.
            let width = 16
            let height = 16
            let totalPixels = width * height
            
            guard let context = CGContext(data: nil,
                                          width: width,
                                          height: height,
                                          bitsPerComponent: 8,
                                          bytesPerRow: width * 4,
                                          space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
                DispatchQueue.main.async {
                    completion(nil)
                }
                return
            }
            
            context.interpolationQuality = .medium
            context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
            
            guard let data = context.data else {
                DispatchQueue.main.async {
                    completion(nil)
                }
                return
            }
            
            let pointer = data.bindMemory(to: UInt32.self, capacity: totalPixels)
            
            var totalRed: UInt64 = 0
            var totalGreen: UInt64 = 0
            var totalBlue: UInt64 = 0
            
            for i in 0..<totalPixels {
                let color = pointer[i]
                totalRed += UInt64(color & 0xFF)
                totalGreen += UInt64((color >> 8) & 0xFF)
                totalBlue += UInt64((color >> 16) & 0xFF)
            }
            
            let averageRed = CGFloat(totalRed) / CGFloat(totalPixels) / 255.0
            let averageGreen = CGFloat(totalGreen) / CGFloat(totalPixels) / 255.0
            let averageBlue = CGFloat(totalBlue) / CGFloat(totalPixels) / 255.0
            
            let minBrightness: CGFloat = 0.5
            let isNearBlack = averageRed < 0.03 && averageGreen < 0.03 && averageBlue < 0.03
            
            var finalColor: NSColor
            
            if isNearBlack {
                // If it's near black, just return a gray color with the minimum brightness
                finalColor = NSColor(white: minBrightness, alpha: 1.0)
            } else {
                var color = NSColor(red: averageRed, green: averageGreen, blue: averageBlue, alpha: 1.0)
                
                var hue: CGFloat = 0
                var saturation: CGFloat = 0
                var brightness: CGFloat = 0
                var alpha: CGFloat = 0
                
                color.getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: &alpha)
                
                if brightness < minBrightness {
                    // Increase brightness while maintaining hue and reducing saturation
                    let saturationScale = brightness / minBrightness
                    color = NSColor(hue: hue,
                                    saturation: saturation * saturationScale,
                                    brightness: minBrightness,
                                    alpha: alpha)
                }
                
                finalColor = color
            }
            
            DispatchQueue.main.async {
                completion(finalColor)
            }
        }
        
    }
    
    /// Shared across calls; creating a `CIContext` is expensive.
    private static let sharedCIContext = CIContext(options: nil)
    
    func getBrightness() -> CGFloat {
        guard let cgImage = self.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            return 0
        }
        
        let inputImage = CIImage(cgImage: cgImage)
        
        let filter = CIFilter.areaAverage()
        filter.inputImage = inputImage
        filter.extent = inputImage.extent
        
        guard let outputImage = filter.outputImage else {
            return 0
        }
        
        let context = NSImage.sharedCIContext
        
        var bitmap = [UInt8](repeating: 0, count: 4)
        context.render(outputImage,
                       toBitmap: &bitmap,
                       rowBytes: 4,
                       bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
                       format: .RGBA8,
                       colorSpace: CGColorSpaceCreateDeviceRGB())
        
        let brightness = (0.2126 * CGFloat(bitmap[0]) + 0.7152 * CGFloat(bitmap[1]) + 0.0722 * CGFloat(bitmap[2])) / 255.0
        
        return brightness
    }

    /// Trims symmetric near-black letterbox/pillarbox bars (common on YouTube thumbnails
    /// and auto-generated Topic covers) and center-crops non-square artwork to 1:1.
    func preparedForAlbumArt() -> NSImage {
        guard let cgImage = self.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            return self
        }

        let origWidth = cgImage.width
        let origHeight = cgImage.height
        guard origWidth >= 16, origHeight >= 16 else {
            return self
        }

        var workingImage = cgImage

        if let trimmed = Self.trimSymmetricBlackBars(from: workingImage) {
            workingImage = trimmed
        }

        let width = workingImage.width
        let height = workingImage.height
        if abs(width - height) > 2 {
            let side = min(width, height)
            let cropRect = CGRect(
                x: (width - side) / 2,
                y: (height - side) / 2,
                width: side,
                height: side
            )
            if let squared = workingImage.cropping(to: cropRect) {
                workingImage = squared
            }
        }

        if workingImage === cgImage {
            return self
        }

        return NSImage(
            cgImage: workingImage,
            size: NSSize(width: workingImage.width, height: workingImage.height)
        )
    }

    private static func trimSymmetricBlackBars(from cgImage: CGImage) -> CGImage? {
        let origWidth = cgImage.width
        let origHeight = cgImage.height
        let maxAnalysisSide: CGFloat = 240
        let scale = min(1.0, maxAnalysisSide / CGFloat(max(origWidth, origHeight)))
        let w = max(16, Int((CGFloat(origWidth) * scale).rounded()))
        let h = max(16, Int((CGFloat(origHeight) * scale).rounded()))

        let bytesPerRow = w * 4
        var pixels = [UInt8](repeating: 0, count: h * bytesPerRow)
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue

        guard let context = CGContext(
            data: &pixels,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: bitmapInfo
        ) else {
            return nil
        }

        context.interpolationQuality = .low
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: w, height: h))

        let blackThreshold: UInt8 = 18
        let barMatchRatio = 0.97

        func isBlackPixel(x: Int, y: Int) -> Bool {
            let offset = y * bytesPerRow + x * 4
            return pixels[offset] <= blackThreshold
                && pixels[offset + 1] <= blackThreshold
                && pixels[offset + 2] <= blackThreshold
        }

        func isBlackRow(_ y: Int) -> Bool {
            var blackCount = 0
            for x in 0..<w {
                if isBlackPixel(x: x, y: y) {
                    blackCount += 1
                }
            }
            return Double(blackCount) / Double(w) >= barMatchRatio
        }

        func isBlackColumn(_ x: Int, yStart: Int, yEnd: Int) -> Bool {
            let span = yEnd - yStart
            guard span > 0 else { return false }
            var blackCount = 0
            for y in yStart..<yEnd {
                if isBlackPixel(x: x, y: y) {
                    blackCount += 1
                }
            }
            return Double(blackCount) / Double(span) >= barMatchRatio
        }

        var topBars = 0
        while topBars < h / 2 && isBlackRow(topBars) {
            topBars += 1
        }

        var bottomBars = 0
        while bottomBars < h / 2 && isBlackRow(h - 1 - bottomBars) {
            bottomBars += 1
        }

        let minBarY = max(2, Int(Double(h) * 0.03))
        let maxAsymmetryY = max(4, Int(Double(h) * 0.06))
        let shouldTrimY = topBars >= minBarY
            && bottomBars >= minBarY
            && abs(topBars - bottomBars) <= maxAsymmetryY
            && (h - topBars - bottomBars) >= Int(Double(h) * 0.40)

        let yStart = shouldTrimY ? min(topBars + 1, h / 2 - 1) : 0
        let yEnd = shouldTrimY ? max(h - bottomBars - 1, h / 2 + 1) : h

        var leftBars = 0
        while leftBars < w / 2 && isBlackColumn(leftBars, yStart: yStart, yEnd: yEnd) {
            leftBars += 1
        }

        var rightBars = 0
        while rightBars < w / 2 && isBlackColumn(w - 1 - rightBars, yStart: yStart, yEnd: yEnd) {
            rightBars += 1
        }

        let minBarX = max(2, Int(Double(w) * 0.03))
        let maxAsymmetryX = max(4, Int(Double(w) * 0.06))
        let shouldTrimX = leftBars >= minBarX
            && rightBars >= minBarX
            && abs(leftBars - rightBars) <= maxAsymmetryX
            && (w - leftBars - rightBars) >= Int(Double(w) * 0.40)

        guard shouldTrimY || shouldTrimX else {
            return nil
        }

        let xStart = shouldTrimX ? min(leftBars + 1, w / 2 - 1) : 0
        let xEnd = shouldTrimX ? max(w - rightBars - 1, w / 2 + 1) : w

        // Guard against genuinely all-black artwork: ensure the remaining interior has visible content.
        let innerW = xEnd - xStart
        let innerH = yEnd - yStart
        guard innerW > 0, innerH > 0 else { return nil }

        let stepX = max(1, innerW / 16)
        let stepY = max(1, innerH / 16)
        var lumaSum: Double = 0
        var samples = 0
        var sy = yStart
        while sy < yEnd {
            var sx = xStart
            while sx < xEnd {
                let offset = sy * bytesPerRow + sx * 4
                let r = Double(pixels[offset]) / 255.0
                let g = Double(pixels[offset + 1]) / 255.0
                let b = Double(pixels[offset + 2]) / 255.0
                lumaSum += 0.2126 * r + 0.7152 * g + 0.0722 * b
                samples += 1
                sx += stepX
            }
            sy += stepY
        }

        guard samples > 0, (lumaSum / Double(samples)) > 0.03 else {
            return nil
        }

        let scaleX = Double(origWidth) / Double(w)
        let scaleY = Double(origHeight) / Double(h)
        let cropX = max(0, Int((Double(xStart) * scaleX).rounded()))
        let cropY = max(0, Int((Double(yStart) * scaleY).rounded()))
        let cropW = min(origWidth - cropX, Int((Double(innerW) * scaleX).rounded()))
        let cropH = min(origHeight - cropY, Int((Double(innerH) * scaleY).rounded()))

        guard cropW >= 16, cropH >= 16 else { return nil }
        return cgImage.cropping(to: CGRect(x: cropX, y: cropY, width: cropW, height: cropH))
    }
}

extension Color {
    func ensureMinimumBrightness(factor: CGFloat) -> Color {
        guard factor >= 0 && factor <= 1 else {
            return self // Return original color if factor is out of bounds
        }
        
        let nsColor = NSColor(self)
        
        // Convert to RGB color space
        guard let rgbColor = nsColor.usingColorSpace(.sRGB) else {
            return self // Return original color if conversion fails
        }
        
        var red: CGFloat = 0
        var green: CGFloat = 0
        var blue: CGFloat = 0
        var alpha: CGFloat = 0
        
        rgbColor.getRed(&red, green: &green, blue: &blue, alpha: &alpha)
        
        // Calculate perceived brightness using the formula: (0.299*R + 0.587*G + 0.114*B)
        let perceivedBrightness = (0.2126 * red + 0.7152 * green + 0.0722 * blue)
        
        // Already bright enough: never darken.
        if perceivedBrightness >= factor {
            return self
        }
        
        // Pure (or nearly) black can't be scaled up proportionally; use a neutral gray at the target brightness.
        if perceivedBrightness <= 0.001 {
            return Color(red: Double(factor), green: Double(factor), blue: Double(factor), opacity: Double(alpha))
        }
        
        let scale = factor / perceivedBrightness
        red = min(red * scale, 1.0)
        green = min(green * scale, 1.0)
        blue = min(blue * scale, 1.0)
        
        return Color(red: Double(red), green: Double(green), blue: Double(blue), opacity: Double(alpha))
    }
}
