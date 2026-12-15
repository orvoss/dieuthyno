#!/usr/bin/env swift
import AppKit
import Foundation

guard CommandLine.arguments.count >= 2 else {
    fputs("Usage: generate-icon.swift <output-icns-path>\n", stderr)
    exit(1)
}

let outputPath = CommandLine.arguments[1]
let outputURL = URL(fileURLWithPath: outputPath)
let tempDir = FileManager.default.temporaryDirectory
    .appendingPathComponent("dieuthyno-icon-\(UUID().uuidString)", isDirectory: true)
let iconsetURL = tempDir.appendingPathComponent("AppIcon.iconset", isDirectory: true)

try FileManager.default.createDirectory(at: iconsetURL, withIntermediateDirectories: true)
defer {
    try? FileManager.default.removeItem(at: tempDir)
}

func renderIcon(pixelSize: Int) -> Data? {
    let size = CGFloat(pixelSize)
    guard let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: pixelSize,
        pixelsHigh: pixelSize,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    ) else {
        return nil
    }
    rep.size = NSSize(width: size, height: size)

    NSGraphicsContext.saveGraphicsState()
    guard let context = NSGraphicsContext(bitmapImageRep: rep) else {
        return nil
    }
    NSGraphicsContext.current = context
    let cg = context.cgContext
    cg.setAllowsAntialiasing(true)
    cg.setShouldAntialias(true)

    let inset = size * 0.08
    let cardRect = CGRect(x: inset, y: inset, width: size - inset * 2, height: size - inset * 2)
    let cornerRadius = cardRect.width * 0.225
    let cardPath = CGPath(
        roundedRect: cardRect,
        cornerWidth: cornerRadius,
        cornerHeight: cornerRadius,
        transform: nil
    )

    // Subtle outer shadow
    cg.saveGState()
    cg.setShadow(
        offset: CGSize(width: 0, height: -size * 0.02),
        blur: size * 0.045,
        color: NSColor(calibratedWhite: 0.0, alpha: 0.35).cgColor
    )
    cg.addPath(cardPath)
    cg.setFillColor(NSColor(calibratedRed: 0.11, green: 0.13, blue: 0.19, alpha: 1.0).cgColor)
    cg.fillPath()
    cg.restoreGState()

    // Background gradient fill clipped to rounded squircle
    cg.saveGState()
    cg.addPath(cardPath)
    cg.clip()

    let colorSpace = CGColorSpaceCreateDeviceRGB()
    let locations: [CGFloat] = [0.0, 1.0]
    let bgColors = [
        NSColor(calibratedRed: 0.16, green: 0.19, blue: 0.29, alpha: 1.0).cgColor,
        NSColor(calibratedRed: 0.08, green: 0.09, blue: 0.14, alpha: 1.0).cgColor
    ] as CFArray
    if let gradient = CGGradient(colorsSpace: colorSpace, colors: bgColors, locations: locations) {
        cg.drawLinearGradient(
            gradient,
            start: CGPoint(x: cardRect.midX, y: cardRect.maxY),
            end: CGPoint(x: cardRect.midX, y: cardRect.minY),
            options: []
        )
    }
    cg.restoreGState()

    // Subtle top rim highlight
    cg.saveGState()
    cg.addPath(cardPath)
    cg.setStrokeColor(NSColor(calibratedWhite: 1.0, alpha: 0.16).cgColor)
    cg.setLineWidth(max(1.0, size * 0.012))
    cg.strokePath()
    cg.restoreGState()

    // 2x2 modular hub grid tiles (one accent-highlighted utility tile + three crisp glass tiles)
    let gridMargin = cardRect.width * 0.22
    let gridGap = cardRect.width * 0.08
    let tileSize = (cardRect.width - gridMargin * 2 - gridGap) / 2.0
    let tileCorner = tileSize * 0.28

    let origins: [(CGPoint, Bool)] = [
        (CGPoint(x: cardRect.minX + gridMargin, y: cardRect.minY + gridMargin + tileSize + gridGap), true),
        (CGPoint(x: cardRect.minX + gridMargin + tileSize + gridGap, y: cardRect.minY + gridMargin + tileSize + gridGap), false),
        (CGPoint(x: cardRect.minX + gridMargin, y: cardRect.minY + gridMargin), false),
        (CGPoint(x: cardRect.minX + gridMargin + tileSize + gridGap, y: cardRect.minY + gridMargin), false)
    ]

    for (origin, isAccent) in origins {
        let tileRect = CGRect(origin: origin, size: CGSize(width: tileSize, height: tileSize))
        let tilePath = CGPath(
            roundedRect: tileRect,
            cornerWidth: tileCorner,
            cornerHeight: tileCorner,
            transform: nil
        )

        cg.saveGState()
        cg.addPath(tilePath)
        cg.clip()

        let tileColors: [CGColor]
        if isAccent {
            tileColors = [
                NSColor(calibratedRed: 0.36, green: 0.64, blue: 1.0, alpha: 1.0).cgColor,
                NSColor(calibratedRed: 0.22, green: 0.44, blue: 0.96, alpha: 1.0).cgColor
            ]
        } else {
            tileColors = [
                NSColor(calibratedWhite: 1.0, alpha: 0.92).cgColor,
                NSColor(calibratedWhite: 0.84, alpha: 0.84).cgColor
            ]
        }

        if let tileGradient = CGGradient(colorsSpace: colorSpace, colors: tileColors as CFArray, locations: locations) {
            cg.drawLinearGradient(
                tileGradient,
                start: CGPoint(x: tileRect.midX, y: tileRect.maxY),
                end: CGPoint(x: tileRect.midX, y: tileRect.minY),
                options: []
            )
        }
        cg.restoreGState()
    }

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])
}

let iconSpecs: [(name: String, pixels: Int)] = [
    ("icon_16x16.png", 16),
    ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32),
    ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128),
    ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256),
    ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512),
    ("icon_512x512@2x.png", 1024)
]

for spec in iconSpecs {
    guard let pngData = renderIcon(pixelSize: spec.pixels) else {
        fputs("Failed to render \(spec.name)\n", stderr)
        exit(1)
    }
    try pngData.write(to: iconsetURL.appendingPathComponent(spec.name))
}

let parentDir = outputURL.deletingLastPathComponent()
try FileManager.default.createDirectory(at: parentDir, withIntermediateDirectories: true)

let process = Process()
process.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
process.arguments = ["-c", "icns", iconsetURL.path, "-o", outputURL.path]
try process.run()
process.waitUntilExit()

guard process.terminationStatus == 0 else {
    fputs("iconutil failed with status \(process.terminationStatus)\n", stderr)
    exit(process.terminationStatus)
}
