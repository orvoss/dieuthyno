import XCTest
@testable import DieuthynoCore

// MARK: - TOTP

final class ProtonPassTOTPGeneratorTests: XCTestCase {
    // RFC 6238 Appendix B secrets (ASCII), one per hash algorithm.
    private static let sha1Key = Data("12345678901234567890".utf8)                                                   // 20 bytes
    private static let sha256Key = Data("12345678901234567890123456789012".utf8)                                    // 32 bytes
    private static let sha512Key = Data("1234567890123456789012345678901234567890123456789012345678901234".utf8)     // 64 bytes

    private struct Vector {
        let time: Int
        let sha1: String
        let sha256: String
        let sha512: String
    }

    /// RFC 6238 Appendix B test vectors (8 digits, 30 second step).
    private static let vectors: [Vector] = [
        Vector(time: 59, sha1: "94287082", sha256: "46119246", sha512: "90693936"),
        Vector(time: 1_111_111_109, sha1: "07081804", sha256: "68084774", sha512: "25091201"),
        Vector(time: 1_111_111_111, sha1: "14050471", sha256: "67062674", sha512: "99943326"),
        Vector(time: 1_234_567_890, sha1: "89005924", sha256: "91819424", sha512: "93441116"),
        Vector(time: 2_000_000_000, sha1: "69279037", sha256: "90698825", sha512: "38618901"),
        Vector(time: 20_000_000_000, sha1: "65353130", sha256: "77737706", sha512: "47863826"),
    ]

    private static let base32Alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ234567")

    /// Independent RFC 4648 Base32 encoder (with padding) used to build `otpauth://` URIs from raw keys.
    private func base32Encode(_ data: Data) -> String {
        var output = ""
        var buffer = 0
        var bitsLeft = 0
        for byte in data {
            buffer = (buffer << 8) | Int(byte)
            bitsLeft += 8
            while bitsLeft >= 5 {
                bitsLeft -= 5
                output.append(Self.base32Alphabet[(buffer >> bitsLeft) & 0x1F])
            }
            buffer &= (1 << bitsLeft) - 1
        }
        if bitsLeft > 0 {
            output.append(Self.base32Alphabet[(buffer << (5 - bitsLeft)) & 0x1F])
        }
        while output.count % 8 != 0 { output.append("=") }
        return output
    }

    private func date(_ seconds: Int) -> Date {
        Date(timeIntervalSince1970: TimeInterval(seconds))
    }

    // MARK: RFC 6238 vectors

    func testKeyLengthsMatchRFC6238() {
        XCTAssertEqual(Self.sha1Key.count, 20)
        XCTAssertEqual(Self.sha256Key.count, 32)
        XCTAssertEqual(Self.sha512Key.count, 64)
    }

    func testRFC6238VectorsSHA1() {
        for vector in Self.vectors {
            let params = TOTPGenerator.Parameters(secret: Self.sha1Key, algorithm: .sha1, digits: 8, period: 30)
            XCTAssertEqual(TOTPGenerator.generate(parameters: params, at: date(vector.time)).code, vector.sha1, "SHA-1 t=\(vector.time)")
        }
    }

    func testRFC6238VectorsSHA256() {
        for vector in Self.vectors {
            let params = TOTPGenerator.Parameters(secret: Self.sha256Key, algorithm: .sha256, digits: 8, period: 30)
            XCTAssertEqual(TOTPGenerator.generate(parameters: params, at: date(vector.time)).code, vector.sha256, "SHA-256 t=\(vector.time)")
        }
    }

    func testRFC6238VectorsSHA512() {
        for vector in Self.vectors {
            let params = TOTPGenerator.Parameters(secret: Self.sha512Key, algorithm: .sha512, digits: 8, period: 30)
            XCTAssertEqual(TOTPGenerator.generate(parameters: params, at: date(vector.time)).code, vector.sha512, "SHA-512 t=\(vector.time)")
        }
    }

    func testRFC6238VectorsThroughOtpauthURI() throws {
        let keys: [(algorithm: String, key: Data, expected: (Vector) -> String)] = [
            ("SHA1", Self.sha1Key, { $0.sha1 }),
            ("SHA256", Self.sha256Key, { $0.sha256 }),
            ("SHA512", Self.sha512Key, { $0.sha512 }),
        ]
        for entry in keys {
            let secret = base32Encode(entry.key).replacingOccurrences(of: "=", with: "")
            let uri = "otpauth://totp/RFC6238:test?secret=\(secret)&algorithm=\(entry.algorithm)&digits=8&period=30"
            for vector in Self.vectors {
                let snapshot = try XCTUnwrap(TOTPGenerator.generate(uriOrSecret: uri, at: date(vector.time)))
                XCTAssertEqual(snapshot.code, entry.expected(vector), "\(entry.algorithm) t=\(vector.time)")
                XCTAssertEqual(snapshot.period, 30)
            }
        }
    }

    func testRFC6238SixDigitCodesAreTheLastSixOfTheEightDigitCodes() throws {
        let secret = base32Encode(Self.sha1Key)
        XCTAssertEqual(secret, "GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ")
        XCTAssertEqual(try XCTUnwrap(TOTPGenerator.generate(uriOrSecret: secret, at: date(59))).code, "287082")
        XCTAssertEqual(try XCTUnwrap(TOTPGenerator.generate(uriOrSecret: secret, at: date(1_111_111_109))).code, "081804")
        XCTAssertEqual(try XCTUnwrap(TOTPGenerator.generate(uriOrSecret: secret, at: date(1_234_567_890))).code, "005924")
    }

    func testDigitCountsAreZeroPaddedAndTruncatedFromTheSameValue() {
        // RFC 4226 counter 1 (T=59, step 30) has the 31-bit truncated value 1094287082.
        func code(digits: Int) -> String {
            let params = TOTPGenerator.Parameters(secret: Self.sha1Key, algorithm: .sha1, digits: digits, period: 30)
            return TOTPGenerator.generate(parameters: params, at: date(59)).code
        }
        XCTAssertEqual(code(digits: 10), "1094287082")
        XCTAssertEqual(code(digits: 9), "094287082")
        XCTAssertEqual(code(digits: 8), "94287082")
        XCTAssertEqual(code(digits: 6), "287082")
        XCTAssertEqual(code(digits: 4), "7082")
    }

    func testCodeIsStableWithinAStepAndChangesAcrossSteps() {
        let params = TOTPGenerator.Parameters(secret: Self.sha1Key, algorithm: .sha1, digits: 8, period: 30)
        let a = TOTPGenerator.generate(parameters: params, at: date(30))
        let b = TOTPGenerator.generate(parameters: params, at: date(59))
        let c = TOTPGenerator.generate(parameters: params, at: date(60))
        XCTAssertEqual(a.code, b.code)
        XCTAssertNotEqual(b.code, c.code)
    }

    func testPeriodAffectsCounter() {
        // With a 60s period, T=59 is still counter 0 while a 30s period is counter 1.
        let short = TOTPGenerator.Parameters(secret: Self.sha1Key, algorithm: .sha1, digits: 8, period: 30)
        let long = TOTPGenerator.Parameters(secret: Self.sha1Key, algorithm: .sha1, digits: 8, period: 60)
        XCTAssertNotEqual(
            TOTPGenerator.generate(parameters: short, at: date(59)).code,
            TOTPGenerator.generate(parameters: long, at: date(59)).code
        )
        // Counter 0 and counter 1 line up across the two periods.
        XCTAssertEqual(
            TOTPGenerator.generate(parameters: short, at: date(0)).code,
            TOTPGenerator.generate(parameters: long, at: date(0)).code
        )
        XCTAssertEqual(
            TOTPGenerator.generate(parameters: short, at: date(60)).code,
            TOTPGenerator.generate(parameters: long, at: date(120)).code
        )
    }

    func testRemainingSecondsAndPeriod() {
        let params = TOTPGenerator.Parameters(secret: Self.sha1Key, algorithm: .sha1, digits: 6, period: 30)
        XCTAssertEqual(TOTPGenerator.generate(parameters: params, at: date(0)).remainingSeconds, 30)
        XCTAssertEqual(TOTPGenerator.generate(parameters: params, at: date(1)).remainingSeconds, 29)
        XCTAssertEqual(TOTPGenerator.generate(parameters: params, at: date(45)).remainingSeconds, 15)
        XCTAssertEqual(TOTPGenerator.generate(parameters: params, at: date(59)).remainingSeconds, 1)
        XCTAssertEqual(TOTPGenerator.generate(parameters: params, at: date(60)).remainingSeconds, 30)
        XCTAssertEqual(TOTPGenerator.generate(parameters: params, at: date(45)).period, 30)
    }

    func testFractionalSecondsDoNotChangeTheStep() {
        let params = TOTPGenerator.Parameters(secret: Self.sha1Key, algorithm: .sha1, digits: 8, period: 30)
        let snapshot = TOTPGenerator.generate(parameters: params, at: Date(timeIntervalSince1970: 59.9))
        XCTAssertEqual(snapshot.code, "94287082")
        XCTAssertEqual(snapshot.remainingSeconds, 1)
    }

    func testDirectlyConstructedInvalidPeriodFallsBackTo30Seconds() {
        for invalid in [0, -10] {
            let params = TOTPGenerator.Parameters(secret: Self.sha1Key, algorithm: .sha1, digits: 8, period: invalid)
            let snapshot = TOTPGenerator.generate(parameters: params, at: date(59))
            XCTAssertEqual(snapshot.period, 30)
            XCTAssertEqual(snapshot.code, "94287082")
            XCTAssertEqual(snapshot.remainingSeconds, 1)
        }
    }

