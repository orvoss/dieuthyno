import Foundation

// MARK: - Store

public enum QuickNoteStoreError: LocalizedError, Equatable {
    case notUTF8

    public var errorDescription: String? {
        "This file isn't UTF-8 text, so editing it here would damage it."
    }
}

/// Plain-text, atomically written persistence for the quick note.
public struct QuickNoteStore: Equatable, Sendable {
    public static let defaultFileName = "quick-note.md"
    public static let defaultDirectoryName = "dieuthyno"

    public let fileURL: URL

    public init(fileURL: URL) {
        self.fileURL = fileURL
    }

    /// `~/Library/Application Support/dieuthyno`.
    public static func defaultDirectory() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
                .appendingPathComponent("Library/Application Support", isDirectory: true)
        return base.appendingPathComponent(defaultDirectoryName, isDirectory: true)
    }

    /// Resolves the note file location.
    ///
    /// - An empty (or whitespace-only) `customPath` uses `defaultDirectory/quick-note.md`.
    /// - A leading `~` expands to the home directory.
    /// - A relative path resolves against `defaultDirectory`.
    /// - A path ending in `/`, or pointing at an existing directory, gets `quick-note.md` appended.
    public static func resolveFileURL(customPath: String, defaultDirectory: URL) -> URL {
        let defaultURL = defaultDirectory.appendingPathComponent(defaultFileName, isDirectory: false)
        let trimmed = customPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return defaultURL }

        // Check trailing slash before `expandingTildeInPath`, which strips trailing slashes on macOS.
        let endsWithSlash = trimmed.hasSuffix("/")
        let expanded = (trimmed as NSString).expandingTildeInPath
        let url: URL
        if expanded.hasPrefix("/") {
            url = URL(fileURLWithPath: expanded, isDirectory: endsWithSlash)
        } else {
            url = defaultDirectory.appendingPathComponent(expanded, isDirectory: endsWithSlash)
        }

        var isDirectory: ObjCBool = false
        let existsAsDirectory = FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory)
            && isDirectory.boolValue
        if endsWithSlash || existsAsDirectory {
            return url.appendingPathComponent(defaultFileName, isDirectory: false)
        }
        return url
    }

    public var fileExists: Bool {
        FileManager.default.fileExists(atPath: fileURL.path)
    }

    /// Last time the note file was written, if it exists.
    public func modificationDate() -> Date? {
        let attributes = try? FileManager.default.attributesOfItem(atPath: fileURL.path)
        return attributes?[.modificationDate] as? Date
    }

    /// Writes `text` as UTF-8, replacing the file atomically and creating parent folders as needed.
    public func save(_ text: String) throws {
        let directory = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data(text.utf8).write(to: fileURL, options: .atomic)
    }

    /// Reads the note for editing. Returns `""` when the file does not exist; rethrows all other read errors.
    /// Throws `QuickNoteStoreError.notUTF8` for text that would not survive being saved again.
    public func loadOrThrow() throws -> String {
        let data = try readData()
        let text = String(decoding: data, as: UTF8.self)
        guard Data(text.utf8) == data else { throw QuickNoteStoreError.notUTF8 }
        return text
    }

    /// Reads the note for display only. A missing or unreadable file yields an empty string, and invalid
    /// UTF-8 is replaced, so never save the result back.
    public func load() -> String {
        guard let data = try? readData() else { return "" }
        return String(decoding: data, as: UTF8.self)
    }

    private func readData() throws -> Data {
        do {
            return try Data(contentsOf: fileURL)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return Data()
        } catch let error as POSIXError where error.code == .ENOENT {
            return Data()
        } catch let error as NSError
            where (error.domain == NSCocoaErrorDomain && error.code == NSFileReadNoSuchFileError)
                || (error.domain == NSPOSIXErrorDomain && error.code == Int(POSIXErrorCode.ENOENT.rawValue))
        {
            return Data()
        }
    }
}

// MARK: - Stats

/// Lightweight text statistics for the note header and popover preview.
public struct QuickNoteStats: Equatable, Sendable {
    public static let empty = QuickNoteStats(text: "")

