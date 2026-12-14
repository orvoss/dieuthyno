//
//  OmniaVerificationCodes.swift
//  boringNotch
//
//  Finds the one-time code in a verification message ("Your Google verification code is 123456", Telegram's
//  "Login code: 12345"), so such chats can offer "Copy 123456". Port of omnia-windows'
//  `core/src/omnia/verification_codes.rs` (itself a port of omnia-android's `OmniaVerificationCodes.codeIn`).
//
//  A message counts when it says it's a code (one of the keywords) and has a 4-8 digit number (or two groups of
//  3 or 4, "123 456", "123-456"); promotions ("promo code", "% off") and postcodes don't.
//
//  The candidate's surroundings (the look-behind and look-ahead of the original pattern) are checked by hand over
//  Unicode scalars, exactly as the Rust port does.
//

import Foundation

enum OmniaVerificationCodes {
    /// The longest message looked at.
    private static let maxLength = 600

    /// The keywords, as a start; `keywordEnd(in:)` checks that each is a whole word.
    private static let keywordRegex = try! NSRegularExpression(
        pattern: #"(?:codes?|otp|passcode|one[- ]?time|verif\p{L}*|2fa|two[- ]factor|pin|authenticat\p{L}*|c[oó]digo|kode|kod|код\p{L}*|mã)"#,
        options: [.caseInsensitive]
    )

    /// Keywords in scripts without word edges, matched anywhere.
    private static let keywordCJKRegex = try! NSRegularExpression(pattern: "验证码|認証|인증")

    /// Promotions and postcodes. `\b` in the original is ASCII-only, hence the explicit look-arounds.
    private static let notACodeRegex = try! NSRegularExpression(
        pattern: #"(?<![A-Za-z0-9_])(?:promo|promotion|discount|coupon|voucher|post ?code|zip ?code|area code|postal)(?![A-Za-z0-9_])|[0-9][ \t\n\x0B\f\r]?%[ \t\n\x0B\f\r]?off(?![A-Za-z0-9_])"#,
        options: [.caseInsensitive]
    )

    /// The code in `text` (digits only: "123456" for "123-456" or "G-123456"), or `nil` when it isn't a
    /// verification message.
    static func code(in text: String) -> String? {
        let scalars = Array(text.unicodeScalars)
        if scalars.count > maxLength { return nil }
        // Most messages have no run of three digits: skip the rest for them, as the chat list asks for every chat.
        guard hasDigitRun(scalars) else { return nil }
        guard let keywordEndOffset = keywordEnd(in: text) else { return nil }
        if notACodeRegex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil {
            return nil
        }
        let found = candidates(in: scalars)
        // The number after the keyword ("code: 1234"), else the nearest one before it ("1234 is your code").
        let chosen = found.first { $0.start >= keywordEndOffset } ?? found.last
        return chosen?.digits
    }

    // MARK: - Keywords

    /// Where the first keyword ends, as an offset in Unicode scalars, if there is one.
    private static func keywordEnd(in text: String) -> Int? {
        let ns = text as NSString
        let scalarView = text.unicodeScalars
        var best: (start: String.Index, end: String.Index)?
        var searchFrom = 0

        while searchFrom <= ns.length {
            let range = NSRange(location: searchFrom, length: ns.length - searchFrom)
            guard let match = keywordRegex.firstMatch(in: text, range: range),
                  let found = Range(match.range, in: text)
            else { break }
            let before = scalarView[..<found.lowerBound].last
            let after = scalarView[found.upperBound...].first
            if !(before.map(isLetterOrNumber) ?? false) && !(after.map(isLetterOrNumber) ?? false) {
                best = (found.lowerBound, found.upperBound)
                break
            }
            // Tried again from the next character (a failed match must not hide one that starts inside it).
            let next = scalarView.index(after: found.lowerBound)
            searchFrom = next.utf16Offset(in: text)
        }

        if let match = keywordCJKRegex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
           let found = Range(match.range, in: text),
           best == nil || found.lowerBound < best!.start {
            best = (found.lowerBound, found.upperBound)
        }

        guard let end = best?.end else { return nil }
        return scalarView.distance(from: scalarView.startIndex, to: end)
    }

    private static func isLetterOrNumber(_ scalar: Unicode.Scalar) -> Bool {
        scalar.properties.isAlphabetic || scalar.properties.numericType != nil
    }

    // MARK: - Candidates

    private struct Candidate {
        /// Offset of the match in Unicode scalars.
        let start: Int
        let digits: String
    }