    func testDatesBeforeTheEpochDoNotCrash() {
        let params = TOTPGenerator.Parameters(secret: Self.sha1Key, algorithm: .sha1, digits: 8, period: 30)
        let snapshot = TOTPGenerator.generate(parameters: params, at: date(-10))
        XCTAssertEqual(snapshot.code.count, 8)
        XCTAssertEqual(snapshot.remainingSeconds, 10)
        // Counter is clamped to 0.
        XCTAssertEqual(snapshot.code, TOTPGenerator.generate(parameters: params, at: date(0)).code)
    }

    func testGenerateFromURIOrSecretReturnsNilForGarbage() {
        XCTAssertNil(TOTPGenerator.generate(uriOrSecret: "not base32!"))
        XCTAssertNil(TOTPGenerator.generate(uriOrSecret: ""))
        XCTAssertNil(TOTPGenerator.generate(uriOrSecret: "otpauth://hotp/x?secret=JBSWY3DPEHPK3PXP&counter=1"))
    }

    func testGeneratedCodesAreNumericAndHaveRequestedLength() {
        let params = TOTPGenerator.Parameters(secret: Self.sha256Key, algorithm: .sha256, digits: 7, period: 30)
        for t in stride(from: 0, to: 3000, by: 97) {
            let code = TOTPGenerator.generate(parameters: params, at: date(t)).code
            XCTAssertEqual(code.count, 7)
            XCTAssertTrue(code.allSatisfy(\.isNumber), "non numeric code \(code)")
        }
    }

    // MARK: base32Decode

    func testBase32DecodeRFC4648Vectors() {
        XCTAssertEqual(TOTPGenerator.base32Decode("MY======"), Data("f".utf8))
        XCTAssertEqual(TOTPGenerator.base32Decode("MZXQ===="), Data("fo".utf8))
        XCTAssertEqual(TOTPGenerator.base32Decode("MZXW6==="), Data("foo".utf8))
        XCTAssertEqual(TOTPGenerator.base32Decode("MZXW6YQ="), Data("foob".utf8))
        XCTAssertEqual(TOTPGenerator.base32Decode("MZXW6YTB"), Data("fooba".utf8))
        XCTAssertEqual(TOTPGenerator.base32Decode("MZXW6YTBOI======"), Data("foobar".utf8))
    }

    func testBase32DecodeWithoutPadding() {
        XCTAssertEqual(TOTPGenerator.base32Decode("MY"), Data("f".utf8))
        XCTAssertEqual(TOTPGenerator.base32Decode("MZXW6"), Data("foo".utf8))
        XCTAssertEqual(TOTPGenerator.base32Decode("MZXW6YTBOI"), Data("foobar".utf8))
    }

    func testBase32DecodeIgnoresWhitespaceHyphensAndCase() {
        XCTAssertEqual(TOTPGenerator.base32Decode("mzxw6ytboi"), Data("foobar".utf8))
        XCTAssertEqual(TOTPGenerator.base32Decode("MzXw 6YTB OI"), Data("foobar".utf8))
        XCTAssertEqual(TOTPGenerator.base32Decode("MZXW-6YTB-OI"), Data("foobar".utf8))
        XCTAssertEqual(TOTPGenerator.base32Decode(" MZXW\n6YTB\tOI== "), Data("foobar".utf8))
    }

    func testBase32DecodeOfRFC6238Key() {
        XCTAssertEqual(TOTPGenerator.base32Decode("GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ"), Self.sha1Key)
        XCTAssertEqual(TOTPGenerator.base32Decode(base32Encode(Self.sha256Key)), Self.sha256Key)
        XCTAssertEqual(TOTPGenerator.base32Decode(base32Encode(Self.sha512Key)), Self.sha512Key)
    }

    func testBase32DecodeRejectsInvalidCharacters() {
        XCTAssertNil(TOTPGenerator.base32Decode("MZXW1"))   // '1' is not in the alphabet
        XCTAssertNil(TOTPGenerator.base32Decode("MZXW0"))
        XCTAssertNil(TOTPGenerator.base32Decode("MZXW8"))
        XCTAssertNil(TOTPGenerator.base32Decode("MZXW9"))
        XCTAssertNil(TOTPGenerator.base32Decode("MZXW!"))
        XCTAssertNil(TOTPGenerator.base32Decode("MZ_XW"))
        XCTAssertNil(TOTPGenerator.base32Decode("héllo"))
    }

    func testBase32DecodeRejectsEmptyInput() {
        XCTAssertNil(TOTPGenerator.base32Decode(""))
        XCTAssertNil(TOTPGenerator.base32Decode("   "))
        XCTAssertNil(TOTPGenerator.base32Decode("===="))
        XCTAssertNil(TOTPGenerator.base32Decode("- -"))
    }

    // MARK: parse(uriOrSecret:)

    func testParseValidOtpauthURIUsesDefaults() throws {
        let uri = "otpauth://totp/Example:alice@example.com?secret=JBSWY3DPEHPK3PXP&issuer=Example"
        let params = try XCTUnwrap(TOTPGenerator.parse(uriOrSecret: uri))

        XCTAssertEqual(params.secret, Data("Hello".utf8) + Data([0x21, 0xDE, 0xAD, 0xBE, 0xEF]))
        XCTAssertEqual(params.algorithm, .sha1)
        XCTAssertEqual(params.digits, 6)
        XCTAssertEqual(params.period, 30)
    }

    func testParseHonoursAlgorithmDigitsAndPeriod() throws {
        let uri = "otpauth://totp/Svc:me?secret=JBSWY3DPEHPK3PXP&algorithm=SHA256&digits=8&period=60"
        let params = try XCTUnwrap(TOTPGenerator.parse(uriOrSecret: uri))

        XCTAssertEqual(params.algorithm, .sha256)
        XCTAssertEqual(params.digits, 8)
        XCTAssertEqual(params.period, 60)
    }

    func testParseTrimsSurroundingWhitespace() throws {
        let params = try XCTUnwrap(TOTPGenerator.parse(uriOrSecret: "  \n otpauth://totp/x?secret=JBSWY3DPEHPK3PXP \n"))
        XCTAssertEqual(params.digits, 6)
    }

    func testParseIsCaseInsensitiveForSchemeHostAndQueryNames() throws {
        let uri = "OTPAUTH://TOTP/x?SECRET=JBSWY3DPEHPK3PXP&ALGORITHM=sha512&DIGITS=7&PERIOD=45"
        let params = try XCTUnwrap(TOTPGenerator.parse(uriOrSecret: uri))

        XCTAssertEqual(params.algorithm, .sha512)
        XCTAssertEqual(params.digits, 7)
        XCTAssertEqual(params.period, 45)
    }

    func testParseRejectsHOTP() {
        XCTAssertNil(TOTPGenerator.parse(uriOrSecret: "otpauth://hotp/x?secret=JBSWY3DPEHPK3PXP&counter=1"))
        XCTAssertNil(TOTPGenerator.parse(uriOrSecret: "OTPAUTH://HOTP/x?secret=JBSWY3DPEHPK3PXP&counter=1"))
    }

    func testParseRejectsZeroAndNegativePeriod() {
        XCTAssertNil(TOTPGenerator.parse(uriOrSecret: "otpauth://totp/x?secret=JBSWY3DPEHPK3PXP&period=0"))
        XCTAssertNil(TOTPGenerator.parse(uriOrSecret: "otpauth://totp/x?secret=JBSWY3DPEHPK3PXP&period=-30"))
        XCTAssertNil(TOTPGenerator.parse(uriOrSecret: "otpauth://totp/x?secret=JBSWY3DPEHPK3PXP&period=-1"))
    }

    func testParseNonNumericPeriodDefaultsTo30() throws {
        let params = try XCTUnwrap(TOTPGenerator.parse(uriOrSecret: "otpauth://totp/x?secret=JBSWY3DPEHPK3PXP&period=abc"))
        XCTAssertEqual(params.period, 30)
    }

    func testParseClampsDigits() throws {
        func digits(_ value: String) throws -> Int {
            try XCTUnwrap(TOTPGenerator.parse(uriOrSecret: "otpauth://totp/x?secret=JBSWY3DPEHPK3PXP&digits=\(value)")).digits
        }
        XCTAssertEqual(try digits("0"), 4)
        XCTAssertEqual(try digits("2"), 4)
        XCTAssertEqual(try digits("4"), 4)
        XCTAssertEqual(try digits("8"), 8)
        XCTAssertEqual(try digits("10"), 10)
        XCTAssertEqual(try digits("99"), 10)
        XCTAssertEqual(try digits("abc"), 6)
    }

    func testParseRejectsMissingOrInvalidSecret() {
        XCTAssertNil(TOTPGenerator.parse(uriOrSecret: "otpauth://totp/x?issuer=Example"))
        XCTAssertNil(TOTPGenerator.parse(uriOrSecret: "otpauth://totp/x"))
        XCTAssertNil(TOTPGenerator.parse(uriOrSecret: "otpauth://totp/x?secret="))
        XCTAssertNil(TOTPGenerator.parse(uriOrSecret: "otpauth://totp/x?secret=!!!"))
        XCTAssertNil(TOTPGenerator.parse(uriOrSecret: "otpauth://totp/x?secret=1111"))
        XCTAssertNil(TOTPGenerator.parse(uriOrSecret: "otpauth://"))
    }

