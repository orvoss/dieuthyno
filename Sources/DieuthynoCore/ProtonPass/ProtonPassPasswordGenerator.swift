//
//  ProtonPassPasswordGenerator.swift
//  DieuthynoCore
//
//  Pure password / passphrase generation for Proton Pass, backed by `SecRandomCopyBytes`.
//

import Foundation
import Security

// MARK: - Password & Passphrase Generator (SecRandomCopyBytes)

public enum ProtonPassGenerator {
    public struct PasswordOptions: Equatable, Sendable {
        public var length: Int = 20
        public var includeUppercase: Bool = true
        public var includeLowercase: Bool = true
        public var includeDigits: Bool = true
        public var includeSymbols: Bool = true

        public init(
            length: Int = 20,
            includeUppercase: Bool = true,
            includeLowercase: Bool = true,
            includeDigits: Bool = true,
            includeSymbols: Bool = true
        ) {
            self.length = length
            self.includeUppercase = includeUppercase
            self.includeLowercase = includeLowercase
            self.includeDigits = includeDigits
            self.includeSymbols = includeSymbols
        }
    }

    public struct PassphraseOptions: Equatable, Sendable {
        public var wordCount: Int = 6
        public var separator: String = "-"
        public var capitalize: Bool = false
        public var appendNumber: Bool = false

        public init(
            wordCount: Int = 6,
            separator: String = "-",
            capitalize: Bool = false,
            appendNumber: Bool = false
        ) {
            self.wordCount = wordCount
            self.separator = separator
            self.capitalize = capitalize
            self.appendNumber = appendNumber
        }
    }

    /// Source of uniformly distributed integers in `0..<upperBound`; `nil` signals RNG failure.
    /// Injectable so tests can drive the generators deterministically.
    public typealias RandomIndexSource = (_ upperBound: Int) -> Int?

    public static let passwordLengthRange = 8...64
    public static let passphraseWordRange = 3...12

    private static let uppercaseSet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ")
    private static let lowercaseSet = Array("abcdefghijklmnopqrstuvwxyz")
    private static let digitSet = Array("0123456789")
    private static let symbolSet = Array("!@#$%^&*()-_=+[]{};:,.?/~")

    // MARK: Secure randomness

    /// Cryptographically secure random 32-bit value; `nil` if the system RNG fails (never falls back to a weak source).
    public static func secureRandomUInt32() -> UInt32? {
        var value: UInt32 = 0
        let status = withUnsafeMutableBytes(of: &value) { buffer -> Int32 in
            guard let base = buffer.baseAddress else { return errSecParam }
            return SecRandomCopyBytes(kSecRandomDefault, MemoryLayout<UInt32>.size, base)
        }
        return status == errSecSuccess ? value : nil
    }

    /// Uniform random integer in `0..<upperBound` using rejection sampling (no modulo bias).
    public static func secureRandomIndex(upperBound: Int) -> Int? {
        guard upperBound > 0, upperBound <= Int(UInt32.max) else { return nil }
        if upperBound == 1 { return 0 }
        let bound = UInt32(upperBound)
        let limit = UInt32.max - (UInt32.max % bound)
        while true {
            guard let candidate = secureRandomUInt32() else { return nil }
            if candidate < limit {
                return Int(candidate % bound)
            }
        }
    }

    // MARK: Password

    private static func pools(for options: PasswordOptions) -> [[Character]] {
        var result: [[Character]] = []
        if options.includeLowercase { result.append(lowercaseSet) }
        if options.includeUppercase { result.append(uppercaseSet) }
        if options.includeDigits { result.append(digitSet) }
        if options.includeSymbols { result.append(symbolSet) }
        return result
    }

    /// Returns a random password containing at least one character from every enabled class,
    /// or `nil` when no class is enabled or the system RNG failed.
    public static func generatePassword(_ options: PasswordOptions) -> String? {
        generatePassword(options, randomIndex: { secureRandomIndex(upperBound: $0) })
    }

    /// Same as `generatePassword(_:)` but draws randomness from `randomIndex` (for deterministic tests).
    public static func generatePassword(_ options: PasswordOptions, randomIndex: RandomIndexSource) -> String? {
        let selectedPools = pools(for: options)
        guard !selectedPools.isEmpty else { return nil }

        let length = min(max(options.length, max(selectedPools.count, passwordLengthRange.lowerBound)), 128)
        let union = selectedPools.flatMap { $0 }

        var chars: [Character] = []
        chars.reserveCapacity(length)
        for pool in selectedPools {
            guard let idx = randomIndex(pool.count) else { return nil }
            chars.append(pool[idx])
        }
        while chars.count < length {
            guard let idx = randomIndex(union.count) else { return nil }
            chars.append(union[idx])
        }

        // Fisher-Yates shuffle so the guaranteed characters are not in predictable positions.
        var i = chars.count - 1
        while i > 0 {
            guard let j = randomIndex(i + 1) else { return nil }
            chars.swapAt(i, j)
            i -= 1
        }
        return String(chars)
    }

