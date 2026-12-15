import XCTest
@testable import DieuthynoCore

final class ScreenCaptureToolsTests: XCTestCase {
    // MARK: - PickedColor Conversions

    func testPickedColorFormattingForSampleColor() {
        let color = PickedColor(red8: 0x1A, green8: 0x2B, blue8: 0x3C)

        XCTAssertEqual(color.red8, 26)
        XCTAssertEqual(color.green8, 43)
        XCTAssertEqual(color.blue8, 60)

        XCTAssertEqual(color.hexString(uppercase: true), "#1A2B3C")
        XCTAssertEqual(color.hexString(uppercase: false), "#1a2b3c")
        XCTAssertEqual(color.rgbString(), "rgb(26, 43, 60)")
        XCTAssertEqual(color.hslString(), "hsl(210, 40%, 17%)")
        XCTAssertEqual(color.swiftUIString(), "Color(red: 0.102, green: 0.169, blue: 0.235)")
        XCTAssertEqual(color.cssString(), "rgb(26 43 60)")

        XCTAssertEqual(color.formatted(as: .hex), "#1A2B3C")
        XCTAssertEqual(color.formatted(as: .hexLowercase), "#1a2b3c")
        XCTAssertEqual(color.formatted(as: .rgb), "rgb(26, 43, 60)")
        XCTAssertEqual(color.formatted(as: .hsl), "hsl(210, 40%, 17%)")
        XCTAssertEqual(color.formatted(as: .swiftUI), "Color(red: 0.102, green: 0.169, blue: 0.235)")
        XCTAssertEqual(color.formatted(as: .css), "rgb(26 43 60)")
    }

    func testPickedColorTranslucentFormatting() {
        let color = PickedColor(red8: 26, green8: 43, blue8: 60, alpha: 0.5)

        XCTAssertEqual(color.formatted(as: .hex), "#1A2B3C")
        XCTAssertEqual(color.formatted(as: .css), "rgb(26 43 60 / 0.50)")
        XCTAssertEqual(color.formatted(as: .rgb), "rgba(26, 43, 60, 0.50)")
        XCTAssertEqual(color.formatted(as: .hsl), "hsla(210, 40%, 17%, 0.50)")
        XCTAssertEqual(
            color.formatted(as: .swiftUI),
            "Color(red: 0.102, green: 0.169, blue: 0.235, opacity: 0.50)"
        )
    }

    func testPickedColorHSLPrimariesSecondariesGraysAndMidtones() {
        let red = PickedColor(red: 1, green: 0, blue: 0).hslComponents()
        XCTAssertEqual(red.h, 0)
        XCTAssertEqual(red.s, 100)
        XCTAssertEqual(red.l, 50)

        let green = PickedColor(red: 0, green: 1, blue: 0).hslComponents()
        XCTAssertEqual(green.h, 120)
        XCTAssertEqual(green.s, 100)
        XCTAssertEqual(green.l, 50)

        let blue = PickedColor(red: 0, green: 0, blue: 1).hslComponents()
        XCTAssertEqual(blue.h, 240)
        XCTAssertEqual(blue.s, 100)
        XCTAssertEqual(blue.l, 50)

        let yellow = PickedColor(red: 1, green: 1, blue: 0).hslComponents()
        XCTAssertEqual(yellow.h, 60)
        XCTAssertEqual(yellow.s, 100)
        XCTAssertEqual(yellow.l, 50)

        let cyan = PickedColor(red: 0, green: 1, blue: 1).hslComponents()
        XCTAssertEqual(cyan.h, 180)
        XCTAssertEqual(cyan.s, 100)
        XCTAssertEqual(cyan.l, 50)

        let magenta = PickedColor(red: 1, green: 0, blue: 1).hslComponents()
        XCTAssertEqual(magenta.h, 300)
        XCTAssertEqual(magenta.s, 100)
        XCTAssertEqual(magenta.l, 50)

        let rose = PickedColor(red: 1, green: 0, blue: 0.5).hslComponents()
        XCTAssertEqual(rose.h, 330)
        XCTAssertEqual(rose.s, 100)
        XCTAssertEqual(rose.l, 50)

        let black = PickedColor(red: 0, green: 0, blue: 0).hslComponents()
        XCTAssertEqual(black.h, 0)
        XCTAssertEqual(black.s, 0)
        XCTAssertEqual(black.l, 0)

        let midGray = PickedColor(red: 0.5, green: 0.5, blue: 0.5).hslComponents()
        XCTAssertEqual(midGray.h, 0)
        XCTAssertEqual(midGray.s, 0)
        XCTAssertEqual(midGray.l, 50)

        let white = PickedColor(red: 1, green: 1, blue: 1).hslComponents()
        XCTAssertEqual(white.h, 0)
        XCTAssertEqual(white.s, 0)
        XCTAssertEqual(white.l, 100)

        let orange = PickedColor(red8: 255, green8: 128, blue8: 0).hslComponents()
        XCTAssertEqual(orange.h, 30)
        XCTAssertEqual(orange.s, 100)
        XCTAssertEqual(orange.l, 50)
    }