    func testParseRawBase32SecretFallback() throws {
        let params = try XCTUnwrap(TOTPGenerator.parse(uriOrSecret: "JBSWY3DPEHPK3PXP"))
        XCTAssertEqual(params.algorithm, .sha1)
        XCTAssertEqual(params.digits, 6)
        XCTAssertEqual(params.period, 30)
        XCTAssertEqual(params.secret, TOTPGenerator.base32Decode("JBSWY3DPEHPK3PXP"))

        let lowercaseSpaced = try XCTUnwrap(TOTPGenerator.parse(uriOrSecret: " jbsw y3dp-ehpk 3pxp "))
        XCTAssertEqual(lowercaseSpaced, params)
    }

    func testParseRejectsEmptyAndInvalidRawSecrets() {
        XCTAssertNil(TOTPGenerator.parse(uriOrSecret: ""))
        XCTAssertNil(TOTPGenerator.parse(uriOrSecret: "   \n"))
        XCTAssertNil(TOTPGenerator.parse(uriOrSecret: "hello!"))
        XCTAssertNil(TOTPGenerator.parse(uriOrSecret: "1234"))
        XCTAssertNil(TOTPGenerator.parse(uriOrSecret: "https://example.com"))
    }

    func testNormalizedAlgorithmVariants() {
        XCTAssertEqual(TOTPGenerator.normalizedAlgorithm(nil), .sha1)
        XCTAssertEqual(TOTPGenerator.normalizedAlgorithm(""), .sha1)
        XCTAssertEqual(TOTPGenerator.normalizedAlgorithm("SHA1"), .sha1)
        XCTAssertEqual(TOTPGenerator.normalizedAlgorithm("sha-1"), .sha1)
        XCTAssertEqual(TOTPGenerator.normalizedAlgorithm("SHA256"), .sha256)
        XCTAssertEqual(TOTPGenerator.normalizedAlgorithm("sha256"), .sha256)
        XCTAssertEqual(TOTPGenerator.normalizedAlgorithm("SHA-256"), .sha256)
        XCTAssertEqual(TOTPGenerator.normalizedAlgorithm("sha_256"), .sha256)
        XCTAssertEqual(TOTPGenerator.normalizedAlgorithm(" Sha-256 "), .sha256)
        XCTAssertEqual(TOTPGenerator.normalizedAlgorithm("SHA512"), .sha512)
        XCTAssertEqual(TOTPGenerator.normalizedAlgorithm("sha-512"), .sha512)
        XCTAssertEqual(TOTPGenerator.normalizedAlgorithm("SHA_512"), .sha512)
        XCTAssertEqual(TOTPGenerator.normalizedAlgorithm("MD5"), .sha1)
        XCTAssertEqual(TOTPGenerator.normalizedAlgorithm("SHA384"), .sha1)
    }

    // MARK: TOTPCodeSnapshot

    func testFormattedCodeForSixEightAndOtherLengths() {
        XCTAssertEqual(TOTPCodeSnapshot(code: "123456", remainingSeconds: 10, period: 30).formattedCode, "123 456")
        XCTAssertEqual(TOTPCodeSnapshot(code: "12345678", remainingSeconds: 10, period: 30).formattedCode, "1234 5678")
        XCTAssertEqual(TOTPCodeSnapshot(code: "12345", remainingSeconds: 10, period: 30).formattedCode, "12345")
        XCTAssertEqual(TOTPCodeSnapshot(code: "1234567", remainingSeconds: 10, period: 30).formattedCode, "1234567")
        XCTAssertEqual(TOTPCodeSnapshot(code: "", remainingSeconds: 10, period: 30).formattedCode, "")
        XCTAssertEqual(TOTPCodeSnapshot(code: "0123456789", remainingSeconds: 10, period: 30).formattedCode, "0123456789")
    }

    func testFormattedCodeOfGeneratedSnapshot() throws {
        let snapshot = try XCTUnwrap(TOTPGenerator.generate(uriOrSecret: "GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ", at: date(59)))
        XCTAssertEqual(snapshot.formattedCode, "287 082")
    }

    func testProgress() {
        XCTAssertEqual(TOTPCodeSnapshot(code: "123456", remainingSeconds: 15, period: 30).progress, 0.5, accuracy: 1e-9)
        XCTAssertEqual(TOTPCodeSnapshot(code: "123456", remainingSeconds: 30, period: 30).progress, 1.0, accuracy: 1e-9)
        XCTAssertEqual(TOTPCodeSnapshot(code: "123456", remainingSeconds: 0, period: 30).progress, 0.0, accuracy: 1e-9)
        XCTAssertEqual(TOTPCodeSnapshot(code: "123456", remainingSeconds: 15, period: 60).progress, 0.25, accuracy: 1e-9)
        XCTAssertEqual(TOTPCodeSnapshot(code: "123456", remainingSeconds: 15, period: 0).progress, 0.0, accuracy: 1e-9)
        XCTAssertEqual(TOTPCodeSnapshot(code: "123456", remainingSeconds: 15, period: -5).progress, 0.0, accuracy: 1e-9)
    }

    func testSnapshotEquality() {
        let a = TOTPCodeSnapshot(code: "123456", remainingSeconds: 10, period: 30)
        XCTAssertEqual(a, TOTPCodeSnapshot(code: "123456", remainingSeconds: 10, period: 30))
        XCTAssertNotEqual(a, TOTPCodeSnapshot(code: "123457", remainingSeconds: 10, period: 30))
        XCTAssertNotEqual(a, TOTPCodeSnapshot(code: "123456", remainingSeconds: 11, period: 30))
    }

    // MARK: CachedFallbackTOTP

    func testCachedFallbackTOTPValidity() {
        let expiry = Date(timeIntervalSince1970: 1_000)
        let cached = CachedFallbackTOTP(code: "123456", expiresAt: expiry)

        XCTAssertTrue(cached.isValid(at: expiry.addingTimeInterval(-60)))
        XCTAssertTrue(cached.isValid(at: expiry.addingTimeInterval(-0.001)))
        XCTAssertFalse(cached.isValid(at: expiry), "Expires exactly at expiresAt")
        XCTAssertFalse(cached.isValid(at: expiry.addingTimeInterval(0.001)))
        XCTAssertFalse(cached.isValid(at: expiry.addingTimeInterval(3_600)))
    }

    func testCachedFallbackTOTPDefaultsToNow() {
        XCTAssertTrue(CachedFallbackTOTP(code: "1", expiresAt: Date().addingTimeInterval(3_600)).isValid())
        XCTAssertFalse(CachedFallbackTOTP(code: "1", expiresAt: Date().addingTimeInterval(-3_600)).isValid())
    }

    func testCachedFallbackTOTPEquatableAndHashable() {
        let expiry = Date(timeIntervalSince1970: 5)
        let a = CachedFallbackTOTP(code: "111111", expiresAt: expiry)
        XCTAssertEqual(a, CachedFallbackTOTP(code: "111111", expiresAt: expiry))
        XCTAssertNotEqual(a, CachedFallbackTOTP(code: "222222", expiresAt: expiry))
        XCTAssertEqual(Set([a, CachedFallbackTOTP(code: "111111", expiresAt: expiry)]).count, 1)
    }
}

// MARK: - Password / passphrase generator

final class ProtonPassGeneratorTests: XCTestCase {
    private typealias Options = ProtonPassGenerator.PasswordOptions
    private typealias PhraseOptions = ProtonPassGenerator.PassphraseOptions

    private let uppercase = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZ")
    private let lowercase = Set("abcdefghijklmnopqrstuvwxyz")
    private let digits = Set("0123456789")
    private let symbolString = "!@#$%^&*()-_=+[]{};:,.?/~"
    private var symbols: Set<Character> { Set(symbolString) }

    /// Replays a fixed list of values and records the bounds it was asked for.
    private final class ScriptedRNG {
        private let values: [Int]
        private var cursor = 0
        private(set) var requestedBounds: [Int] = []

        init(_ values: [Int]) { self.values = values }

        func next(_ bound: Int) -> Int? {
            requestedBounds.append(bound)
            guard cursor < values.count else { return nil }
            let value = values[cursor]
            cursor += 1
            XCTAssertTrue(value >= 0 && value < bound, "Scripted value \(value) out of range 0..<\(bound)")
            return value
        }
    }

    /// Deterministic pseudo-random source (64-bit LCG) so property-style tests are reproducible.
    private func lcgSource(seed: UInt64) -> ProtonPassGenerator.RandomIndexSource {
        var state = seed
        return { bound in
            guard bound > 0 else { return nil }
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int((state >> 33) % UInt64(bound))
        }
    }

    // MARK: Password: exact behaviour

    func testExactPasswordFromScriptedRandomness() throws {
        let options = Options(length: 8, includeUppercase: false, includeLowercase: false, includeDigits: true, includeSymbols: false)
        // 1 guaranteed digit, 7 filler digits, then 7 shuffle draws where j == i (no swaps).
        let rng = ScriptedRNG([1, 2, 3, 4, 5, 6, 7, 8, 7, 6, 5, 4, 3, 2, 1])

        let password = ProtonPassGenerator.generatePassword(options, randomIndex: { rng.next($0) })

        XCTAssertEqual(password, "12345678")
        XCTAssertEqual(rng.requestedBounds, [10] + Array(repeating: 10, count: 7) + [8, 7, 6, 5, 4, 3, 2])
    }

