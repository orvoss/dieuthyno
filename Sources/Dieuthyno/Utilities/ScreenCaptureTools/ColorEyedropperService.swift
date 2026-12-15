import AppKit
import Foundation
import DieuthynoCore

/// Samples any pixel on screen using macOS's native `NSColorSampler` (requires zero permissions).
@MainActor
public final class ColorEyedropperService {
    private var activeSampler: NSColorSampler?
    private var sessionID: UInt64 = 0

    public init() {}

    /// Invalidates any in-flight `NSColorSampler` completion so late clicks are ignored.
    public func cancel() {
        sessionID &+= 1
        activeSampler = nil
    }

    /// Presents the system loupe eyedropper and returns the picked sRGB color, or `nil` if cancelled.
    public func pickColor(completion: @escaping @MainActor (PickedColor?) -> Void) {
        sessionID &+= 1
        let capturedSession = sessionID
        let sampler = NSColorSampler()
        activeSampler = sampler

        sampler.show { [weak self] selectedColor in
            Task { @MainActor [weak self] in
                guard let self, self.sessionID == capturedSession else { return }
                self.activeSampler = nil
                guard let selectedColor else {
                    completion(nil)
                    return
                }
                let picked = Self.pickedColor(from: selectedColor)
                completion(picked)
            }
        }
    }

    /// Safely converts an `NSColor` into a normalized sRGB `PickedColor`.
    public static func pickedColor(from color: NSColor, pickedAt: Date = Date()) -> PickedColor? {
        guard let rgbColor = color.usingColorSpace(.sRGB)
                ?? color.usingColorSpace(.extendedSRGB)
                ?? color.usingColorSpace(.deviceRGB)
        else {
            return nil
        }

        var red: CGFloat = 0
        var green: CGFloat = 0
        var blue: CGFloat = 0
        var alpha: CGFloat = 1
        rgbColor.getRed(&red, green: &green, blue: &blue, alpha: &alpha)

        return PickedColor(
            red: Double(red),
            green: Double(green),
            blue: Double(blue),
            alpha: Double(alpha),
            pickedAt: pickedAt
        )
    }
}