    public let characterCount: Int
    public let wordCount: Int
    public let lineCount: Int
    public let preview: String

    public init(text: String, previewLines: Int = 3, previewCharacters: Int = 200) {
        var characters = 0
        var words = 0
        var inWord = false
        var newlines = 0
        var lastWasNewline = false

        for character in text {
            characters += 1
            if character.isWhitespace {
                inWord = false
            } else if !inWord {
                words += 1
                inWord = true
            }
            if character.isNewline {
                newlines += 1
                lastWasNewline = true
            } else {
                lastWasNewline = false
            }
        }

        self.characterCount = characters
        self.wordCount = words
        self.lineCount = characters == 0 ? 0 : (lastWasNewline ? newlines : newlines + 1)
        self.preview = Self.makePreview(of: text, maxLines: previewLines, maxCharacters: previewCharacters)
    }

    public var isEmpty: Bool { characterCount == 0 }

    /// `"1 word"`, `"12 words"`.
    public var wordCountLabel: String {
        wordCount == 1 ? "1 word" : "\(wordCount) words"
    }

    /// `"1 character"`, `"80 characters"`.
    public var characterCountLabel: String {
        characterCount == 1 ? "1 character" : "\(characterCount) characters"
    }

    /// Number of lines; a trailing newline does not start a new line, and empty text has none.
    public static func countLines(in text: String) -> Int {
        guard !text.isEmpty else { return 0 }
        var newlines = 0
        var lastWasNewline = false
        for character in text {
            if character.isNewline {
                newlines += 1
                lastWasNewline = true
            } else {
                lastWasNewline = false
            }
        }
        return lastWasNewline ? newlines : newlines + 1
    }

    /// First `maxLines` non-blank lines (trimmed), joined by newlines and cut to `maxCharacters` with an ellipsis.
    public static func makePreview(of text: String, maxLines: Int = 3, maxCharacters: Int = 200) -> String {
        guard maxLines > 0, maxCharacters > 0, !text.isEmpty else { return "" }

        var result = ""
        result.reserveCapacity(Swift.min(maxCharacters, 256))
        var resultCount = 0
        var collectedLines = 0
        var truncated = false

        var index = text.startIndex
        let end = text.endIndex

        while index < end && collectedLines < maxLines && !truncated {
            let lineStart = index
            while index < end && !text[index].isNewline {
                text.formIndex(after: &index)
            }
            let lineEnd = index
            if index < end {
                text.formIndex(after: &index)
            }

            var trimStart = lineStart
            while trimStart < lineEnd && text[trimStart].isWhitespace {
                text.formIndex(after: &trimStart)
            }
            var trimEnd = lineEnd
            while trimEnd > trimStart {
                let prev = text.index(before: trimEnd)
                if text[prev].isWhitespace {
                    trimEnd = prev
                } else {
                    break
                }
            }

            guard trimStart < trimEnd else { continue }

            if collectedLines > 0 {
                if resultCount == maxCharacters {
                    truncated = true
                    break
                }
                result.append("\n")
                resultCount += 1
            }

            var cursor = trimStart
            while cursor < trimEnd {
                if resultCount == maxCharacters {
                    truncated = true
                    break
                }
                result.append(text[cursor])
                resultCount += 1
                text.formIndex(after: &cursor)
            }

            collectedLines += 1
        }

        guard truncated else { return result }
        return result.trimmingCharacters(in: .whitespacesAndNewlines) + "…"
    }
}

// MARK: - Geometry

public struct QuickNotePoint: Equatable, Sendable {
    public var x: Double
    public var y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }
}

/// Plain rectangle in Cocoa screen coordinates (origin at the bottom-left, y grows upward).
public struct QuickNoteRect: Equatable, Sendable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    public var minX: Double { x }
    public var minY: Double { y }
    public var maxX: Double { x + width }
    public var maxY: Double { y + height }
    public var midX: Double { x + width / 2 }
    public var midY: Double { y + height / 2 }

    /// Distance from `point` to this rectangle (`0` when inside or on the edge).
    public func distance(to point: QuickNotePoint) -> Double {
        let dx = Swift.max(minX - point.x, 0, point.x - maxX)
        let dy = Swift.max(minY - point.y, 0, point.y - maxY)
        return (dx * dx + dy * dy).squareRoot()
    }
}