    func testConstantZeroRandomnessIsDeterministicAndKeepsEveryClass() throws {
        let options = Options(length: 8)
        let password = try XCTUnwrap(ProtonPassGenerator.generatePassword(options, randomIndex: { _ in 0 }))

        XCTAssertEqual(password.count, 8)
        // 4 guaranteed characters (a, A, 0, !) plus 4 filler 'a' (first pool is lowercase).
        XCTAssertEqual(password.sorted(), Array("aaaaaA0!").sorted())
        XCTAssertEqual(password, ProtonPassGenerator.generatePassword(options, randomIndex: { _ in 0 }))
    }

    // MARK: Password: properties

    func testEveryEnabledClassIsAlwaysRepresented() throws {
        let options = Options(length: 8)
        for seed in 0..<300 {
            let password = try XCTUnwrap(ProtonPassGenerator.generatePassword(options, randomIndex: lcgSource(seed: UInt64(seed))))
            XCTAssertEqual(password.count, 8)
            XCTAssertTrue(password.contains { lowercase.contains($0) }, "no lowercase in \(password)")
            XCTAssertTrue(password.contains { uppercase.contains($0) }, "no uppercase in \(password)")
            XCTAssertTrue(password.contains { digits.contains($0) }, "no digit in \(password)")
            XCTAssertTrue(password.contains { symbols.contains($0) }, "no symbol in \(password)")
        }
    }

    func testEveryClassCombinationOnlyUsesEnabledClassesAndRepresentsEachOfThem() throws {
        for mask in 1..<16 {
            let options = Options(
                length: 12,
                includeUppercase: mask & 1 != 0,
                includeLowercase: mask & 2 != 0,
                includeDigits: mask & 4 != 0,
                includeSymbols: mask & 8 != 0
            )
            var allowed = Set<Character>()
            if options.includeUppercase { allowed.formUnion(uppercase) }
            if options.includeLowercase { allowed.formUnion(lowercase) }
            if options.includeDigits { allowed.formUnion(digits) }
            if options.includeSymbols { allowed.formUnion(symbols) }

            for seed in 0..<60 {
                let password = try XCTUnwrap(
                    ProtonPassGenerator.generatePassword(options, randomIndex: lcgSource(seed: UInt64(seed) &+ UInt64(mask) &* 1000)),
                    "mask \(mask)"
                )
                XCTAssertEqual(password.count, 12, "mask \(mask)")
                XCTAssertTrue(password.allSatisfy { allowed.contains($0) }, "disallowed character in \(password) for mask \(mask)")
                if options.includeUppercase { XCTAssertTrue(password.contains { uppercase.contains($0) }, "mask \(mask): \(password)") }
                if options.includeLowercase { XCTAssertTrue(password.contains { lowercase.contains($0) }, "mask \(mask): \(password)") }
                if options.includeDigits { XCTAssertTrue(password.contains { digits.contains($0) }, "mask \(mask): \(password)") }
                if options.includeSymbols { XCTAssertTrue(password.contains { symbols.contains($0) }, "mask \(mask): \(password)") }
            }
        }
    }

    func testPasswordLengthIsClamped() throws {
        func length(_ requested: Int) throws -> Int {
            try XCTUnwrap(ProtonPassGenerator.generatePassword(Options(length: requested), randomIndex: lcgSource(seed: 7))).count
        }
        XCTAssertEqual(try length(-5), 8)
        XCTAssertEqual(try length(0), 8)
        XCTAssertEqual(try length(1), 8)
        XCTAssertEqual(try length(8), 8)
        XCTAssertEqual(try length(20), 20)
        XCTAssertEqual(try length(64), 64)
        XCTAssertEqual(try length(100), 100)
        XCTAssertEqual(try length(128), 128)
        XCTAssertEqual(try length(129), 128)
        XCTAssertEqual(try length(100_000), 128)
    }

    func testPasswordReturnsNilWhenNoClassIsEnabled() {
        let options = Options(length: 20, includeUppercase: false, includeLowercase: false, includeDigits: false, includeSymbols: false)
        XCTAssertNil(ProtonPassGenerator.generatePassword(options, randomIndex: { _ in 0 }))
        XCTAssertNil(ProtonPassGenerator.generatePassword(options))
    }

    func testPasswordReturnsNilWhenRandomSourceFailsImmediately() {
        XCTAssertNil(ProtonPassGenerator.generatePassword(Options(), randomIndex: { _ in nil }))
    }

    func testPasswordReturnsNilWhenRandomSourceFailsAtAnyPoint() {
        // length 8, four classes: 4 guaranteed picks + 4 filler picks + 7 shuffle draws = 15 draws.
        let options = Options(length: 8)
        for failAt in 0..<15 {
            var calls = 0
            let result = ProtonPassGenerator.generatePassword(options, randomIndex: { bound in
                defer { calls += 1 }
                return calls == failAt ? nil : calls % bound
            })
            XCTAssertNil(result, "failure at draw \(failAt) must yield nil")
            XCTAssertEqual(calls, failAt + 1, "generation must stop at the failing draw")
        }

        var calls = 0
        let ok = ProtonPassGenerator.generatePassword(options, randomIndex: { bound in
            defer { calls += 1 }
            return calls % bound
        })
        XCTAssertNotNil(ok)
        XCTAssertEqual(calls, 15)
    }

    // MARK: Password: entropy

    func testPasswordEntropyBits() {
        let digitsOnly = Options(length: 20, includeUppercase: false, includeLowercase: false, includeDigits: true, includeSymbols: false)
        XCTAssertEqual(ProtonPassGenerator.passwordEntropyBits(digitsOnly), 20 * log2(10.0), accuracy: 1e-9)

        let lowercaseOnly = Options(length: 16, includeUppercase: false, includeLowercase: true, includeDigits: false, includeSymbols: false)
        XCTAssertEqual(ProtonPassGenerator.passwordEntropyBits(lowercaseOnly), 16 * log2(26.0), accuracy: 1e-9)

        let letters = Options(length: 10, includeUppercase: true, includeLowercase: true, includeDigits: false, includeSymbols: false)
        XCTAssertEqual(ProtonPassGenerator.passwordEntropyBits(letters), 10 * log2(52.0), accuracy: 1e-9)

        XCTAssertEqual(symbolString.count, 25)
        XCTAssertEqual(ProtonPassGenerator.passwordEntropyBits(Options(length: 20)), 20 * log2(Double(26 + 26 + 10 + 25)), accuracy: 1e-9)
    }

    func testPasswordEntropyClampsLengthAndHandlesNoClasses() {
        let digitsOnly = { (length: Int) in
            Options(length: length, includeUppercase: false, includeLowercase: false, includeDigits: true, includeSymbols: false)
        }
        XCTAssertEqual(ProtonPassGenerator.passwordEntropyBits(digitsOnly(1)), 8 * log2(10.0), accuracy: 1e-9)
        XCTAssertEqual(ProtonPassGenerator.passwordEntropyBits(digitsOnly(500)), 128 * log2(10.0), accuracy: 1e-9)

        let none = Options(length: 20, includeUppercase: false, includeLowercase: false, includeDigits: false, includeSymbols: false)
        XCTAssertEqual(ProtonPassGenerator.passwordEntropyBits(none), 0)
    }

    func testPasswordEntropyGrowsWithLengthAndPoolSize() {
        let small = ProtonPassGenerator.passwordEntropyBits(Options(length: 10, includeUppercase: false, includeLowercase: true, includeDigits: false, includeSymbols: false))
        let longer = ProtonPassGenerator.passwordEntropyBits(Options(length: 20, includeUppercase: false, includeLowercase: true, includeDigits: false, includeSymbols: false))
        let wider = ProtonPassGenerator.passwordEntropyBits(Options(length: 10, includeUppercase: true, includeLowercase: true, includeDigits: true, includeSymbols: true))
        XCTAssertGreaterThan(longer, small)
        XCTAssertGreaterThan(wider, small)
    }

    // MARK: Password: secure randomness

    func testSecureGeneratorsProduceValidOutput() throws {
        let password = try XCTUnwrap(ProtonPassGenerator.generatePassword(Options()))
        XCTAssertEqual(password.count, 20)

        let phrase = try XCTUnwrap(ProtonPassGenerator.generatePassphrase(PhraseOptions()))
        let words = phrase.split(separator: "-").map(String.init)
        XCTAssertEqual(words.count, 6)
        XCTAssertTrue(words.allSatisfy { ProtonPassGenerator.wordList.contains($0) })
    }

    func testSecureRandomIndexBounds() {
        XCTAssertNil(ProtonPassGenerator.secureRandomIndex(upperBound: 0))
        XCTAssertNil(ProtonPassGenerator.secureRandomIndex(upperBound: -1))
        XCTAssertNil(ProtonPassGenerator.secureRandomIndex(upperBound: Int(UInt32.max) + 1))
        XCTAssertEqual(ProtonPassGenerator.secureRandomIndex(upperBound: 1), 0)
        for _ in 0..<200 {
            let value = ProtonPassGenerator.secureRandomIndex(upperBound: 10)
            XCTAssertNotNil(value)
            XCTAssertTrue((0..<10).contains(value ?? -1))
        }
        XCTAssertNotNil(ProtonPassGenerator.secureRandomUInt32())
    }

