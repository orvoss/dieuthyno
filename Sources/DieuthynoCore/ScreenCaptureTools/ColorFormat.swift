import Foundation

/// Output format used when copying a picked color to the clipboard.
public enum ColorOutputFormat: String, CaseIterable, Identifiable, Codable, Sendable {
    case hex
    case hexLowercase
    case rgb
    case hsl
    case swiftUI
    case css

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .hex:
            return "HEX (Uppercase)"
        case .hexLowercase:
            return "HEX (Lowercase)"
        case .rgb:
            return "RGB"
        case .hsl:
            return "HSL"
        case .swiftUI:
            return "SwiftUI Color"
        case .css:
            return "CSS"
        }
    }

    public var shortLabel: String {
        switch self {
        case .hex:
            return "HEX"
        case .hexLowercase:
            return "hex"
        case .rgb:
            return "RGB"
        case .hsl:
            return "HSL"
        case .swiftUI:
            return "SwiftUI"
        case .css:
            return "CSS"
        }
    }
}

/// An sRGB color sampled from the screen.
public struct PickedColor: Identifiable, Equatable, Codable, Sendable {
    private static let posixLocale = Locale(identifier: "en_US_POSIX")
    private static let opaqueAlphaThreshold = 0.995

    public let id: UUID
    public let red: Double
    public let green: Double
    public let blue: Double
    public let alpha: Double
    public let pickedAt: Date

    public init(
        id: UUID = UUID(),
        red: Double,
        green: Double,
        blue: Double,
        alpha: Double = 1.0,
        pickedAt: Date = Date()
    ) {
        self.id = id
        self.red = Self.clampUnit(red)
        self.green = Self.clampUnit(green)
        self.blue = Self.clampUnit(blue)
        self.alpha = Self.clampUnit(alpha)
        self.pickedAt = pickedAt
    }

    public init(
        id: UUID = UUID(),
        red8: Int,
        green8: Int,
        blue8: Int,
        alpha: Double = 1.0,
        pickedAt: Date = Date()
    ) {
        let clampedR = min(max(red8, 0), 255)
        let clampedG = min(max(green8, 0), 255)
        let clampedB = min(max(blue8, 0), 255)
        self.init(
            id: id,
            red: Double(clampedR) / 255.0,
            green: Double(clampedG) / 255.0,
            blue: Double(clampedB) / 255.0,
            alpha: alpha,
            pickedAt: pickedAt
        )
    }

    /// Standard sample color (`#1A2B3C`) used for format previews in settings.
    public static let previewSample = PickedColor(
        id: UUID(uuidString: "00000000-0000-0000-0000-000000001A2B") ?? UUID(),
        red8: 0x1A,
        green8: 0x2B,
        blue8: 0x3C,
        alpha: 1.0,
        pickedAt: Date(timeIntervalSince1970: 0)
    )

    public var red8: Int {
        Int((red * 255.0).rounded())
    }

    public var green8: Int {
        Int((green * 255.0).rounded())
    }

    public var blue8: Int {
        Int((blue * 255.0).rounded())
    }

    /// True when the color's perceptual luminance is dark (useful for contrast overlays).
    public var isDark: Bool {
        (0.2126 * red + 0.7152 * green + 0.0722 * blue) < 0.5
    }

    /// Compares two colors by their rounded 8-bit sRGB channels.
    public func matchesRGB8(_ other: PickedColor) -> Bool {
        red8 == other.red8 && green8 == other.green8 && blue8 == other.blue8
    }

    public func hexString(uppercase: Bool = true) -> String {
        let format = uppercase ? "#%02X%02X%02X" : "#%02x%02x%02x"
        return String(format: format, locale: Self.posixLocale, red8, green8, blue8)
    }

    public func rgbString() -> String {
        if alpha < Self.opaqueAlphaThreshold {
            let alphaText = String(format: "%.2f", locale: Self.posixLocale, alpha)
            return "rgba(\(red8), \(green8), \(blue8), \(alphaText))"
        }
        return "rgb(\(red8), \(green8), \(blue8))"
    }

