//
//  ProtonPassTOTPGenerator.swift
//  DieuthynoCore
//
//  Pure RFC 6238 TOTP generation, `otpauth://` parsing and RFC 4648 Base32 decoding for Proton Pass.
//

import CryptoKit
import Foundation

// MARK: - Native CryptoKit RFC 6238 TOTP Generator

public struct TOTPCodeSnapshot: Equatable, Sendable {
    public let code: String
    public let remainingSeconds: Int
    public let period: Int

    public init(code: String, remainingSeconds: Int, period: Int) {
        self.code = code
        self.remainingSeconds = remainingSeconds
        self.period = period
    }

    public var progress: Double {
        guard period > 0 else { return 0 }
        return Double(remainingSeconds) / Double(period)
    }

    public var formattedCode: String {
        if code.count == 6 {
            let mid = code.index(code.startIndex, offsetBy: 3)
            return "\(code[..<mid]) \(code[mid...])"
        } else if code.count == 8 {
            let mid = code.index(code.startIndex, offsetBy: 4)
            return "\(code[..<mid]) \(code[mid...])"
        }
        return code
    }
}

public enum TOTPGenerator {
    public enum Algorithm: Equatable, Hashable, Sendable {
        case sha1
        case sha256
        case sha512
    }

    public struct Parameters: Equatable, Hashable, Sendable {
        public let secret: Data
        public let algorithm: Algorithm
        public let digits: Int
        public let period: Int

        public init(secret: Data, algorithm: Algorithm, digits: Int, period: Int) {
            self.secret = secret
            self.algorithm = algorithm
            self.digits = digits
            self.period = period
        }
    }

    /// Base32 (RFC 4648) lookup keyed by ASCII uppercase byte, built once.
    private static let base32Lookup: [UInt8: UInt8] = {
        var table: [UInt8: UInt8] = [:]
        for (idx, byte) in Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ234567".utf8).enumerated() {
            table[byte] = UInt8(idx)
        }
        return table
    }()

    public static func parse(uriOrSecret: String) -> Parameters? {
        let trimmed = uriOrSecret.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        if trimmed.lowercased().hasPrefix("otpauth://") {
            // Only time-based codes are supported; `otpauth://hotp/...` (counter based) is rejected.
            guard let components = URLComponents(string: trimmed),
                  components.host?.lowercased() == "totp" else {
                return nil
            }
            let items = components.queryItems ?? []
            var query: [String: String] = [:]
            for item in items {
                if let val = item.value {
                    query[item.name.lowercased()] = val
                }
            }

            guard let secretStr = query["secret"],
                  let secretData = base32Decode(secretStr),
                  !secretData.isEmpty else {
                return nil
            }

            let algo = normalizedAlgorithm(query["algorithm"])

            let digits = min(max(Int(query["digits"] ?? "") ?? 6, 4), 10)

            // Missing or non-numeric periods default to 30s; an explicit zero / negative period is invalid.
            let period: Int
            if let rawPeriod = query["period"], let parsedPeriod = Int(rawPeriod.trimmingCharacters(in: .whitespaces)) {
                guard parsedPeriod > 0 else { return nil }
                period = parsedPeriod
            } else {
                period = 30
            }

            return Parameters(secret: secretData, algorithm: algo, digits: digits, period: period)
        }

        // Raw base32 secret fallback
        if let secretData = base32Decode(trimmed), !secretData.isEmpty {
            return Parameters(secret: secretData, algorithm: .sha1, digits: 6, period: 30)
        }

        return nil
    }

    /// Maps `SHA1`, `SHA-1`, `sha-256`, `SHA512`... (any case, optional hyphen) to an algorithm; unknown values use SHA-1.
    public static func normalizedAlgorithm(_ raw: String?) -> Algorithm {
        let key = (raw ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .uppercased()
            .replacingOccurrences(of: "-", with: "")
            .replacingOccurrences(of: "_", with: "")
        switch key {
        case "SHA256": return .sha256
        case "SHA512": return .sha512
        default: return .sha1
        }
    }

    public static func generate(uriOrSecret: String, at date: Date = Date()) -> TOTPCodeSnapshot? {
        guard let params = parse(uriOrSecret: uriOrSecret) else { return nil }
        return generate(parameters: params, at: date)
    }

    public static func generate(parameters: Parameters, at date: Date = Date()) -> TOTPCodeSnapshot {
        // Directly constructed parameters may carry an invalid period; never divide by zero.
        let period = parameters.period > 0 ? parameters.period : 30
        let epoch = Int(date.timeIntervalSince1970)
        let counter = UInt64(max(0, epoch / period))
        let elapsed = ((epoch % period) + period) % period
        let remaining = period - elapsed

        var bigEndianCounter = counter.bigEndian
        let counterData = Data(bytes: &bigEndianCounter, count: MemoryLayout<UInt64>.size)
        let key = SymmetricKey(data: parameters.secret)

        let hashBytes: [UInt8]
        switch parameters.algorithm {
        case .sha1:
            let mac = HMAC<Insecure.SHA1>.authenticationCode(for: counterData, using: key)
            hashBytes = Array(mac)
        case .sha256:
            let mac = HMAC<SHA256>.authenticationCode(for: counterData, using: key)
            hashBytes = Array(mac)
        case .sha512:
            let mac = HMAC<SHA512>.authenticationCode(for: counterData, using: key)
            hashBytes = Array(mac)
        }

        let offset = Int((hashBytes.last ?? 0) & 0x0F)
        let truncated: UInt32
        if offset + 3 < hashBytes.count {
            let b0 = UInt32(hashBytes[offset] & 0x7F) << 24
            let b1 = UInt32(hashBytes[offset + 1]) << 16
            let b2 = UInt32(hashBytes[offset + 2]) << 8
            let b3 = UInt32(hashBytes[offset + 3])
            truncated = b0 | b1 | b2 | b3
        } else {
            truncated = 0
        }

        var modulus: UInt64 = 1
        for _ in 0..<parameters.digits {
            modulus *= 10
        }
        let numericCode = UInt64(truncated) % modulus
        let formatted = String(format: "%0\(parameters.digits)llu", numericCode)

        return TOTPCodeSnapshot(code: formatted, remainingSeconds: remaining, period: period)
    }

    public static func base32Decode(_ input: String) -> Data? {
        let cleaned = input
            .uppercased()
            .replacingOccurrences(of: "=", with: "")
            .filter { !$0.isWhitespace && $0 != "-" }

        guard !cleaned.isEmpty else { return nil }

        var output = Data()
        var buffer: UInt32 = 0
        var bitsLeft = 0

        for byteValue in cleaned.utf8 {
            guard let val = base32Lookup[byteValue] else { return nil }
            buffer = (buffer << 5) | UInt32(val)
            bitsLeft += 5

            if bitsLeft >= 8 {
                bitsLeft -= 8
                let byte = UInt8((buffer >> bitsLeft) & 0xFF)
                output.append(byte)
            }
        }

        return output
    }
}

// MARK: - Cached CLI Fallback TOTP

public struct CachedFallbackTOTP: Equatable, Hashable, Sendable {
    public let code: String
    public let expiresAt: Date

    public init(code: String, expiresAt: Date) {
        self.code = code
        self.expiresAt = expiresAt
    }

    public func isValid(at date: Date = Date()) -> Bool {
        date < expiresAt
    }
}