    // MARK: Passphrase

    func testPassphraseDefaultsUseWordsAndSeparator() throws {
        let words = ProtonPassGenerator.wordList
        let rng = ScriptedRNG([0, 1, 2])

        let phrase = ProtonPassGenerator.generatePassphrase(PhraseOptions(wordCount: 3), randomIndex: { rng.next($0) })

        XCTAssertEqual(phrase, "\(words[0])-\(words[1])-\(words[2])")
        XCTAssertEqual(rng.requestedBounds, Array(repeating: words.count, count: 3))
    }

    func testPassphraseCapitalizeSeparatorAndNumber() throws {
        let words = ProtonPassGenerator.wordList
        func capitalized(_ word: String) -> String { String(word.prefix(1)).uppercased() + String(word.dropFirst()) }
        let rng = ScriptedRNG([0, 1, 2, 42])
        let options = PhraseOptions(wordCount: 3, separator: ".", capitalize: true, appendNumber: true)

        let phrase = ProtonPassGenerator.generatePassphrase(options, randomIndex: { rng.next($0) })

        XCTAssertEqual(phrase, "\(capitalized(words[0])).\(capitalized(words[1])).\(capitalized(words[2])).42")
        XCTAssertEqual(rng.requestedBounds, [words.count, words.count, words.count, 100])
    }

    func testPassphraseAppendNumberHasNoPaddingAndSupportsEmptySeparator() {
        let words = ProtonPassGenerator.wordList
        let rng = ScriptedRNG([0, 1, 2, 7])
        let options = PhraseOptions(wordCount: 3, separator: "", capitalize: false, appendNumber: true)

        let phrase = ProtonPassGenerator.generatePassphrase(options, randomIndex: { rng.next($0) })

        XCTAssertEqual(phrase, "\(words[0])\(words[1])\(words[2])7")
    }

    func testPassphraseWordCountIsClamped() throws {
        func wordCount(_ requested: Int) throws -> Int {
            let phrase = try XCTUnwrap(ProtonPassGenerator.generatePassphrase(PhraseOptions(wordCount: requested), randomIndex: { _ in 0 }))
            return phrase.split(separator: "-").count
        }
        XCTAssertEqual(try wordCount(-1), 3)
        XCTAssertEqual(try wordCount(0), 3)
        XCTAssertEqual(try wordCount(1), 3)
        XCTAssertEqual(try wordCount(3), 3)
        XCTAssertEqual(try wordCount(6), 6)
        XCTAssertEqual(try wordCount(12), 12)
        XCTAssertEqual(try wordCount(13), 12)
        XCTAssertEqual(try wordCount(1_000), 12)
    }

    func testPassphraseReturnsNilOnRandomSourceFailure() {
        XCTAssertNil(ProtonPassGenerator.generatePassphrase(PhraseOptions(), randomIndex: { _ in nil }))

        // Fails on the draw for the appended number.
        let rng = ScriptedRNG([0, 1, 2])
        let options = PhraseOptions(wordCount: 3, separator: "-", capitalize: false, appendNumber: true)
        XCTAssertNil(ProtonPassGenerator.generatePassphrase(options, randomIndex: { rng.next($0) }))

        // Fails part-way through the words.
        let short = ScriptedRNG([0, 1])
        XCTAssertNil(ProtonPassGenerator.generatePassphrase(PhraseOptions(wordCount: 3), randomIndex: { short.next($0) }))
    }

    func testPassphraseEntropyBits() {
        let perWord = log2(Double(ProtonPassGenerator.wordList.count))
        XCTAssertEqual(ProtonPassGenerator.passphraseEntropyBits(PhraseOptions(wordCount: 6)), 6 * perWord, accuracy: 1e-9)
        XCTAssertEqual(
            ProtonPassGenerator.passphraseEntropyBits(PhraseOptions(wordCount: 6, appendNumber: true)),
            6 * perWord + log2(100.0),
            accuracy: 1e-9
        )
        // Capitalisation and separator do not change entropy.
        XCTAssertEqual(
            ProtonPassGenerator.passphraseEntropyBits(PhraseOptions(wordCount: 4, separator: "_", capitalize: true)),
            4 * perWord,
            accuracy: 1e-9
        )
    }

    func testPassphraseEntropyClampsWordCount() {
        let perWord = log2(Double(ProtonPassGenerator.wordList.count))
        XCTAssertEqual(ProtonPassGenerator.passphraseEntropyBits(PhraseOptions(wordCount: 1)), 3 * perWord, accuracy: 1e-9)
        XCTAssertEqual(ProtonPassGenerator.passphraseEntropyBits(PhraseOptions(wordCount: 99)), 12 * perWord, accuracy: 1e-9)
    }

    func testDefaultPassphraseIsStrongEnough() {
        XCTAssertGreaterThan(ProtonPassGenerator.passphraseEntropyBits(PhraseOptions()), 40)
    }

    // MARK: Word list

    func testWordListIsLargeDistinctAndTypeable() {
        let list = ProtonPassGenerator.wordList
        XCTAssertGreaterThanOrEqual(list.count, 200)
        XCTAssertEqual(Set(list).count, list.count, "Word list contains duplicates")
        for word in list {
            XCTAssertFalse(word.isEmpty)
            XCTAssertTrue(word.allSatisfy { $0.isASCII && $0.isLowercase && $0.isLetter }, "'\(word)' is not lowercase ASCII letters")
        }
    }

    func testRangesAndDefaults() {
        XCTAssertEqual(ProtonPassGenerator.passwordLengthRange, 8...64)
        XCTAssertEqual(ProtonPassGenerator.passphraseWordRange, 3...12)

        let password = Options()
        XCTAssertEqual(password.length, 20)
        XCTAssertTrue(password.includeUppercase && password.includeLowercase && password.includeDigits && password.includeSymbols)

        let phrase = PhraseOptions()
        XCTAssertEqual(phrase.wordCount, 6)
        XCTAssertEqual(phrase.separator, "-")
        XCTAssertFalse(phrase.capitalize)
        XCTAssertFalse(phrase.appendNumber)
    }
}

// MARK: - Fuzzy search

final class ProtonPassFuzzySearchTests: XCTestCase {
    private typealias Search = ProtonPassFuzzySearch

    private func makeDoc(
        id: String? = nil,
        title: String,
        type: String = "login",
        shareId: String = "vault-1",
        pinned: Bool = false,
        sharedWithMe: Bool = false,
        blob: String = "",
        username: String? = nil,
        email: String? = nil,
        summary: String? = nil,
        urls: [String] = []
    ) -> ProtonPassSearchDocument {
        ProtonPassSearchDocument(
            id: id ?? title.lowercased().replacingOccurrences(of: " ", with: "-"),
            shareId: shareId,
            typeKey: type,
            title: title,
            pinned: pinned,
            sharedWithMe: sharedWithMe,
            searchBlob: blob,
            username: username,
            email: email,
            summary: summary,
            urls: urls
        )
    }

    private func rank(
        _ docs: [ProtonPassSearchDocument],
        query: String = "",
        types: Set<String>? = nil,
        vault: String? = nil,
        recent: [String] = [],
        app: String? = nil,
        browserHost: String? = nil
    ) -> [String] {
        Search.filterAndRank(
            docs,
            document: { $0 },
            query: query,
            allowedTypeKeys: types,
            vaultShareId: vault,
            recentIDs: recent,
            frontmostAppName: app,
            activeBrowserHost: browserHost
        ).map(\.id)
    }

    private func score(
        _ doc: ProtonPassSearchDocument,
        query: String,
        recentRank: Int? = nil,
        app: String? = nil,
        browserHost: String? = nil
    ) -> Int? {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let tokens = q.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        return Search.matchScore(
            document: doc,
            query: q,
            tokens: tokens,
            recentRank: recentRank,
            normalizedAppName: app,
            browserHost: browserHost
        )
    }

    // MARK: extractHost

    func testExtractHost() {
        XCTAssertEqual(Search.extractHost(from: "https://www.example.com/path?q=1"), "example.com")
        XCTAssertEqual(Search.extractHost(from: "https://example.com"), "example.com")
        XCTAssertEqual(Search.extractHost(from: "example.com"), "example.com")
        XCTAssertEqual(Search.extractHost(from: "www.example.com/login"), "example.com")
        XCTAssertEqual(Search.extractHost(from: "  http://sub.example.com:8080/x  "), "sub.example.com")
        XCTAssertEqual(Search.extractHost(from: "ftp://files.example.org"), "files.example.org")
        XCTAssertEqual(Search.extractHost(from: "localhost:3000"), "localhost")
        XCTAssertEqual(Search.extractHost(from: "https://app.slack.com"), "app.slack.com")
    }

    func testExtractHostReturnsNilWhenNoHost() {
        XCTAssertNil(Search.extractHost(from: ""))
        XCTAssertNil(Search.extractHost(from: "   \n"))
        XCTAssertNil(Search.extractHost(from: "https://"))
    }

    // MARK: normalizedBoostAppName / isBrowserAppName / normalizedBrowserHost