/// Pure frame calculation for the floating note, independent of AppKit.
public enum QuickNoteFrameGeometry {
    /// Gap between the cursor and the panel for `.nearCursor`.
    public static let cursorOffset = 14.0

    /// Index of the screen frame containing (or nearest to) `point`; `nil` for an empty list.
    public static func screenIndex(for point: QuickNotePoint, in screens: [QuickNoteRect]) -> Int? {
        var best: (index: Int, distance: Double)?
        for (index, screen) in screens.enumerated() {
            let distance = screen.distance(to: point)
            if best == nil || distance < best!.distance {
                best = (index, distance)
            }
        }
        return best?.index
    }

    /// Shrinks `width`/`height` so the panel fits inside `bounds`.
    public static func fittedSize(width: Double, height: Double, in bounds: QuickNoteRect) -> (width: Double, height: Double) {
        (Swift.min(width, bounds.width), Swift.min(height, bounds.height))
    }

    /// Moves `rect` the minimum distance needed to sit fully inside `bounds` (shrinking it first if it is larger).
    public static func clamp(_ rect: QuickNoteRect, into bounds: QuickNoteRect) -> QuickNoteRect {
        let size = fittedSize(width: rect.width, height: rect.height, in: bounds)
        let x = Swift.min(Swift.max(rect.x, bounds.minX), bounds.maxX - size.width)
        let y = Swift.min(Swift.max(rect.y, bounds.minY), bounds.maxY - size.height)
        return QuickNoteRect(x: x, y: y, width: size.width, height: size.height)
    }

    public static func centered(width: Double, height: Double, in bounds: QuickNoteRect) -> QuickNoteRect {
        let rect = QuickNoteRect(
            x: bounds.midX - width / 2,
            y: bounds.midY - height / 2,
            width: width,
            height: height
        )
        return clamp(rect, into: bounds)
    }

    /// Places the panel's top-left corner just below and to the right of `cursor`,
    /// flipping to the other side when it would not fit, then clamps into `bounds`.
    public static func nearCursor(
        width: Double,
        height: Double,
        cursor: QuickNotePoint,
        in bounds: QuickNoteRect
    ) -> QuickNoteRect {
        var x = cursor.x + cursorOffset
        var y = cursor.y - cursorOffset - height
        if x + width > bounds.maxX {
            x = cursor.x - cursorOffset - width
        }
        if y < bounds.minY {
            y = cursor.y + cursorOffset
        }
        return clamp(QuickNoteRect(x: x, y: y, width: width, height: height), into: bounds)
    }

    /// Final panel frame for `placement`.
    ///
    /// - Parameters:
    ///   - bounds: Visible frame of the target screen.
    ///   - cursor: Current mouse location, used by `.nearCursor`.
    ///   - lastOrigin: Remembered bottom-left origin, used by `.rememberLastPosition`.
    public static func frame(
        placement: QuickNotePlacement,
        width: Double,
        height: Double,
        bounds: QuickNoteRect,
        cursor: QuickNotePoint?,
        lastOrigin: QuickNotePoint?
    ) -> QuickNoteRect {
        let size = fittedSize(width: width, height: height, in: bounds)
        switch placement {
        case .centerOfActiveScreen:
            return centered(width: size.width, height: size.height, in: bounds)
        case .rememberLastPosition:
            guard let lastOrigin else {
                return centered(width: size.width, height: size.height, in: bounds)
            }
            return clamp(
                QuickNoteRect(x: lastOrigin.x, y: lastOrigin.y, width: size.width, height: size.height),
                into: bounds
            )
        case .nearCursor:
            guard let cursor else {
                return centered(width: size.width, height: size.height, in: bounds)
            }
            return nearCursor(width: size.width, height: size.height, cursor: cursor, in: bounds)
        }
    }
}