    private static func isDigit(_ scalar: Unicode.Scalar) -> Bool {
        scalar.value >= 0x30 && scalar.value <= 0x39
    }

    private static func isWordScalar(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x30...0x39, 0x41...0x5A, 0x61...0x7A, 0x5F: return true  // 0-9 A-Z a-z _
        default: return false
        }
    }

    private static func hasDigitRun(_ scalars: [Unicode.Scalar]) -> Bool {
        var run = 0
        for scalar in scalars {
            run = isDigit(scalar) ? run + 1 : 0
            if run >= 3 { return true }
        }
        return false
    }

    /// The numbers in `scalars` that could be a code, in order: not part of a longer number, a phone number, an
    /// amount, a time, a date or a link's path. The original pattern is
    /// `(?<![\w$€£¥+#/.,:-])(?<!\d[- ])(?:[A-Z]-)?(\d{3,4}[- ]\d{3,4}|\d{4,8})(?![\w%/@]|[.,:-]\d|[- ]\d)`.
    private static func candidates(in scalars: [Unicode.Scalar]) -> [Candidate] {
        var out: [Candidate] = []
        var at = 0
        while at < scalars.count {
            if let (end, digits) = candidate(in: scalars, at: at) {
                out.append(Candidate(start: at, digits: digits))
                at = end
            } else {
                at += 1
            }
        }
        return out
    }

    private static let lookBehindForbidden: Set<Unicode.Scalar> = ["$", "€", "£", "¥", "+", "#", "/", ".", ",", ":", "-"]

    /// The match starting at `start`: where it ends and its digits.
    private static func candidate(in scalars: [Unicode.Scalar], at start: Int) -> (end: Int, digits: String)? {
        // Look-behinds, from the start of the whole match.
        if start > 0 {
            let prev = scalars[start - 1]
            if isWordScalar(prev) || lookBehindForbidden.contains(prev) { return nil }
            if start >= 2, prev == "-" || prev == " ", isDigit(scalars[start - 2]) { return nil }
        }
        // With the optional "G-" first, then without it.
        if start + 1 < scalars.count,
           (0x41...0x5A).contains(scalars[start].value),
           scalars[start + 1] == "-",
           let found = number(in: scalars, at: start + 2) {
            return found
        }
        return number(in: scalars, at: start)
    }

    /// `(\d{3,4}[- ]\d{3,4}|\d{4,8})` at `at` and the look-ahead after it, longest first like a greedy match.
    private static func number(in scalars: [Unicode.Scalar], at: Int) -> (end: Int, digits: String)? {
        func digitCount(from index: Int) -> Int {
            var i = min(index, scalars.count)
            var n = 0
            while i < scalars.count, isDigit(scalars[i]) {
                n += 1
                i += 1
            }
            return n
        }
        func digits(_ range: Range<Int>) -> String {
            String(String.UnicodeScalarView(scalars[range]))
        }

        let first = digitCount(from: at)

        // Two groups.
        if first >= 3 {
            for a in stride(from: min(4, first), through: 3, by: -1) {
                let sep = at + a
                guard sep < scalars.count, scalars[sep] == "-" || scalars[sep] == " " else { continue }
                let second = digitCount(from: sep + 1)
                guard second >= 3 else { continue }
                for b in stride(from: min(4, second), through: 3, by: -1) {
                    let end = sep + 1 + b
                    if mayEnd(at: end, in: scalars) {
                        return (end, digits(at..<(at + a)) + digits((sep + 1)..<end))
                    }
                }
            }
        }

        // One group.
        if first >= 4 {
            for n in stride(from: min(8, first), through: 4, by: -1) {
                let end = at + n
                if mayEnd(at: end, in: scalars) {
                    return (end, digits(at..<end))
                }
            }
        }
        return nil
    }

    /// The look-ahead `(?![\w%/@]|[.,:-]\d|[- ]\d)`: the number doesn't run into more of a word, an amount, a path,
    /// an address, a decimal, a time or a date, or another group of digits.
    private static func mayEnd(at end: Int, in scalars: [Unicode.Scalar]) -> Bool {
        guard end < scalars.count else { return true }
        let next = scalars[end]
        if isWordScalar(next) || next == "%" || next == "/" || next == "@" { return false }
        let followedByDigit = end + 1 < scalars.count && isDigit(scalars[end + 1])
        let joiner = next == "." || next == "," || next == ":" || next == "-" || next == " "
        return !(joiner && followedByDigit)
    }
}