    func testNormalizedBoostAppName() {
        XCTAssertNil(Search.normalizedBoostAppName(nil))
        XCTAssertNil(Search.normalizedBoostAppName(""))
        XCTAssertNil(Search.normalizedBoostAppName("   "))
        XCTAssertNil(Search.normalizedBoostAppName("S"), "single character names are too ambiguous")
        XCTAssertEqual(Search.normalizedBoostAppName("  Slack \n"), "slack")
        XCTAssertEqual(Search.normalizedBoostAppName("Slack Desktop"), "slack desktop")
        XCTAssertEqual(Search.normalizedBoostAppName("Xx"), "xx")
    }

    func testNormalizedBoostAppNameIgnoresBrowsers() {
        for browser in ["Safari", "Google Chrome", "Chrome", "Arc", "Firefox", "Brave Browser", "Microsoft Edge", "Vivaldi", "Opera", " SAFARI "] {
            XCTAssertNil(Search.normalizedBoostAppName(browser), browser)
        }
    }

    func testNormalizedBoostAppNameIgnoresSystemApps() {
        for app in ["Finder", "Dieuthyno", "BoringNotch", "boring.notch", "loginwindow", "System Settings", "System Preferences", "Spotlight"] {
            XCTAssertNil(Search.normalizedBoostAppName(app), app)
        }
    }

    func testIsBrowserAppName() {
        XCTAssertTrue(Search.isBrowserAppName("Safari"))
        XCTAssertTrue(Search.isBrowserAppName("Safari Technology Preview"))
        XCTAssertTrue(Search.isBrowserAppName(" Google Chrome "))
        XCTAssertTrue(Search.isBrowserAppName("ARC"))
        XCTAssertTrue(Search.isBrowserAppName("Brave Browser"))
        XCTAssertFalse(Search.isBrowserAppName("Slack"))
        XCTAssertFalse(Search.isBrowserAppName("Finder"), "system apps are ignored but are not browsers")
        XCTAssertFalse(Search.isBrowserAppName(""))
        XCTAssertFalse(Search.isBrowserAppName(nil))
    }

    func testIgnoredContextAppsIsTheUnionOfBrowsersAndSystemApps() {
        XCTAssertEqual(Search.ignoredContextApps, Search.knownBrowserNames.union(Search.nonBrowserIgnoredApps))
        XCTAssertTrue(Search.knownBrowserNames.isDisjoint(with: Search.nonBrowserIgnoredApps))
    }

    func testNormalizedBrowserHost() {
        XCTAssertEqual(Search.normalizedBrowserHost("WWW.Example.com "), "example.com")
        XCTAssertEqual(Search.normalizedBrowserHost("Sub.Example.com"), "sub.example.com")
        XCTAssertEqual(Search.normalizedBrowserHost("example.com"), "example.com")
        XCTAssertNil(Search.normalizedBrowserHost(nil))
        XCTAssertNil(Search.normalizedBrowserHost(""))
        XCTAssertNil(Search.normalizedBrowserHost("   "))
        XCTAssertNil(Search.normalizedBrowserHost("www."), "a bare www. prefix leaves no host")
    }

    // MARK: primaryDomainLabel / isSubsequence / titleWords

    func testPrimaryDomainLabel() {
        XCTAssertEqual(Search.primaryDomainLabel("github.com"), "github")
        XCTAssertEqual(Search.primaryDomainLabel("www.example.com"), "example")
        XCTAssertEqual(Search.primaryDomainLabel("mail.google.com"), "google")
        XCTAssertEqual(Search.primaryDomainLabel("a.b.c.example.com"), "example")
        XCTAssertEqual(Search.primaryDomainLabel("EXAMPLE.ORG"), "example")
    }

    func testPrimaryDomainLabelStripsLoginStylePrefixes() {
        XCTAssertEqual(Search.primaryDomainLabel("app.slack.com"), "slack")
        XCTAssertEqual(Search.primaryDomainLabel("accounts.google.com"), "google")
        XCTAssertEqual(Search.primaryDomainLabel("Auth.Example.io"), "example")
        XCTAssertEqual(Search.primaryDomainLabel("sso.company.net"), "company")
    }

    func testPrimaryDomainLabelHandlesSecondLevelTLDs() {
        XCTAssertEqual(Search.primaryDomainLabel("example.co.uk"), "example")
        XCTAssertEqual(Search.primaryDomainLabel("login.example.co.uk"), "example")
        XCTAssertEqual(Search.primaryDomainLabel("shop.example.com.au"), "example")
        XCTAssertEqual(Search.primaryDomainLabel("uni.ac.nz"), "uni")
    }

    func testPrimaryDomainLabelKeepsANameThatLooksLikeAPrefix() {
        XCTAssertEqual(Search.primaryDomainLabel("web.de"), "web")
        XCTAssertEqual(Search.primaryDomainLabel("id.me"), "id")
        XCTAssertEqual(Search.primaryDomainLabel("my.com.au"), "my")
    }

    func testPrimaryDomainLabelIgnoresIPAddresses() {
        XCTAssertNil(Search.primaryDomainLabel("192.168.1.1"))
        XCTAssertNil(Search.primaryDomainLabel("10.0.1.20"))
        XCTAssertNil(Search.primaryDomainLabel("fe80::1"))
    }

    func testExtractHostStripsUpperCaseWWW() {
        XCTAssertEqual(Search.extractHost(from: "WWW.Example.com")?.lowercased(), "example.com")
    }

    func testPrimaryDomainLabelOfBareHostAndEmpty() {
        XCTAssertEqual(Search.primaryDomainLabel("localhost"), "localhost")
        XCTAssertNil(Search.primaryDomainLabel(""))
        XCTAssertNil(Search.primaryDomainLabel("..."))
    }

    func testIsSubsequence() {
        XCTAssertTrue(Search.isSubsequence("abc", in: "aXbXc"))
        XCTAssertTrue(Search.isSubsequence("gml", in: "gmail"))
        XCTAssertTrue(Search.isSubsequence("abc", in: "abc"))
        XCTAssertTrue(Search.isSubsequence("", in: "anything"))
        XCTAssertTrue(Search.isSubsequence("", in: ""))
        XCTAssertFalse(Search.isSubsequence("abc", in: "acb"))
        XCTAssertFalse(Search.isSubsequence("a", in: ""))
        XCTAssertFalse(Search.isSubsequence("abcd", in: "abc"))
        XCTAssertFalse(Search.isSubsequence("aa", in: "a"))
    }

    func testTitleWords() {
        XCTAssertEqual(Search.titleWords("git hub-work_account 2"), ["git", "hub", "work", "account", "2"])
        XCTAssertEqual(Search.titleWords("  "), [])
        XCTAssertEqual(Search.titleWords(""), [])
    }

    // MARK: ProtonPassSearchDocument

    func testDocumentPrecomputesSearchFields() {
        let doc = makeDoc(
            title: "Git Hub",
            username: "Octo",
            summary: "Work Account",
            urls: ["https://www.GitHub.com/a", "github.com", "https://gist.github.com", ""]
        )

        XCTAssertTrue(doc.isLogin)
        XCTAssertEqual(ProtonPassSearchDocument.loginTypeKey, "login")
        XCTAssertEqual(doc.searchTitle, "git hub")
        XCTAssertEqual(doc.searchTitleWords, ["git", "hub"])
        XCTAssertEqual(doc.searchTitleCompact, "github")
        XCTAssertEqual(doc.searchHosts, ["github.com", "gist.github.com"], "hosts are lowercased, www-stripped and de-duplicated")
        XCTAssertEqual(doc.searchPrimaryHost, "github.com")
        XCTAssertEqual(doc.searchDomainLabels, ["github", "github"])
        XCTAssertEqual(doc.searchSubtitleFields, ["octo", "work account", "github.com", "gist.github.com"])
    }

    func testDocumentWithoutUrlsAndNonLogin() {
        let doc = makeDoc(title: "Secret Note", type: "note")
        XCTAssertFalse(doc.isLogin)
        XCTAssertEqual(doc.searchPrimaryHost, "")
        XCTAssertTrue(doc.searchHosts.isEmpty)
        XCTAssertTrue(doc.searchDomainLabels.isEmpty)
        XCTAssertTrue(doc.searchSubtitleFields.isEmpty)
    }

    // MARK: browserHostBoost

    func testBrowserHostBoostTiers() {
        let doc = makeDoc(title: "GitHub", urls: ["https://github.com/login"])

        XCTAssertEqual(Search.browserHostBoost(for: doc, normalizedHost: "github.com"), 600, "exact host")
        XCTAssertEqual(Search.browserHostBoost(for: doc, normalizedHost: "gist.github.com"), 480, "sub-domain of the saved host")
        XCTAssertEqual(Search.browserHostBoost(for: doc, normalizedHost: "login.github.com"), 480)
        XCTAssertEqual(Search.browserHostBoost(for: doc, normalizedHost: "github.io"), 260, "same registrable label")
        XCTAssertEqual(Search.browserHostBoost(for: doc, normalizedHost: "github.co.uk"), 260)
        XCTAssertEqual(Search.browserHostBoost(for: doc, normalizedHost: "gitlab.com"), 0)
        XCTAssertEqual(Search.browserHostBoost(for: doc, normalizedHost: "evilgithub.com"), 0, "suffix match must be on a dot boundary")
    }

    func testBrowserHostBoostForParentDomainOfSavedHost() {
        let doc = makeDoc(title: "Work", urls: ["https://app.github.com"])
        XCTAssertEqual(Search.browserHostBoost(for: doc, normalizedHost: "github.com"), 480)
    }