    public func hslComponents() -> (h: Int, s: Int, l: Int) {
        let maxChannel = max(red, max(green, blue))
        let minChannel = min(red, min(green, blue))
        let delta = maxChannel - minChannel
        let lightness = (maxChannel + minChannel) / 2.0

        let hueDegrees: Double
        let saturation: Double

        if delta < 1e-9 {
            hueDegrees = 0.0
            saturation = 0.0
        } else {
            let denominator = 1.0 - abs(2.0 * lightness - 1.0)
            saturation = denominator > 1e-9 ? min(max(delta / denominator, 0.0), 1.0) : 0.0

            let rawHue: Double
            if maxChannel == red {
                rawHue = ((green - blue) / delta).truncatingRemainder(dividingBy: 6.0)
            } else if maxChannel == green {
                rawHue = ((blue - red) / delta) + 2.0
            } else {
                rawHue = ((red - green) / delta) + 4.0
            }

            var scaled = rawHue * 60.0
            if scaled < 0 {
                scaled += 360.0
            }
            hueDegrees = scaled
        }

        let roundedHue = Int(hueDegrees.rounded()) % 360
        let normalizedHue = roundedHue < 0 ? roundedHue + 360 : roundedHue
        let roundedSaturation = min(max(Int((saturation * 100.0).rounded()), 0), 100)
        let roundedLightness = min(max(Int((lightness * 100.0).rounded()), 0), 100)
        return (h: normalizedHue, s: roundedSaturation, l: roundedLightness)
    }

    public func hslString() -> String {
        let components = hslComponents()
        if alpha < Self.opaqueAlphaThreshold {
            let alphaText = String(format: "%.2f", locale: Self.posixLocale, alpha)
            return "hsla(\(components.h), \(components.s)%, \(components.l)%, \(alphaText))"
        }
        return "hsl(\(components.h), \(components.s)%, \(components.l)%)"
    }

    public func swiftUIString() -> String {
        let rText = String(format: "%.3f", locale: Self.posixLocale, red)
        let gText = String(format: "%.3f", locale: Self.posixLocale, green)
        let bText = String(format: "%.3f", locale: Self.posixLocale, blue)
        if alpha < Self.opaqueAlphaThreshold {
            let aText = String(format: "%.2f", locale: Self.posixLocale, alpha)
            return "Color(red: \(rText), green: \(gText), blue: \(bText), opacity: \(aText))"
        }
        return "Color(red: \(rText), green: \(gText), blue: \(bText))"
    }

    public func cssString() -> String {
        if alpha < Self.opaqueAlphaThreshold {
            let alphaText = String(format: "%.2f", locale: Self.posixLocale, alpha)
            return "rgb(\(red8) \(green8) \(blue8) / \(alphaText))"
        }
        return "rgb(\(red8) \(green8) \(blue8))"
    }

    public func formatted(as format: ColorOutputFormat) -> String {
        switch format {
        case .hex:
            return hexString(uppercase: true)
        case .hexLowercase:
            return hexString(uppercase: false)
        case .rgb:
            return rgbString()
        case .hsl:
            return hslString()
        case .swiftUI:
            return swiftUIString()
        case .css:
            return cssString()
        }
    }

    private static func clampUnit(_ value: Double) -> Double {
        guard value.isFinite else { return 0.0 }
        return min(max(value, 0.0), 1.0)
    }
}

/// Bounded MRU store for recently sampled colors, deduplicating by rounded 8-bit sRGB value.
public struct ColorHistoryStore: Equatable, Codable, Sendable {
    public private(set) var colors: [PickedColor]
    public var maxCount: Int {
        didSet {
            let clamped = max(1, maxCount)
            if maxCount != clamped {
                maxCount = clamped
            }
            trimToCapacity()
        }
    }

    public init(colors: [PickedColor] = [], maxCount: Int = 10) {
        let clampedMax = max(1, maxCount)
        self.maxCount = clampedMax
        self.colors = Self.deduplicateAndTrim(colors, maxCount: clampedMax)
    }

    public var isEmpty: Bool { colors.isEmpty }
    public var count: Int { colors.count }
    public var latest: PickedColor? { colors.first }

    /// Inserts `color` at the front, removing any older entry with identical rounded 8-bit RGB channels.
    public mutating func record(_ color: PickedColor) {
        colors.removeAll { $0.matchesRGB8(color) }
        colors.insert(color, at: 0)
        trimToCapacity()
    }

    public mutating func remove(id: UUID) {
        colors.removeAll { $0.id == id }
    }

    public mutating func clear() {
        colors.removeAll()
    }

    private mutating func trimToCapacity() {
        if colors.count > maxCount {
            colors.removeSubrange(maxCount...)
        }
    }

    private static func deduplicateAndTrim(_ input: [PickedColor], maxCount: Int) -> [PickedColor] {
        var result: [PickedColor] = []
        result.reserveCapacity(min(input.count, maxCount))
        for color in input {
            if !result.contains(where: { $0.matchesRGB8(color) }) {
                result.append(color)
                if result.count == maxCount {
                    break
                }
            }
        }
        return result
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let decodedMax = max(1, try container.decodeIfPresent(Int.self, forKey: .maxCount) ?? 10)
        let decodedColors = try container.decodeIfPresent([PickedColor].self, forKey: .colors) ?? []
        self.maxCount = decodedMax
        self.colors = Self.deduplicateAndTrim(decodedColors, maxCount: decodedMax)
    }
}