    func testPickedColorClampsOutOfRangeChannels() {
        let clamped = PickedColor(red: -0.4, green: 1.7, blue: 0.5, alpha: 2.5)
        XCTAssertEqual(clamped.red, 0.0)
        XCTAssertEqual(clamped.green, 1.0)
        XCTAssertEqual(clamped.blue, 0.5)
        XCTAssertEqual(clamped.alpha, 1.0)
        XCTAssertEqual(clamped.hexString(uppercase: true), "#00FF80")
        XCTAssertTrue(PickedColor(red: 0.1, green: 0.1, blue: 0.1).isDark)
        XCTAssertFalse(PickedColor(red: 0.9, green: 0.9, blue: 0.9).isDark)
    }

    // MARK: - ColorHistoryStore

    func testColorHistoryStoreDeduplicatesPromotesAndCaps() throws {
        var store = ColorHistoryStore(maxCount: 3)

        let first = PickedColor(red8: 0x1A, green8: 0x2B, blue8: 0x3C)
        let second = PickedColor(red8: 0xFF, green8: 0x00, blue8: 0x00)
        let third = PickedColor(red8: 0x00, green8: 0xFF, blue8: 0x00)

        store.record(first)
        store.record(second)
        store.record(third)
        XCTAssertEqual(store.colors.map { $0.hexString() }, ["#00FF00", "#FF0000", "#1A2B3C"])

        // Nearly identical floating-point value that rounds to the same 8-bit RGB promotes to front.
        let duplicateOfFirst = PickedColor(
            red: 26.2 / 255.0,
            green: 42.8 / 255.0,
            blue: 60.1 / 255.0
        )
        store.record(duplicateOfFirst)
        XCTAssertEqual(store.count, 3)
        XCTAssertEqual(store.colors.first?.id, duplicateOfFirst.id)
        XCTAssertEqual(store.colors.map { $0.hexString() }, ["#1A2B3C", "#00FF00", "#FF0000"])

        // Recording a fourth distinct color drops the oldest entry.
        let fourth = PickedColor(red8: 0x00, green8: 0x00, blue8: 0xFF)
        store.record(fourth)
        XCTAssertEqual(store.count, 3)
        XCTAssertEqual(store.colors.map { $0.hexString() }, ["#0000FF", "#1A2B3C", "#00FF00"])

        // Shrinking maxCount trims oldest entries.
        store.maxCount = 2
        XCTAssertEqual(store.count, 2)
        XCTAssertEqual(store.colors.map { $0.hexString() }, ["#0000FF", "#1A2B3C"])

        // Codable round-trip preserves order and maxCount.
        let data = try JSONEncoder().encode(store)
        let decoded = try JSONDecoder().decode(ColorHistoryStore.self, from: data)
        XCTAssertEqual(decoded, store)

        store.remove(id: fourth.id)
        XCTAssertEqual(store.colors.map { $0.hexString() }, ["#1A2B3C"])

        store.clear()
        XCTAssertTrue(store.isEmpty)
    }

    // MARK: - OCRTextPostProcessor

    func testOCRPostProcessorPreserveLines() {
        let lines = [
            "   First   line  ",
            "   ",
            "",
            "\tSecond\t\tline  ",
            "Third line"
        ]

        let trimmed = OCRTextPostProcessor.process(
            lines: lines,
            mode: .preserveLines,
            trimWhitespace: true,
            normalizeSpaces: false
        )
        XCTAssertEqual(trimmed, "First   line\nSecond\t\tline\nThird line")

        let normalized = OCRTextPostProcessor.process(
            lines: lines,
            mode: .preserveLines,
            trimWhitespace: true,
            normalizeSpaces: true
        )
        XCTAssertEqual(normalized, "First line\nSecond line\nThird line")

        let untrimmed = OCRTextPostProcessor.process(
            lines: ["  indented  ", "   ", "  next"],
            mode: .preserveLines,
            trimWhitespace: false,
            normalizeSpaces: false
        )
        XCTAssertEqual(untrimmed, "  indented  \n  next")
    }

    func testOCRPostProcessorJoinParagraphsAndDehyphenation() {
        let lines = [
            "  ",
            "This is a docu-",
            "mentation sample with",
            "extra   spaces.",
            "",
            "   ",
            "Second para-",
            "graph keeps foo -",
            "bar dashes and double--",
            "hyphens intact.",
            ""
        ]

        let joined = OCRTextPostProcessor.process(
            lines: lines,
            mode: .joinParagraphs,
            trimWhitespace: true,
            normalizeSpaces: true
        )

        XCTAssertEqual(
            joined,
            "This is a documentation sample with extra spaces.\n\nSecond paragraph keeps foo - bar dashes and double-- hyphens intact."
        )
    }