    func testBrowserHostBoostIsZeroWithoutContext() {
        let doc = makeDoc(title: "GitHub", urls: ["https://github.com"])
        XCTAssertEqual(Search.browserHostBoost(for: doc, normalizedHost: nil), 0)
        XCTAssertEqual(Search.browserHostBoost(for: doc, normalizedHost: ""), 0)

        let noUrls = makeDoc(title: "GitHub")
        XCTAssertEqual(Search.browserHostBoost(for: noUrls, normalizedHost: "github.com"), 0)
    }

    func testBrowserHostBoostIsZeroForNonLoginItems() {
        let note = makeDoc(title: "GitHub", type: "note", urls: ["https://github.com"])
        let card = makeDoc(title: "GitHub", type: "credit_card", urls: ["https://github.com"])
        XCTAssertEqual(Search.browserHostBoost(for: note, normalizedHost: "github.com"), 0)
        XCTAssertEqual(Search.browserHostBoost(for: card, normalizedHost: "github.com"), 0)
    }

    func testBrowserHostBoostPicksBestOfMultipleHosts() {
        let doc = makeDoc(title: "Multi", urls: ["https://a.example.com", "https://b.org", "https://github.com"])
        XCTAssertEqual(Search.browserHostBoost(for: doc, normalizedHost: "b.org"), 600)
        XCTAssertEqual(Search.browserHostBoost(for: doc, normalizedHost: "x.b.org"), 480)
        XCTAssertEqual(Search.browserHostBoost(for: doc, normalizedHost: "example.net"), 260)
    }

    // MARK: frontmostAppBoost

    func testFrontmostAppBoostExactMatches() {
        let slack = makeDoc(title: "Slack", urls: ["https://app.slack.com"])
        XCTAssertEqual(Search.frontmostAppBoost(for: slack, normalizedAppName: "slack"), 240)
        XCTAssertEqual(Search.frontmostAppBoost(for: slack, normalizedAppName: "slack desktop"), 240)
        XCTAssertEqual(Search.frontmostAppBoost(for: slack, normalizedAppName: "slack app"), 240)

        let docs = makeDoc(title: "Google Docs")
        XCTAssertEqual(Search.frontmostAppBoost(for: docs, normalizedAppName: "google docs"), 240)
        XCTAssertEqual(Search.frontmostAppBoost(for: docs, normalizedAppName: "googledocs"), 240, "compact title match")

        let onePassword = makeDoc(title: "1Password")
        XCTAssertEqual(Search.frontmostAppBoost(for: onePassword, normalizedAppName: "1password"), 240)
    }

    func testFrontmostAppBoostMatchesPrimaryDomainLabel() {
        let doc = makeDoc(title: "Work chat", urls: ["https://app.slack.com"])
        XCTAssertEqual(Search.frontmostAppBoost(for: doc, normalizedAppName: "slack"), 240)
    }

    func testFrontmostAppBoostPartialMatches() {
        XCTAssertEqual(Search.frontmostAppBoost(for: makeDoc(title: "Slack Workspace"), normalizedAppName: "slack"), 140, "title word")
        XCTAssertEqual(Search.frontmostAppBoost(for: makeDoc(title: "Figma"), normalizedAppName: "fig"), 140, "title prefix")
        XCTAssertEqual(Search.frontmostAppBoost(for: makeDoc(title: "My Notion Notes"), normalizedAppName: "notion"), 140)
        XCTAssertEqual(Search.frontmostAppBoost(for: makeDoc(title: "Work Chat", urls: ["https://slackhq.com"]), normalizedAppName: "slack"), 140, "domain label prefix")
    }

    func testFrontmostAppBoostRequiresThreeCharactersForSubstringMatches() {
        XCTAssertEqual(Search.frontmostAppBoost(for: makeDoc(title: "Figma"), normalizedAppName: "ig"), 0)
        XCTAssertEqual(Search.frontmostAppBoost(for: makeDoc(title: "Figma"), normalizedAppName: "fi"), 140, "two characters still match a title prefix")
    }

    func testFrontmostAppBoostIsZeroWhenUnrelatedOrWithoutContext() {
        let doc = makeDoc(title: "Slack", urls: ["https://app.slack.com"])
        XCTAssertEqual(Search.frontmostAppBoost(for: doc, normalizedAppName: "zoom"), 0)
        XCTAssertEqual(Search.frontmostAppBoost(for: doc, normalizedAppName: nil), 0)
        XCTAssertEqual(Search.frontmostAppBoost(for: doc, normalizedAppName: ""), 0)
    }

    func testFrontmostAppBoostIsZeroForNonLoginItems() {
        let note = makeDoc(title: "Slack", type: "note")
        XCTAssertEqual(Search.frontmostAppBoost(for: note, normalizedAppName: "slack"), 0)
    }

    // MARK: matchScore

    func testMatchScoreTiers() {
        XCTAssertEqual(score(makeDoc(title: "GitHub"), query: "github"), 1000 + 60, "exact title")
        XCTAssertEqual(score(makeDoc(title: "GitHub"), query: "GITHUB"), 1060, "queries are case-insensitive")
        XCTAssertEqual(score(makeDoc(title: "GitHub"), query: "git"), 650 + 60, "title prefix")
        XCTAssertEqual(score(makeDoc(title: "My GitHub Notes"), query: "git"), 450 + 60, "title word prefix")
        XCTAssertEqual(score(makeDoc(title: "MyGitHub"), query: "hub"), 320 + 60, "title contains")
        XCTAssertEqual(score(makeDoc(title: "Mail", username: "GitHub@Example.com"), query: "github"), 210 + 40, "subtitle field")
        XCTAssertEqual(score(makeDoc(title: "Bank", blob: "savings account"), query: "savings"), 130 + 20, "search blob")
    }

    func testMatchScoreHostTiers() {
        let doc = makeDoc(title: "Zed", urls: ["https://example.com"])
        XCTAssertEqual(score(doc, query: "example.com"), 1000 + 40, "exact host")
        XCTAssertEqual(score(doc, query: "exam"), 650 + 40, "host prefix")
    }

    func testMatchScoreFuzzyAndMultiToken() {
        let doc = makeDoc(title: "GitHub", username: "octocat")
        XCTAssertEqual(score(doc, query: "gh hb"), 16, "two fuzzy subsequence tokens")
        XCTAssertEqual(score(doc, query: "git hub"), 120)
        XCTAssertEqual(score(doc, query: "hub git"), 120)
        XCTAssertEqual(score(doc, query: "git octo"), 60 + 40)
        XCTAssertNil(score(doc, query: "git zzz"), "every token must match")
        XCTAssertNil(score(doc, query: "hg"), "not a subsequence of the title")
        XCTAssertNil(score(makeDoc(title: "Mail"), query: "z"), "single characters are never fuzzy-matched")
        XCTAssertNil(score(doc, query: "zzz"))
    }

    func testMatchScoreBoosts() {
        let plain = makeDoc(title: "GitHub")
        XCTAssertEqual(score(plain, query: "github"), 1060)

        XCTAssertEqual(score(makeDoc(title: "GitHub", pinned: true), query: "github"), 1060 + 35)

        XCTAssertEqual(score(plain, query: "github", recentRank: 0), 1060 + 80)
        XCTAssertEqual(score(plain, query: "github", recentRank: 1), 1060 + 72)
        XCTAssertEqual(score(plain, query: "github", recentRank: 3), 1060 + 56)
        XCTAssertEqual(score(plain, query: "github", recentRank: 10), 1060)
        XCTAssertEqual(score(plain, query: "github", recentRank: 11), 1060)

        XCTAssertEqual(score(plain, query: "github", app: "github"), 1060 + 240 / 2)

        let withUrl = makeDoc(title: "GitHub", urls: ["https://github.com"])
        XCTAssertEqual(score(withUrl, query: "github", browserHost: "github.com"), 1060 + 600 / 3)
        XCTAssertEqual(score(withUrl, query: "github", browserHost: "WWW.GitHub.com"), 1060 + 600 / 3, "browser host is normalized")
        XCTAssertEqual(score(withUrl, query: "github", browserHost: "gist.github.com"), 1060 + 480 / 3)
        XCTAssertEqual(score(withUrl, query: "github", app: "github", browserHost: "github.com"), 1060 + 120 + 200)
    }

    // MARK: filterAndRank: filtering

    private var filterDocs: [ProtonPassSearchDocument] {
        [
            makeDoc(id: "github", title: "GitHub", type: "login", shareId: "v1"),
            makeDoc(id: "gitlab", title: "GitLab", type: "login", shareId: "v1"),
            makeDoc(id: "notes", title: "Notes", type: "note", shareId: "v2"),
            makeDoc(id: "shared", title: "Shared Login", type: "login", shareId: "v3", sharedWithMe: true),
            makeDoc(id: "visa", title: "Visa", type: "credit_card", shareId: "v1", pinned: true),
        ]
    }

    func testNoFiltersReturnsEverything() {
        XCTAssertEqual(rank(filterDocs), ["visa", "github", "gitlab", "notes", "shared"])
        XCTAssertEqual(rank([]), [])
    }

    func testTypeFilter() {
        XCTAssertEqual(rank(filterDocs, types: ["login"]), ["github", "gitlab", "shared"])
        XCTAssertEqual(rank(filterDocs, types: ["note", "credit_card"]), ["visa", "notes"])
        XCTAssertEqual(rank(filterDocs, types: ["alias"]), [])
        XCTAssertEqual(rank(filterDocs, types: []), [])
    }