    public static func passwordEntropyBits(_ options: PasswordOptions) -> Double {
        let poolSize = pools(for: options).reduce(0) { $0 + $1.count }
        guard poolSize > 1 else { return 0 }
        let length = min(max(options.length, passwordLengthRange.lowerBound), 128)
        return Double(length) * log2(Double(poolSize))
    }

    // MARK: Passphrase

    public static func generatePassphrase(_ options: PassphraseOptions) -> String? {
        generatePassphrase(options, randomIndex: { secureRandomIndex(upperBound: $0) })
    }

    /// Same as `generatePassphrase(_:)` but draws randomness from `randomIndex` (for deterministic tests).
    public static func generatePassphrase(_ options: PassphraseOptions, randomIndex: RandomIndexSource) -> String? {
        let count = min(max(options.wordCount, passphraseWordRange.lowerBound), passphraseWordRange.upperBound)
        var words: [String] = []
        for _ in 0..<count {
            guard let idx = randomIndex(wordList.count) else { return nil }
            let word = wordList[idx]
            words.append(options.capitalize ? String(word.prefix(1)).uppercased() + String(word.dropFirst()) : word)
        }
        var phrase = words.joined(separator: options.separator)
        if options.appendNumber {
            guard let number = randomIndex(100) else { return nil }
            phrase += options.separator + String(number)
        }
        return phrase
    }

    public static func passphraseEntropyBits(_ options: PassphraseOptions) -> Double {
        let count = min(max(options.wordCount, passphraseWordRange.lowerBound), passphraseWordRange.upperBound)
        var bits = Double(count) * log2(Double(wordList.count))
        if options.appendNumber { bits += log2(100.0) }
        return bits
    }

    /// Curated list of short, distinct, easy-to-type words (uniformly sampled; entropy is log2(count) per word).
    public static let wordList: [String] = [
        "anchor", "apple", "arrow", "atlas", "autumn", "badge", "baker", "balloon", "bamboo", "banner",
        "barrel", "basket", "beacon", "berry", "bicycle", "blanket", "blossom", "bonus", "border", "bottle",
        "branch", "bridge", "bronze", "bubble", "bucket", "butter", "button", "cabin", "cactus", "camel",
        "candle", "canvas", "canyon", "carpet", "castle", "cedar", "cellar", "chalk", "cherry", "circle",
        "clover", "cobalt", "comet", "copper", "coral", "cotton", "cricket", "crystal", "curtain", "dagger",
        "daisy", "dancer", "desert", "diamond", "dinner", "dolphin", "donkey", "dragon", "drizzle", "eagle",
        "ember", "engine", "falcon", "feather", "fiddle", "finger", "flame", "forest", "fossil", "fountain",
        "galaxy", "garden", "garlic", "gazelle", "ginger", "glacier", "goblet", "granite", "grape", "guitar",
        "hammer", "harbor", "harvest", "hazel", "helmet", "heron", "hollow", "honey", "horizon", "island",
        "ivory", "jacket", "jaguar", "jasmine", "jelly", "jungle", "kernel", "kettle", "kitten", "ladder",
        "lagoon", "lantern", "laurel", "lemon", "lizard", "locket", "lotus", "magnet", "mango", "maple",
        "marble", "meadow", "melody", "mirror", "monkey", "mosaic", "mountain", "muffin", "nectar", "needle",
        "nickel", "noodle", "nutmeg", "oasis", "ocean", "olive", "onion", "orange", "orchid", "otter",
        "oyster", "paddle", "palace", "panda", "paper", "parrot", "pebble", "pepper", "piano", "pigeon",
        "pillow", "pirate", "planet", "pocket", "pollen", "pretzel", "pumpkin", "puzzle", "quartz", "rabbit",
        "raccoon", "radish", "rainbow", "raven", "ribbon", "river", "rocket", "saddle", "salmon", "sandal",
        "satin", "scarf", "shadow", "silver", "sketch", "spider", "spruce", "squirrel", "stable", "sunset",
        "swallow", "tablet", "tangerine", "teapot", "thimble", "thunder", "ticket", "tiger", "timber", "tomato",
        "trumpet", "tulip", "tunnel", "turtle", "umbrella", "valley", "velvet", "violin", "walnut", "walrus",
        "whistle", "willow", "window", "winter", "wizard", "yellow", "zebra", "zephyr", "acorn", "alpine",
        "amber", "aurora", "badger", "biscuit", "breeze", "buffalo", "cinder", "compass", "dawn", "ferry",
        "fiddler", "gadget", "harp", "inlet", "jigsaw", "kayak", "lilac", "mallet", "nugget", "orbit",
        "pepino", "quiver", "ripple", "sparrow", "tundra", "vortex",
    ]
}
