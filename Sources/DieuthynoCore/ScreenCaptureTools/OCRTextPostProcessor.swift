import Foundation

/// Controls how recognized OCR text lines are joined together.
public enum OCRLineBreakMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case preserveLines
    case joinParagraphs
    case singleLine

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .preserveLines:
            return "Preserve Line Breaks"
        case .joinParagraphs:
            return "Join Paragraphs"
        case .singleLine:
            return "Single Line"
        }
    }

    public var shortLabel: String {
        switch self {
        case .preserveLines:
            return "Lines"
        case .joinParagraphs:
            return "Paragraphs"
        case .singleLine:
            return "Single Line"
        }
    }

    public var description: String {
        switch self {
        case .preserveLines:
            return "Keeps each visual line on its own line."
        case .joinParagraphs:
            return "Joins wrapped lines within paragraphs and de-hyphenates split words."
        case .singleLine:
            return "Flattens all recognized text onto a single line."
        }
    }
}

/// Pure text cleanup and line-joining pipeline for Vision OCR output.
public enum OCRTextPostProcessor: Sendable {
    /// Post-processes recognized OCR lines according to the configured line break and cleanup options.
    public static func process(
        lines: [String],
        mode: OCRLineBreakMode,
        trimWhitespace: Bool = true,
        normalizeSpaces: Bool = false
    ) -> String {
        guard !lines.isEmpty else { return "" }

        let flattened = flattenEmbeddedNewlines(lines)

        switch mode {
        case .preserveLines:
            let cleaned = flattened.compactMap { line -> String? in
                guard !isBlank(line) else { return nil }
                return cleanLine(line, trimWhitespace: trimWhitespace, normalizeSpaces: normalizeSpaces)
            }
            return cleaned.joined(separator: "\n")

        case .joinParagraphs:
            var paragraphs: [[String]] = []
            var currentParagraph: [String] = []

            for rawLine in flattened {
                if isBlank(rawLine) {
                    if !currentParagraph.isEmpty {
                        paragraphs.append(currentParagraph)
                        currentParagraph.removeAll(keepingCapacity: true)
                    }
                } else {
                    let cleaned = cleanLine(
                        rawLine,
                        trimWhitespace: trimWhitespace,
                        normalizeSpaces: normalizeSpaces
                    )
                    currentParagraph.append(cleaned)
                }
            }

            if !currentParagraph.isEmpty {
                paragraphs.append(currentParagraph)
            }

            return paragraphs
                .map { joinFlowLines($0, normalizeSpaces: normalizeSpaces) }
                .joined(separator: "\n\n")

        case .singleLine:
            let cleaned = flattened.compactMap { line -> String? in
                guard !isBlank(line) else { return nil }
                return cleanLine(line, trimWhitespace: trimWhitespace, normalizeSpaces: normalizeSpaces)
            }
            guard !cleaned.isEmpty else { return "" }
            return joinFlowLines(cleaned, normalizeSpaces: normalizeSpaces)
        }
    }

    // MARK: - Helpers

    private static func flattenEmbeddedNewlines(_ lines: [String]) -> [String] {
        var result: [String] = []
        result.reserveCapacity(lines.count)
        for line in lines {
            if line.unicodeScalars.contains(where: { $0 == "\n" || $0 == "\r" }) {
                let normalized = line
                    .replacingOccurrences(of: "\r\n", with: "\n")
                    .replacingOccurrences(of: "\r", with: "\n")
                let parts = normalized.split(separator: "\n", omittingEmptySubsequences: false)
                result.append(contentsOf: parts.map(String.init))
            } else {
                result.append(line)
            }
        }
        return result
    }

    private static func isBlank(_ line: String) -> Bool {
        line.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private static func cleanLine(
        _ line: String,
        trimWhitespace: Bool,
        normalizeSpaces: Bool
    ) -> String {
        var result = line
        if normalizeSpaces {
            result = collapseHorizontalSpaces(result)
        }
        if trimWhitespace {
            result = result.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return result
    }

    private static func collapseHorizontalSpaces(_ text: String) -> String {
        var output = String()
        output.reserveCapacity(text.count)
        var previousWasSpace = false

        for ch in text {
            if ch == " " || ch == "\t" || ch == "\u{00A0}" {
                if !previousWasSpace {
                    output.append(" ")
                    previousWasSpace = true
                }
            } else {
                output.append(ch)
                previousWasSpace = false
            }
        }
        return output
    }

    private static func joinFlowLines(_ lines: [String], normalizeSpaces: Bool) -> String {
        guard var combined = lines.first else { return "" }

        for next in lines.dropFirst() {
            if shouldDehyphenate(previous: combined, next: next) {
                combined = stripTrailingWhitespace(combined)
                if !combined.isEmpty {
                    combined.removeLast()
                }
                combined.append(stripLeadingWhitespace(next))
            } else {
                if combined.last == " " || next.first == " " {
                    combined.append(next)
                } else {
                    combined.append(" ")
                    combined.append(next)
                }
            }
        }

        if normalizeSpaces {
            combined = collapseHorizontalSpaces(combined)
        }
        return combined
    }

    private static func shouldDehyphenate(previous: String, next: String) -> Bool {
        let trimmedPrev = stripTrailingWhitespace(previous)
        let trimmedNext = stripLeadingWhitespace(next)

        guard let lastChar = trimmedPrev.last,
              lastChar == "-" || lastChar == "\u{00AD}",
              trimmedPrev.count >= 2,
              let firstNext = trimmedNext.first,
              firstNext.isLetter
        else {
            return false
        }

        let hyphenIndex = trimmedPrev.index(before: trimmedPrev.endIndex)
        let charBeforeHyphen = trimmedPrev[trimmedPrev.index(before: hyphenIndex)]
        return charBeforeHyphen.isLetter
    }

    private static func stripLeadingWhitespace(_ text: String) -> String {
        var idx = text.startIndex
        while idx < text.endIndex && (text[idx] == " " || text[idx] == "\t" || text[idx] == "\u{00A0}") {
            idx = text.index(after: idx)
        }
        return String(text[idx...])
    }

    private static func stripTrailingWhitespace(_ text: String) -> String {
        var end = text.endIndex
        while end > text.startIndex {
            let prev = text.index(before: end)
            let ch = text[prev]
            if ch == " " || ch == "\t" || ch == "\u{00A0}" {
                end = prev
            } else {
                break
            }
        }
        return String(text[..<end])
    }
}