    func testVaultFilter() {
        XCTAssertEqual(rank(filterDocs, vault: "v1"), ["visa", "github", "gitlab"])
        XCTAssertEqual(rank(filterDocs, vault: "v2"), ["notes"])
        XCTAssertEqual(rank(filterDocs, vault: "v-unknown"), [])
    }

    func testSharedWithMeVaultFilterIgnoresShareId() {
        XCTAssertEqual(Search.sharedWithMeVaultID, "__shared_with_me__")
        XCTAssertEqual(rank(filterDocs, vault: Search.sharedWithMeVaultID), ["shared"])
        XCTAssertEqual(rank(filterDocs, vault: "v3"), ["shared"])
    }

    func testTypeAndVaultFiltersCombine() {
        XCTAssertEqual(rank(filterDocs, types: ["login"], vault: "v1"), ["github", "gitlab"])
        XCTAssertEqual(rank(filterDocs, types: ["note"], vault: "v1"), [])
        XCTAssertEqual(rank(filterDocs, types: ["login"], vault: Search.sharedWithMeVaultID), ["shared"])
    }

    func testFiltersApplyToQueriesToo() {
        XCTAssertEqual(rank(filterDocs, query: "git", vault: "v1"), ["github", "gitlab"])
        XCTAssertEqual(rank(filterDocs, query: "git", types: ["note"]), [])
        XCTAssertEqual(rank(filterDocs, query: "visa", types: ["login"]), [])
    }

    func testWhitespaceOnlyQueryIsTreatedAsEmpty() {
        XCTAssertEqual(rank(filterDocs, query: "  \n "), rank(filterDocs))
    }

    // MARK: filterAndRank: empty-query ordering

    private var orderDocs: [ProtonPassSearchDocument] {
        [
            makeDoc(id: "alpha", title: "Alpha"),
            makeDoc(id: "beta", title: "Beta"),
            makeDoc(id: "gamma", title: "Gamma", pinned: true),
            makeDoc(id: "delta", title: "Delta", urls: ["https://delta.example.com"]),
        ]
    }

    func testEmptyQueryFallsBackToPinnedThenTitle() {
        XCTAssertEqual(rank(orderDocs), ["gamma", "alpha", "beta", "delta"])
        XCTAssertEqual(rank(orderDocs.reversed()), ["gamma", "alpha", "beta", "delta"])
    }

    func testEmptyQueryRecencyBeatsPinnedAndTitle() {
        XCTAssertEqual(rank(orderDocs, recent: ["beta"]), ["beta", "gamma", "alpha", "delta"])
        XCTAssertEqual(rank(orderDocs, recent: ["gamma", "beta"]), ["gamma", "beta", "alpha", "delta"])
        XCTAssertEqual(rank(orderDocs, recent: ["beta", "gamma"]), ["beta", "gamma", "alpha", "delta"])
        XCTAssertEqual(rank(orderDocs, recent: ["unknown-id", "delta"]), ["delta", "gamma", "alpha", "beta"])
    }

    func testEmptyQueryDuplicateRecentIDsUseFirstOccurrence() {
        XCTAssertEqual(rank(orderDocs, recent: ["beta", "alpha", "beta"]), ["beta", "alpha", "gamma", "delta"])
    }

    func testEmptyQueryBrowserHostBoostBeatsRecency() {
        XCTAssertEqual(rank(orderDocs, recent: ["beta"], browserHost: "delta.example.com"), ["delta", "beta", "gamma", "alpha"])
        XCTAssertEqual(rank(orderDocs, recent: ["beta"], browserHost: " WWW.Delta.Example.com "), ["delta", "beta", "gamma", "alpha"])
        XCTAssertEqual(rank(orderDocs, browserHost: "other.example.com"), ["delta", "gamma", "alpha", "beta"], "sub-domain or sibling hosts still boost")
    }

    func testEmptyQueryFrontmostAppBoost() {
        XCTAssertEqual(rank(orderDocs, app: "Alpha"), ["alpha", "gamma", "beta", "delta"])
        XCTAssertEqual(rank(orderDocs, recent: ["beta"], app: "  ALPHA  "), ["alpha", "beta", "gamma", "delta"])
    }

    func testEmptyQueryIgnoresBrowserAndSystemAppNames() {
        let docs = [
            makeDoc(id: "zed", title: "Zed Safari"),
            makeDoc(id: "alpha", title: "Alpha"),
        ]
        XCTAssertEqual(rank(docs, app: "Safari"), ["alpha", "zed"], "browser app names must not boost by title")
        XCTAssertEqual(rank(docs, app: "Finder"), ["alpha", "zed"])
    }

    func testEmptyQueryAppAndHostBoostsOnlyApplyToLogins() {
        let docs = [
            makeDoc(id: "note", title: "Alpha Note", type: "note", urls: ["https://alpha.test"]),
            makeDoc(id: "login", title: "Zulu", urls: ["https://zulu.org"]),
        ]
        XCTAssertEqual(rank(docs, app: "alpha note", browserHost: "alpha.test"), ["note", "login"], "alphabetical, no boost")
        XCTAssertEqual(rank(docs, browserHost: "zulu.org"), ["login", "note"])
    }

    // MARK: filterAndRank: query ranking

    func testQueryRanksExactThenWordPrefixThenSubtitle() {
        let docs = [
            makeDoc(id: "g3", title: "Mail", username: "github@example.com"),
            makeDoc(id: "g2", title: "My GitHub Notes"),
            makeDoc(id: "g1", title: "GitHub", username: "octocat", urls: ["https://github.com"]),
            makeDoc(id: "other", title: "Unrelated"),
        ]
        XCTAssertEqual(rank(docs, query: "github"), ["g1", "g2", "g3"])
        XCTAssertEqual(rank(docs, query: "GitHub"), ["g1", "g2", "g3"])
        XCTAssertEqual(rank(docs, query: "  github  "), ["g1", "g2", "g3"])
    }

    func testQueryWithNoMatchesReturnsEmpty() {
        XCTAssertEqual(rank(orderDocs, query: "zzzz"), [])
    }

    func testQueryMatchesOnBlobOnly() {
        let docs = [
            makeDoc(id: "bank", title: "Bank", blob: "savings account"),
            makeDoc(id: "mail", title: "Mail"),
        ]
        XCTAssertEqual(rank(docs, query: "savings"), ["bank"])
    }

    func testQueryFuzzyMatchOnTitle() {
        let docs = [
            makeDoc(id: "github", title: "GitHub"),
            makeDoc(id: "mail", title: "Mail"),
        ]
        XCTAssertEqual(rank(docs, query: "gh hb"), ["github"])
        XCTAssertEqual(rank(docs, query: "gthb"), ["github"])
    }

    func testQueryTiesAreBrokenByTitle() {
        let docs = [
            makeDoc(id: "two", title: "Alpha Two"),
            makeDoc(id: "one", title: "Alpha One"),
            makeDoc(id: "lower", title: "alpha Middle"),
        ]
        // All three score identically (title prefix); "alpha Middle" < "Alpha One" < "Alpha Two" case-insensitively.
        XCTAssertEqual(rank(docs, query: "alpha"), ["lower", "one", "two"])
    }

    func testQueryRecencyAndPinnedBoostsReorderTies() {
        let docs = [
            makeDoc(id: "one", title: "Alpha One"),
            makeDoc(id: "two", title: "Alpha Two"),
        ]
        XCTAssertEqual(rank(docs, query: "alpha"), ["one", "two"])
        XCTAssertEqual(rank(docs, query: "alpha", recent: ["two"]), ["two", "one"])

        let pinned = [
            makeDoc(id: "one", title: "Alpha One"),
            makeDoc(id: "two", title: "Alpha Two", pinned: true),
        ]
        XCTAssertEqual(rank(pinned, query: "alpha"), ["two", "one"])
        XCTAssertEqual(rank(pinned, query: "alpha", recent: ["one"]), ["one", "two"], "recency (+80) outweighs pinned (+35)")
    }

    func testQueryBrowserHostAndAppBoostsReorderResults() {
        let docs = [
            makeDoc(id: "personal", title: "Example Personal", urls: ["https://example.com"]),
            makeDoc(id: "work", title: "Example Work", urls: ["https://work.example.org"]),
        ]
        XCTAssertEqual(rank(docs, query: "example"), ["personal", "work"])
        XCTAssertEqual(rank(docs, query: "example", browserHost: "work.example.org"), ["work", "personal"])
        XCTAssertEqual(rank(docs, query: "example", app: "Example Work"), ["work", "personal"])
    }

    func testFilterAndRankWorksWithArbitraryElementTypes() {
        struct Row { let name: String; let doc: ProtonPassSearchDocument }
        let rows = [
            Row(name: "second", doc: makeDoc(id: "b", title: "Bravo")),
            Row(name: "first", doc: makeDoc(id: "a", title: "Alpha")),
            Row(name: "hidden", doc: makeDoc(id: "n", title: "Note", type: "note")),
        ]
        let result = Search.filterAndRank(
            rows,
            document: { $0.doc },
            query: "",
            allowedTypeKeys: ["login"],
            vaultShareId: nil,
            recentIDs: [],
            frontmostAppName: nil
        )
        XCTAssertEqual(result.map(\.name), ["first", "second"])
    }
}
