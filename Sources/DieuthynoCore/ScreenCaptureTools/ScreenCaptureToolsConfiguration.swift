import Foundation

/// Persisted user preferences for the OCR & Color Picker utility.
public struct ScreenCaptureToolsConfiguration: Codable, Equatable, Sendable {
    public static let minColorHistoryCount = 3
    public static let maxColorHistoryCount = 24
    public static let defaultMaxColorHistoryCount = 10

    public var isEnabled: Bool
    public var ocrShortcut: GlobalHotkey?
    public var colorPickerShortcut: GlobalHotkey?
    public var colorOutputFormat: ColorOutputFormat
    public var ocrLineBreakMode: OCRLineBreakMode
    public var ocrUsesLanguageCorrection: Bool
    public var ocrTrimWhitespace: Bool
    public var ocrNormalizeSpaces: Bool
    public var showConfirmationToast: Bool
    public var maxColorHistoryCount: Int {
        didSet {
            let clamped = Self.clampColorHistoryCount(maxColorHistoryCount)
            if maxColorHistoryCount != clamped {
                maxColorHistoryCount = clamped
            }
        }
    }

    public init(
        isEnabled: Bool = true,
        ocrShortcut: GlobalHotkey? = nil,
        colorPickerShortcut: GlobalHotkey? = nil,
        colorOutputFormat: ColorOutputFormat = .hex,
        ocrLineBreakMode: OCRLineBreakMode = .preserveLines,
        ocrUsesLanguageCorrection: Bool = true,
        ocrTrimWhitespace: Bool = true,
        ocrNormalizeSpaces: Bool = false,
        showConfirmationToast: Bool = true,
        maxColorHistoryCount: Int = defaultMaxColorHistoryCount
    ) {
        self.isEnabled = isEnabled
        self.ocrShortcut = ocrShortcut
        self.colorPickerShortcut = colorPickerShortcut
        self.colorOutputFormat = colorOutputFormat
        self.ocrLineBreakMode = ocrLineBreakMode
        self.ocrUsesLanguageCorrection = ocrUsesLanguageCorrection
        self.ocrTrimWhitespace = ocrTrimWhitespace
        self.ocrNormalizeSpaces = ocrNormalizeSpaces
        self.showConfirmationToast = showConfirmationToast
        self.maxColorHistoryCount = Self.clampColorHistoryCount(maxColorHistoryCount)
    }

    public static func clampColorHistoryCount(_ count: Int) -> Int {
        min(max(count, minColorHistoryCount), maxColorHistoryCount)
    }

    /// `true` when both OCR and Color Picker are assigned the exact same non-nil shortcut.
    public var hasDuplicateShortcuts: Bool {
        guard let ocrShortcut, let colorPickerShortcut else {
            return false
        }
        return ocrShortcut == colorPickerShortcut
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.isEnabled = try container.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
        self.ocrShortcut = try container.decodeIfPresent(GlobalHotkey.self, forKey: .ocrShortcut)
        self.colorPickerShortcut = try container.decodeIfPresent(GlobalHotkey.self, forKey: .colorPickerShortcut)
        self.colorOutputFormat = try container.decodeIfPresent(ColorOutputFormat.self, forKey: .colorOutputFormat) ?? .hex
        self.ocrLineBreakMode = try container.decodeIfPresent(OCRLineBreakMode.self, forKey: .ocrLineBreakMode) ?? .preserveLines
        self.ocrUsesLanguageCorrection = try container.decodeIfPresent(Bool.self, forKey: .ocrUsesLanguageCorrection) ?? true
        self.ocrTrimWhitespace = try container.decodeIfPresent(Bool.self, forKey: .ocrTrimWhitespace) ?? true
        self.ocrNormalizeSpaces = try container.decodeIfPresent(Bool.self, forKey: .ocrNormalizeSpaces) ?? false
        self.showConfirmationToast = try container.decodeIfPresent(Bool.self, forKey: .showConfirmationToast) ?? true
        let rawCount = try container.decodeIfPresent(Int.self, forKey: .maxColorHistoryCount) ?? Self.defaultMaxColorHistoryCount
        self.maxColorHistoryCount = Self.clampColorHistoryCount(rawCount)
    }
}