    func testOCRPostProcessorSingleLineAndSoftHyphen() {
        let lines = [
            "  Hello\u{00AD}",
            "world",
            "",
            "from   macOS",
            "Vision\r\nOCR  "
        ]

        let single = OCRTextPostProcessor.process(
            lines: lines,
            mode: .singleLine,
            trimWhitespace: true,
            normalizeSpaces: true
        )
        XCTAssertEqual(single, "Helloworld from macOS Vision OCR")
    }

    func testOCRPostProcessorEmptyAndWhitespaceOnlyInputs() {
        XCTAssertEqual(
            OCRTextPostProcessor.process(lines: [], mode: .preserveLines),
            ""
        )
        XCTAssertEqual(
            OCRTextPostProcessor.process(lines: ["", "   ", "\t\n"], mode: .joinParagraphs),
            ""
        )
        XCTAssertEqual(
            OCRTextPostProcessor.process(lines: ["   ", "\t"], mode: .singleLine),
            ""
        )
    }

    // MARK: - ScreenCaptureToolsConfiguration

    func testConfigurationDefaultsClampingAndCodableRoundTrip() throws {
        let defaults = ScreenCaptureToolsConfiguration()
        XCTAssertTrue(defaults.isEnabled)
        XCTAssertNil(defaults.ocrShortcut)
        XCTAssertNil(defaults.colorPickerShortcut)
        XCTAssertEqual(defaults.colorOutputFormat, .hex)
        XCTAssertEqual(defaults.ocrLineBreakMode, .preserveLines)
        XCTAssertTrue(defaults.ocrUsesLanguageCorrection)
        XCTAssertTrue(defaults.ocrTrimWhitespace)
        XCTAssertFalse(defaults.ocrNormalizeSpaces)
        XCTAssertTrue(defaults.showConfirmationToast)
        XCTAssertEqual(defaults.maxColorHistoryCount, 10)

        var custom = ScreenCaptureToolsConfiguration(
            isEnabled: false,
            ocrShortcut: GlobalHotkey(keyCode: 31, modifiers: [.command, .shift]),
            colorPickerShortcut: GlobalHotkey(keyCode: 8, modifiers: [.control, .option]),
            colorOutputFormat: .swiftUI,
            ocrLineBreakMode: .joinParagraphs,
            ocrUsesLanguageCorrection: false,
            ocrTrimWhitespace: false,
            ocrNormalizeSpaces: true,
            showConfirmationToast: false,
            maxColorHistoryCount: 99
        )
        XCTAssertEqual(custom.maxColorHistoryCount, ScreenCaptureToolsConfiguration.maxColorHistoryCount)

        custom.maxColorHistoryCount = 1
        XCTAssertEqual(custom.maxColorHistoryCount, ScreenCaptureToolsConfiguration.minColorHistoryCount)

        custom.maxColorHistoryCount = 14
        XCTAssertEqual(custom.maxColorHistoryCount, 14)

        let data = try JSONEncoder().encode(custom)
        let decoded = try JSONDecoder().decode(ScreenCaptureToolsConfiguration.self, from: data)
        XCTAssertEqual(decoded, custom)

        // Partial JSON with out-of-range value clamps and fills missing fields with defaults.
        let partialJSON = Data(#"{"maxColorHistoryCount": 0, "colorOutputFormat": "css"}"#.utf8)
        let partialDecoded = try JSONDecoder().decode(ScreenCaptureToolsConfiguration.self, from: partialJSON)
        XCTAssertTrue(partialDecoded.isEnabled)
        XCTAssertEqual(partialDecoded.colorOutputFormat, .css)
        XCTAssertEqual(partialDecoded.maxColorHistoryCount, ScreenCaptureToolsConfiguration.minColorHistoryCount)
        XCTAssertEqual(partialDecoded.ocrLineBreakMode, .preserveLines)
    }

    func testConfigurationDetectsDuplicateShortcuts() {
        let shortcutA = GlobalHotkey(keyCode: 31, modifiers: [.command, .shift])
        let shortcutB = GlobalHotkey(keyCode: 8, modifiers: [.command, .shift])

        XCTAssertFalse(ScreenCaptureToolsConfiguration(ocrShortcut: nil, colorPickerShortcut: nil).hasDuplicateShortcuts)
        XCTAssertFalse(ScreenCaptureToolsConfiguration(ocrShortcut: shortcutA, colorPickerShortcut: nil).hasDuplicateShortcuts)
        XCTAssertFalse(ScreenCaptureToolsConfiguration(ocrShortcut: shortcutA, colorPickerShortcut: shortcutB).hasDuplicateShortcuts)
        XCTAssertTrue(ScreenCaptureToolsConfiguration(ocrShortcut: shortcutA, colorPickerShortcut: shortcutA).hasDuplicateShortcuts)
    }
}
