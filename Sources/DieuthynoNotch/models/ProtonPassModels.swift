//
//  ProtonPassModels.swift
//  boringNotch
//

import Foundation
import DieuthynoCore
import SwiftUI

// MARK: - DieuthynoCore Algorithm Aliases

// The pure TOTP / generator algorithms live in `DieuthynoCore/ProtonPass`. These module-wide aliases keep
// existing call sites in DieuthynoNotch (which do not all import DieuthynoCore) compiling unchanged.
typealias TOTPGenerator = DieuthynoCore.TOTPGenerator
typealias TOTPCodeSnapshot = DieuthynoCore.TOTPCodeSnapshot
typealias CachedFallbackTOTP = DieuthynoCore.CachedFallbackTOTP
typealias ProtonPassGenerator = DieuthynoCore.ProtonPassGenerator

// MARK: - Item Types

enum ProtonPassItemType: String, CaseIterable, Identifiable, Codable, Hashable, Sendable {
    case login
    case creditCard = "credit_card"
    case note
    case alias
    case identity
    case wifi
    case sshKey = "ssh_key"
    case custom

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .login: return "Login"
        case .creditCard: return "Card"
        case .note: return "Note"
        case .alias: return "Alias"
        case .identity: return "Identity"
        case .wifi: return "Wi-Fi"
        case .sshKey: return "SSH Key"
        case .custom: return "Custom"
        }
    }

    var pluralName: String {
        switch self {
        case .login: return "Logins"
        case .creditCard: return "Cards"
        case .note: return "Notes"
        case .alias: return "Aliases"
        case .identity: return "Identities"
        case .wifi: return "Wi-Fi"
        case .sshKey: return "SSH"
        case .custom: return "Custom"
        }
    }

    var iconName: String {
        switch self {
        case .login: return "key.fill"
        case .creditCard: return "creditcard.fill"
        case .note: return "doc.text.fill"
        case .alias: return "at"
        case .identity: return "person.text.rectangle.fill"
        case .wifi: return "wifi"
        case .sshKey: return "terminal.fill"
        case .custom: return "square.grid.2x2.fill"
        }
    }

    var accentColor: Color {
        switch self {
        case .login: return Color(red: 0.48, green: 0.36, blue: 1.0)
        case .creditCard: return Color(red: 0.35, green: 0.78, blue: 0.65)
        case .note: return Color(red: 0.94, green: 0.76, blue: 0.36)
        case .alias: return Color(red: 0.38, green: 0.72, blue: 0.98)
        case .identity: return Color(red: 0.92, green: 0.52, blue: 0.66)
        case .wifi: return Color(red: 0.44, green: 0.84, blue: 0.92)
        case .sshKey: return Color(red: 0.70, green: 0.62, blue: 0.96)
        case .custom: return Color(red: 0.74, green: 0.74, blue: 0.80)
        }
    }
}

enum ProtonPassFilterCategory: String, CaseIterable, Identifiable, Sendable {
    case all
    case login
    case creditCard
    case note
    case alias
    case identity
    case other

    var id: String { rawValue }

    var label: String {
        switch self {
        case .all: return "All"
        case .login: return "Logins"
        case .creditCard: return "Cards"
        case .note: return "Notes"
        case .alias: return "Aliases"
        case .identity: return "IDs"
        case .other: return "Other"
        }
    }

    func matches(_ type: ProtonPassItemType) -> Bool {
        switch self {
        case .all: return true
        case .login: return type == .login
        case .creditCard: return type == .creditCard
        case .note: return type == .note
        case .alias: return type == .alias
        case .identity: return type == .identity
        case .other: return type == .wifi || type == .sshKey || type == .custom
        }
    }
}

// MARK: - Core Models

struct ProtonPassVault: Identifiable, Hashable, Sendable {
    let shareId: String
    let name: String
    let itemCount: Int?
    var lastUpdated: Date? = nil

    var id: String { shareId }

    /// Menu label such as `Personal (12)`; the count is omitted when the CLI did not report one.
    var menuLabel: String {
        guard let itemCount else { return name }
        return "\(name) (\(itemCount))"
    }
}

struct ProtonPassExtraField: Identifiable, Hashable, Sendable {
    enum Kind: String, Hashable, Sendable {
        case text
        case hidden
        case totp
        case date
    }

    let id: String
    let name: String
    let value: String
    let kind: Kind
    let section: String?
}

struct ProtonPassItem: Identifiable, Hashable, Sendable {
    let shareId: String
    let itemId: String
    let title: String
    let type: ProtonPassItemType
    let vaultName: String

    // Login summary fields
    let username: String?
    let email: String?
    let urls: [String]
    let hasTotp: Bool
    let hasPassword: Bool
    let hasNote: Bool

    // Non-login summary / searchable snippet
    let summary: String?
    /// Lowercased, non-secret metadata only (never passwords, note bodies, keys or card numbers).
    let searchBlob: String
    let modifiedAt: Date?
    let pinned: Bool
    let sharedWithMe: Bool

    // Extra metadata (present when the CLI reports it)
    let isFavorite: Bool
    let hasPasskey: Bool
    let attachmentCount: Int

    /// Precomputed once at construction (pure `DieuthynoCore` search metadata) so per-keystroke ranking never
    /// re-lowercases or re-parses URLs.
    let searchDocument: ProtonPassSearchDocument

    var searchTitle: String { searchDocument.searchTitle }
    var searchTitleWords: [String] { searchDocument.searchTitleWords }
    var searchTitleCompact: String { searchDocument.searchTitleCompact }
    var searchHosts: [String] { searchDocument.searchHosts }
    var searchDomainLabels: [String] { searchDocument.searchDomainLabels }
    var searchSubtitleFields: [String] { searchDocument.searchSubtitleFields }
    var searchPrimaryHost: String { searchDocument.searchPrimaryHost }

    var id: String { "\(shareId)::\(itemId)" }

    init(
        shareId: String,
        itemId: String,
        title: String,
        type: ProtonPassItemType,
        vaultName: String,
        username: String?,
        email: String?,
        urls: [String],
        hasTotp: Bool,
        hasPassword: Bool,
        hasNote: Bool,
        summary: String?,
        searchBlob: String,
        modifiedAt: Date?,
        pinned: Bool,
        sharedWithMe: Bool,
        isFavorite: Bool = false,
        hasPasskey: Bool = false,
        attachmentCount: Int = 0
    ) {
        self.shareId = shareId
        self.itemId = itemId
        self.title = title
        self.type = type
        self.vaultName = vaultName
        self.username = username
        self.email = email
        self.urls = urls
        self.hasTotp = hasTotp
        self.hasPassword = hasPassword
        self.hasNote = hasNote
        self.summary = summary
        self.searchBlob = searchBlob
        self.modifiedAt = modifiedAt
        self.pinned = pinned
        self.sharedWithMe = sharedWithMe
        self.isFavorite = isFavorite
        self.hasPasskey = hasPasskey
        self.attachmentCount = attachmentCount

        self.searchDocument = ProtonPassSearchDocument(
            id: "\(shareId)::\(itemId)",
            shareId: shareId,
            typeKey: type.rawValue,
            title: title,
            pinned: pinned,
            sharedWithMe: sharedWithMe,
            searchBlob: searchBlob,
            username: username,
            email: email,
            summary: summary,
            urls: urls
        )
    }

    var primarySubtitle: String? {
        switch type {
        case .login:
            if let email, !email.isEmpty { return email }
            if let username, !username.isEmpty { return username }
            if let host = primaryHost { return host }
            return vaultName
        default:
            if let summary, !summary.isEmpty { return summary }
            return vaultName
        }
    }

    var primaryHost: String? {
        for raw in urls {
            if let host = Self.extractHost(from: raw) {
                return host
            }
        }
        return nil
    }

    var monogram: String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = trimmed.first else { return "?" }
        return String(first).uppercased()
    }

    /// Non-secret fields already known from the item metadata (no passwords, TOTP seeds, notes, keys or card
    /// numbers). Shown immediately while `pass-cli item view` decrypts secrets or when offline.
    var offlinePreviewFields: [ProtonPassCopyField] {
        var result: [ProtonPassCopyField] = []
        switch type {
        case .login:
            if let username, !username.isEmpty {
                result.append(
                    ProtonPassCopyField(
                        id: "username",
                        label: "USERNAME",
                        value: username,
                        kind: .plain,
                        shortcutIndex: nil
                    )
                )
            }
            if let email, !email.isEmpty, email != username {
                result.append(
                    ProtonPassCopyField(
                        id: "email",
                        label: "EMAIL",
                        value: email,
                        kind: .plain,
                        shortcutIndex: nil
                    )
                )
            }
            for (idx, url) in urls.enumerated() where !url.isEmpty {
                result.append(
                    ProtonPassCopyField(
                        id: "url-\(idx)",
                        label: idx == 0 ? "WEBSITE" : "WEBSITE \(idx + 1)",
                        value: url,
                        kind: .url,
                        shortcutIndex: nil
                    )
                )
            }
        case .alias:
            if let alias = summary, !alias.isEmpty {
                result.append(
                    ProtonPassCopyField(
                        id: "aliasAddress",
                        label: "ALIAS EMAIL",
                        value: alias,
                        kind: .plain,
                        shortcutIndex: nil
                    )
                )
            }
        case .wifi:
            if let ssid = summary, !ssid.isEmpty {
                result.append(
                    ProtonPassCopyField(
                        id: "ssid",
                        label: "NETWORK (SSID)",
                        value: ssid,
                        kind: .plain,
                        shortcutIndex: nil
                    )
                )
            }
        case .creditCard, .note, .identity, .sshKey, .custom:
            break
        }
        return result
    }

    static func extractHost(from raw: String) -> String? {
        ProtonPassFuzzySearch.extractHost(from: raw)
    }
}

struct ProtonPassItemDetail: Identifiable, Hashable, Sendable {
    let item: ProtonPassItem

    // Login
    let password: String?
    let totpUri: String?
    let urls: [String]

    // Shared
    let note: String?
    let extraFields: [ProtonPassExtraField]

    // Type-specific structured fields (credit card, identity, alias, wifi, ssh key)
    let typeFields: [String: String]

    /// Ordered display boxes ready for click-to-copy UI (computed once at init).
    let copyableFields: [ProtonPassCopyField]

    var id: String { item.id }

    init(
        item: ProtonPassItem,
        password: String?,
        totpUri: String?,
        urls: [String],
        note: String?,
        extraFields: [ProtonPassExtraField],
        typeFields: [String: String]
    ) {
        self.item = item
        self.password = password
        self.totpUri = totpUri
        self.urls = urls
        self.note = note
        self.extraFields = extraFields
        self.typeFields = typeFields
        self.copyableFields = Self.buildCopyableFields(
            item: item,
            password: password,
            totpUri: totpUri,
            urls: urls,
            note: note,
            extraFields: extraFields,
            typeFields: typeFields
        )
    }

    private static func buildCopyableFields(
        item: ProtonPassItem,
        password: String?,
        totpUri: String?,
        urls: [String],
        note: String?,
        extraFields: [ProtonPassExtraField],
        typeFields: [String: String]
    ) -> [ProtonPassCopyField] {
        var result: [ProtonPassCopyField] = []
        var shortcutIndex = 1

        func nextShortcut() -> Int? {
            guard shortcutIndex <= 4 else { return nil }
            defer { shortcutIndex += 1 }
            return shortcutIndex
        }

        switch item.type {
        case .login:
            if let username = item.username, !username.isEmpty {
                result.append(
                    ProtonPassCopyField(
                        id: "username",
                        label: "USERNAME",
                        value: username,
                        kind: .plain,
                        shortcutIndex: nextShortcut()
                    )
                )
            }
            if let email = item.email, !email.isEmpty, email != item.username {
                result.append(
                    ProtonPassCopyField(
                        id: "email",
                        label: "EMAIL",
                        value: email,
                        kind: .plain,
                        shortcutIndex: nextShortcut()
                    )
                )
            }
            if let password, !password.isEmpty {
                result.append(
                    ProtonPassCopyField(
                        id: "password",
                        label: "PASSWORD",
                        value: password,
                        kind: .secret,
                        shortcutIndex: nextShortcut()
                    )
                )
            }
            if let totpUri, !totpUri.isEmpty {
                result.append(
                    ProtonPassCopyField(
                        id: "totp",
                        label: "TOTP",
                        value: totpUri,
                        kind: .totp,
                        shortcutIndex: nextShortcut(),
                        totpLookupKey: "totp"
                    )
                )
            } else if item.hasTotp && !extraFields.contains(where: { $0.kind == .totp }) {
                result.append(
                    ProtonPassCopyField(
                        id: "totp",
                        label: "TOTP",
                        value: "",
                        kind: .totp,
                        shortcutIndex: nextShortcut(),
                        totpLookupKey: "totp"
                    )
                )
            }
            for (idx, url) in urls.enumerated() where !url.isEmpty {
                result.append(
                    ProtonPassCopyField(
                        id: "url-\(idx)",
                        label: idx == 0 ? "WEBSITE" : "WEBSITE \(idx + 1)",
                        value: url,
                        kind: .url,
                        shortcutIndex: nil
                    )
                )
            }

        case .creditCard:
            if let holder = typeFields["cardholderName"], !holder.isEmpty {
                result.append(
                    ProtonPassCopyField(
                        id: "cardholderName",
                        label: "CARDHOLDER",
                        value: holder,
                        kind: .plain,
                        shortcutIndex: nextShortcut()
                    )
                )
            }
            if let number = typeFields["cardNumber"], !number.isEmpty {
                result.append(
                    ProtonPassCopyField(
                        id: "cardNumber",
                        label: "CARD NUMBER",
                        value: number,
                        kind: .cardNumber,
                        shortcutIndex: nextShortcut()
                    )
                )
            }
            if let exp = typeFields["expirationDate"], !exp.isEmpty {
                result.append(
                    ProtonPassCopyField(
                        id: "expirationDate",
                        label: "EXPIRATION",
                        value: exp,
                        kind: .plain,
                        shortcutIndex: nextShortcut()
                    )
                )
            }
            if let cvv = typeFields["securityCode"], !cvv.isEmpty {
                result.append(
                    ProtonPassCopyField(
                        id: "securityCode",
                        label: "SECURITY CODE",
                        value: cvv,
                        kind: .secret,
                        shortcutIndex: nextShortcut()
                    )
                )
            }
            if let pin = typeFields["pin"], !pin.isEmpty {
                result.append(
                    ProtonPassCopyField(
                        id: "pin",
                        label: "PIN",
                        value: pin,
                        kind: .secret,
                        shortcutIndex: nil
                    )
                )
            }

        case .alias:
            if let alias = typeFields["aliasAddress"] ?? item.summary, !alias.isEmpty {
                result.append(
                    ProtonPassCopyField(
                        id: "aliasAddress",
                        label: "ALIAS EMAIL",
                        value: alias,
                        kind: .plain,
                        shortcutIndex: nextShortcut()
                    )
                )
            }

        case .note:
            if let note, !note.isEmpty {
                result.append(
                    ProtonPassCopyField(
                        id: "note",
                        label: "SECURE NOTE",
                        value: note,
                        kind: .multiline,
                        shortcutIndex: nextShortcut()
                    )
                )
            }

        case .wifi:
            if let ssid = typeFields["ssid"], !ssid.isEmpty {
                result.append(
                    ProtonPassCopyField(
                        id: "ssid",
                        label: "NETWORK (SSID)",
                        value: ssid,
                        kind: .plain,
                        shortcutIndex: nextShortcut()
                    )
                )
            }
            if let wifiPass = typeFields["wifiPassword"], !wifiPass.isEmpty {
                result.append(
                    ProtonPassCopyField(
                        id: "wifiPassword",
                        label: "PASSWORD",
                        value: wifiPass,
                        kind: .secret,
                        shortcutIndex: nextShortcut()
                    )
                )
            }
            if let sec = typeFields["security"], !sec.isEmpty {
                result.append(
                    ProtonPassCopyField(
                        id: "security",
                        label: "SECURITY",
                        value: sec,
                        kind: .plain,
                        shortcutIndex: nil
                    )
                )
            }

        case .sshKey:
            if let pub = typeFields["publicKey"], !pub.isEmpty {
                result.append(
                    ProtonPassCopyField(
                        id: "publicKey",
                        label: "PUBLIC KEY",
                        value: pub,
                        kind: .multiline,
                        shortcutIndex: nextShortcut()
                    )
                )
            }
            if let priv = typeFields["privateKey"], !priv.isEmpty {
                result.append(
                    ProtonPassCopyField(
                        id: "privateKey",
                        label: "PRIVATE KEY",
                        value: priv,
                        kind: .secret,
                        shortcutIndex: nextShortcut()
                    )
                )
            }

        case .identity:
            let identitySpecs: [(key: String, label: String, secret: Bool)] = [
                ("fullName", "FULL NAME", false),
                ("identityEmail", "EMAIL", false),
                ("phoneNumber", "PHONE", false),
                ("address", "ADDRESS", false),
                ("organization", "ORGANIZATION", false),
                ("company", "COMPANY", false),
                ("jobTitle", "JOB TITLE", false),
                ("workEmail", "WORK EMAIL", false),
                ("workPhoneNumber", "WORK PHONE", false),
                ("birthdate", "BIRTHDATE", false),
                ("socialSecurityNumber", "SSN", true),
                ("passportNumber", "PASSPORT", true),
                ("licenseNumber", "LICENSE", true),
                ("identityWebsite", "WEBSITE", false),
                ("personalWebsite", "PERSONAL SITE", false),
                ("xHandle", "X / TWITTER", false),
                ("linkedin", "LINKEDIN", false),
                ("secondPhoneNumber", "SECOND PHONE", false),
            ]
            for spec in identitySpecs {
                if let val = typeFields[spec.key], !val.isEmpty {
                    result.append(
                        ProtonPassCopyField(
                            id: spec.key,
                            label: spec.label,
                            value: val,
                            kind: spec.secret ? .secret : .plain,
                            shortcutIndex: nextShortcut()
                        )
                    )
                }
            }

        case .custom:
            break
        }

        // Extra & section fields for all item types
        for field in extraFields {
            let label: String
            if let section = field.section, !section.isEmpty {
                label = "\(section.uppercased()) · \(field.name.uppercased())"
            } else {
                label = field.name.uppercased()
            }
            let kind: ProtonPassCopyField.Kind
            switch field.kind {
            case .text, .date: kind = .plain
            case .hidden: kind = .secret
            case .totp: kind = .totp
            }
            result.append(
                ProtonPassCopyField(
                    id: "extra-\(field.id)",
                    label: label,
                    value: field.value,
                    kind: kind,
                    shortcutIndex: nextShortcut(),
                    totpLookupKey: kind == .totp ? field.name : nil
                )
            )
        }

        // Note for non-note item types
        if item.type != .note, let note, !note.isEmpty {
            result.append(
                ProtonPassCopyField(
                    id: "note",
                    label: "NOTE",
                    value: note,
                    kind: .multiline,
                    shortcutIndex: nil
                )
            )
        }

        return result
    }
}

struct ProtonPassCopyField: Identifiable, Hashable, Sendable {
    enum Kind: Hashable, Sendable {
        case plain
        case secret
        case totp
        case url
        case cardNumber
        case multiline
    }

    let id: String
    let label: String
    let value: String
    let kind: Kind
    let shortcutIndex: Int?
    /// Pre-parsed TOTP parameters (only for `.totp` fields with a usable URI/secret).
    let totpParameters: TOTPGenerator.Parameters?
    /// Key used to look up CLI-provided TOTP codes for this field.
    let totpLookupKey: String?

    init(
        id: String,
        label: String,
        value: String,
        kind: Kind,
        shortcutIndex: Int?,
        totpLookupKey: String? = nil
    ) {
        self.id = id
        self.label = label
        self.value = value
        self.kind = kind
        self.shortcutIndex = shortcutIndex
        self.totpParameters = (kind == .totp) ? TOTPGenerator.parse(uriOrSecret: value) : nil
        self.totpLookupKey = totpLookupKey
    }

    var isConcealed: Bool {
        switch kind {
        case .secret, .totp, .cardNumber, .multiline: return true
        case .plain, .url: return false
        }
    }

    /// True for 15-digit American Express numbers (prefix 34 or 37), which print as 4-6-5.
    private static func isAmex(_ digits: String) -> Bool {
        digits.count == 15
            && digits.allSatisfy { $0.isNumber }
            && (digits.hasPrefix("34") || digits.hasPrefix("37"))
    }

    var formattedCardNumber: String {
        let digits = value.filter { !$0.isWhitespace }
        guard digits.count >= 8 else { return value }

        let groupSizes: [Int]? = Self.isAmex(digits) ? [4, 6, 5] : nil
        var groups: [String] = []
        var idx = digits.startIndex
        var groupIndex = 0
        while idx < digits.endIndex {
            let size: Int
            if let groupSizes, groupIndex < groupSizes.count {
                size = groupSizes[groupIndex]
            } else {
                size = 4
            }
            let next = digits.index(idx, offsetBy: size, limitedBy: digits.endIndex) ?? digits.endIndex
            groups.append(String(digits[idx..<next]))
            idx = next
            groupIndex += 1
        }
        return groups.joined(separator: " ")
    }

    var maskedCardNumber: String {
        let digits = value.filter { $0.isNumber }
        if digits.count >= 4 {
            if Self.isAmex(digits) {
                return "•••• •••••• •\(digits.suffix(4))"
            }
            return "•••• •••• •••• \(digits.suffix(4))"
        }
        return "••••••••••••"
    }

    /// True when the value spans several lines (SSH keys, notes).
    var isMultilineValue: Bool {
        value.contains(where: { $0.isNewline })
    }

    /// Note bodies are hidden until the user explicitly reveals them.
    var isNoteBody: Bool {
        kind == .multiline && id == "note"
    }
}

// MARK: - Auth & Error States

enum ProtonPassAuthState: Equatable {
    case idle
    case checking
    case notInstalled
    case notAuthenticated
    case loggingIn(url: String?, isFinishing: Bool)
    case sessionLocked
    case authenticated
    case error(String)
}

enum ProtonPassCLIError: LocalizedError, Equatable {
    case notInstalled(String)
    case notAuthenticated(String)
    case sessionLocked(String)
    case hiddenByPolicy(String)
    case keyringError(String)
    case networkError(String)
    case timeout(String)
    case invalidOutput(String)
    case commandFailed(String)
    /// The installed pass-cli does not know the requested subcommand or flag.
    case unsupported(String)

    var errorDescription: String? {
        switch self {
        case .notInstalled(let msg),
             .notAuthenticated(let msg),
             .sessionLocked(let msg),
             .hiddenByPolicy(let msg),
             .keyringError(let msg),
             .networkError(let msg),
             .timeout(let msg),
             .invalidOutput(let msg),
             .commandFailed(let msg),
             .unsupported(let msg):
            return msg
        }
    }
}

// MARK: - Resilient pass-cli JSON Parser

enum ProtonPassJSONParser {
    private static func trimOrNil(_ value: Any?) -> String? {
        guard let str = value as? String else { return nil }
        let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// Secrets preserve leading/trailing spaces; only empty string counts as missing.
    private static func exactOrNil(_ value: Any?) -> String? {
        guard let str = value as? String, !str.isEmpty else { return nil }
        return str
    }

    private static func dict(_ value: Any?) -> [String: Any]? {
        value as? [String: Any]
    }

    private static func array(_ value: Any?) -> [Any]? {
        value as? [Any]
    }

    private static func intValue(_ value: Any?) -> Int? {
        if let i = value as? Int { return i }
        if let d = value as? Double { return Int(d) }
        if let s = value as? String { return Int(s) }
        return nil
    }

    private static func boolValue(_ value: Any?) -> Bool {
        if let b = value as? Bool { return b }
        if let i = value as? Int { return i != 0 }
        return false
    }

    private static func parseDate(_ value: Any?) -> Date? {
        if let num = value as? Double {
            return Date(timeIntervalSince1970: num > 1e12 ? num / 1000.0 : num)
        }
        if let num = value as? Int {
            let d = Double(num)
            return Date(timeIntervalSince1970: d > 1e12 ? d / 1000.0 : d)
        }
        guard let raw = trimOrNil(value) else { return nil }
        isoDateLock.lock()
        defer { isoDateLock.unlock() }
        if let date = isoFractionalFormatter.date(from: raw) { return date }
        if let date = isoStandardFormatter.date(from: raw) { return date }
        if !raw.hasSuffix("Z") {
            if let date = isoStandardFormatter.date(from: raw + "Z") { return date }
        }
        return nil
    }

    /// ISO8601DateFormatter is not guaranteed thread-safe; all use is guarded by `isoDateLock`.
    private static let isoDateLock = NSLock()
    private static let isoFractionalFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()
    private static let isoStandardFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()

    // MARK: Vaults

    static func parseVaults(from data: Data) throws -> [ProtonPassVault] {
        guard let root = try? JSONSerialization.jsonObject(with: data) else {
            throw ProtonPassCLIError.invalidOutput("Unexpected vault list output from pass-cli.")
        }

        let rawVaults: [Any]
        if let arr = array(root) {
            rawVaults = arr
        } else if let obj = dict(root), let arr = array(obj["vaults"]) {
            rawVaults = arr
        } else {
            throw ProtonPassCLIError.invalidOutput("Unexpected vault list format from pass-cli.")
        }

        return rawVaults.compactMap { entry -> ProtonPassVault? in
            guard let obj = dict(entry) else { return nil }
            let shareId = trimOrNil(obj["share_id"] ?? obj["shareId"] ?? obj["shareID"] ?? obj["id"])
            let name = trimOrNil(obj["name"] ?? dict(obj["content"])?["name"])
            guard let shareId, let name else { return nil }
            let count = intValue(obj["item_count"] ?? obj["itemCount"] ?? obj["items_count"] ?? obj["itemsCount"])
            let updated = parseDate(
                obj["update_time"] ?? obj["updateTime"] ?? obj["modify_time"] ?? obj["modifyTime"]
                    ?? obj["last_updated"] ?? obj["lastUpdated"] ?? obj["updated_at"]
            )
            return ProtonPassVault(shareId: shareId, name: name, itemCount: count, lastUpdated: updated)
        }
    }

    static func parseShareIDs(from data: Data) -> [String] {
        guard let root = try? JSONSerialization.jsonObject(with: data) else { return [] }
        let rawShares: [Any]
        if let arr = array(root) {
            rawShares = arr
        } else if let obj = dict(root), let arr = array(obj["shares"]) {
            rawShares = arr
        } else {
            return []
        }

        return rawShares.compactMap { entry in
            guard let obj = dict(entry) else { return nil }
            return trimOrNil(obj["id"] ?? obj["share_id"] ?? obj["shareId"])
        }
    }

    // MARK: Items List

    static func parseItemList(
        from data: Data,
        vaultName: String,
        shareIdOverride: String?,
        sharedWithMe: Bool = false
    ) throws -> (items: [ProtonPassItem], hydratedDetails: [String: ProtonPassItemDetail]) {
        guard let root = try? JSONSerialization.jsonObject(with: data) else {
            throw ProtonPassCLIError.invalidOutput("Unexpected item list output from pass-cli.")
        }

        let rawItems: [Any]
        if let arr = array(root) {
            rawItems = arr
        } else if let obj = dict(root), let arr = array(obj["items"]) {
            rawItems = arr
        } else {
            throw ProtonPassCLIError.invalidOutput("Unexpected item list format from pass-cli.")
        }

        var items: [ProtonPassItem] = []
        var details: [String: ProtonPassItemDetail] = [:]

        for entry in rawItems {
            guard let obj = dict(entry) else { continue }
            if trimOrNil(obj["state"])?.lowercased() == "trashed" {
                continue
            }
            if let parsed = parseItemObject(
                obj,
                vaultNameOverride: vaultName,
                shareIdOverride: shareIdOverride,
                sharedWithMe: sharedWithMe
            ) {
                items.append(parsed.item)
                if let detail = parsed.detail {
                    details[parsed.item.id] = detail
                }
            }
        }

        return (items, details)
    }

    // MARK: Single Item Detail

    static func parseItemDetail(
        from data: Data,
        vaultNameOverride: String?,
        shareIdOverride: String?
    ) throws -> ProtonPassItemDetail {
        guard let root = try? JSONSerialization.jsonObject(with: data) else {
            throw ProtonPassCLIError.invalidOutput("Unexpected item view output from pass-cli.")
        }

        let target: [String: Any]
        if let obj = dict(root) {
            if let wrapped = dict(obj["item"]) {
                target = wrapped
            } else {
                target = obj
            }
        } else {
            throw ProtonPassCLIError.invalidOutput("Unexpected item view format from pass-cli.")
        }

        guard let parsed = parseItemObject(
            target,
            vaultNameOverride: vaultNameOverride,
            shareIdOverride: shareIdOverride,
            sharedWithMe: false
        ) else {
            throw ProtonPassCLIError.invalidOutput("Could not parse item details from pass-cli.")
        }

        if let detail = parsed.detail {
            return detail
        }

        return ProtonPassItemDetail(
            item: parsed.item,
            password: nil,
            totpUri: nil,
            urls: parsed.item.urls,
            note: nil,
            extraFields: [],
            typeFields: [:]
        )
    }

    // MARK: Item Object Normalization

    private static let typeKeyMappings: [(key: String, type: ProtonPassItemType)] = [
        ("Login", .login),
        ("login", .login),
        ("Note", .note),
        ("note", .note),
        ("CreditCard", .creditCard),
        ("credit_card", .creditCard),
        ("creditCard", .creditCard),
        ("Identity", .identity),
        ("identity", .identity),
        ("Alias", .alias),
        ("alias", .alias),
        ("SshKey", .sshKey),
        ("ssh_key", .sshKey),
        ("sshKey", .sshKey),
        ("Wifi", .wifi),
        ("wifi", .wifi),
        ("Custom", .custom),
        ("custom", .custom),
    ]

    private static func detectTypeAndPayload(
        raw: [String: Any],
        outerContent: [String: Any]
    ) -> (type: ProtonPassItemType, payload: [String: Any]?, hasContent: Bool) {
        if let inner = dict(outerContent["content"]) {
            // pass-cli >= 2.x shape: content.content = {"Login": {...}} or {"Note": null}
            for mapping in typeKeyMappings {
                if inner.keys.contains(mapping.key) {
                    return (mapping.type, dict(inner[mapping.key]), true)
                }
            }
            // Alternative shape: content = {"type": "login", "content": {"username": ...}}
            if let explicitType = trimOrNil(outerContent["type"])?.lowercased(),
               let parsedType = parseItemTypeString(explicitType) {
                return (parsedType, inner, true)
            }
            return (.custom, inner, true)
        }

        // Summary-only item (e.g. without --show-secrets)
        if let typeStr = trimOrNil(raw["item_type"] ?? raw["type"] ?? outerContent["type"])?.lowercased(),
           let parsedType = parseItemTypeString(typeStr) {
            return (parsedType, nil, false)
        }

        return (.note, nil, false)
    }

    private static func parseItemTypeString(_ value: String) -> ProtonPassItemType? {
        switch value.lowercased() {
        case "login": return .login
        case "note": return .note
        case "credit_card", "creditcard": return .creditCard
        case "identity": return .identity
        case "alias": return .alias
        case "wifi", "wi-fi": return .wifi
        case "ssh_key", "sshkey": return .sshKey
        case "custom": return .custom
        default: return nil
        }
    }

    private static func parseItemObject(
        _ raw: [String: Any],
        vaultNameOverride: String?,
        shareIdOverride: String?,
        sharedWithMe: Bool
    ) -> (item: ProtonPassItem, detail: ProtonPassItemDetail?)? {
        let shareId = trimOrNil(
            raw["share_id"] ?? raw["shareId"] ?? raw["shareID"] ?? raw["vault_share_id"] ?? raw["vaultShareId"]
        ) ?? shareIdOverride
        let itemId = trimOrNil(raw["id"] ?? raw["item_id"] ?? raw["itemId"] ?? raw["itemID"])

        let outerContent = dict(raw["content"]) ?? raw
        let title = trimOrNil(outerContent["title"] ?? raw["title"] ?? raw["name"])

        guard let shareId, let itemId, let title else { return nil }

        let detected = detectTypeAndPayload(raw: raw, outerContent: outerContent)
        let type = detected.type
        let payload = detected.payload
        let loginData = type == .login ? payload : nil

        let username = trimOrNil(loginData?["username"] ?? raw["username"])
        let email = trimOrNil(loginData?["email"] ?? raw["email"])
        let urls = normalizeURLs(loginData?["urls"] ?? raw["urls"])
        let password = exactOrNil(loginData?["password"])
        let totpUri = trimOrNil(loginData?["totp_uri"] ?? loginData?["totpUri"])
        let note = trimOrNil(outerContent["note"] ?? raw["note"])

        let topExtraFields = normalizeExtraFields(
            outerContent["extra_fields"] ?? outerContent["extraFields"] ?? raw["extra_fields"] ?? raw["extraFields"],
            section: nil
        )
        let sectionFields = normalizeSectionFields(type: type, payload: payload)
        let allExtraFields = topExtraFields + sectionFields

        // Summary-only list output (no `--show-secrets`) may still carry presence flags.
        let hasTotp = (totpUri != nil && !(totpUri?.isEmpty ?? true))
            || allExtraFields.contains(where: { $0.kind == .totp })
            || boolValue(raw["has_totp"] ?? raw["hasTotp"])
        let hasPassword = password != nil || boolValue(raw["has_password"] ?? raw["hasPassword"])
        let hasNote = note != nil || boolValue(raw["has_note"] ?? raw["hasNote"])
        let isFavorite = boolValue(raw["favorite"] ?? raw["is_favorite"] ?? raw["isFavorite"])
        let hasPasskey = (array(loginData?["passkeys"] ?? raw["passkeys"])?.isEmpty == false)
            || boolValue(raw["has_passkey"] ?? raw["hasPasskey"])
        let attachmentCount = array(outerContent["attachments"] ?? raw["attachments"] ?? raw["files"])?.count
            ?? intValue(raw["attachment_count"] ?? raw["attachmentCount"] ?? raw["files_count"])
            ?? 0

        let typeFields = normalizeTypeFields(type: type, payload: payload, raw: raw)
        let summary = computeSummary(type: type, typeFields: typeFields, raw: raw, note: note)

        let vaultName = vaultNameOverride
            ?? trimOrNil(raw["vault_name"] ?? raw["vaultName"])
            ?? (sharedWithMe ? "Shared with Me" : "Vault")
        let modifiedAt = parseDate(raw["modify_time"] ?? raw["modifyTime"] ?? raw["modified_at"])
        let pinned = boolValue(raw["pinned"])

        // Build searchable metadata blob. Only non-secret metadata is indexed: never passwords, CVVs,
        // private keys, card numbers, TOTP seeds, note bodies or hidden / free-text extra field values.
        var searchParts: [String] = [title, vaultName, type.displayName, type.pluralName]
        if let username { searchParts.append(username) }
        if let email { searchParts.append(email) }
        searchParts.append(contentsOf: urls)
        searchParts.append(contentsOf: urls.compactMap { ProtonPassItem.extractHost(from: $0) })
        if let summary { searchParts.append(summary) }
        if let alias = typeFields["aliasAddress"] { searchParts.append(alias) }
        if let holder = typeFields["cardholderName"] { searchParts.append(holder) }
        if let ssid = typeFields["ssid"] { searchParts.append(ssid) }
        // Non-secret identity fields only (SSN, passport, license, PIN, CVV, passwords, keys are never indexed).
        let searchableIdentityKeys = [
            "fullName", "identityEmail", "phoneNumber", "secondPhoneNumber",
            "address", "streetAddress", "floor", "city", "stateOrProvince",
            "zipOrPostalCode", "countryOrRegion", "organization", "company",
            "jobTitle", "workEmail", "workPhoneNumber", "identityWebsite",
            "personalWebsite", "xHandle", "linkedin", "birthdate",
        ]
        for key in searchableIdentityKeys {
            if let value = typeFields[key], !value.isEmpty { searchParts.append(value) }
        }
        // Extra field *names* and section titles are labels, not secrets; their values are not indexed.
        for field in allExtraFields {
            searchParts.append(field.name)
            if let section = field.section, !section.isEmpty {
                searchParts.append(section)
            }
        }
        let searchBlob = searchParts.joined(separator: " ").lowercased()

        let item = ProtonPassItem(
            shareId: shareId,
            itemId: itemId,
            title: title,
            type: type,
            vaultName: vaultName,
            username: username,
            email: email,
            urls: urls,
            hasTotp: hasTotp,
            hasPassword: hasPassword,
            hasNote: hasNote,
            summary: summary,
            searchBlob: searchBlob,
            modifiedAt: modifiedAt,
            pinned: pinned,
            sharedWithMe: sharedWithMe,
            isFavorite: isFavorite,
            hasPasskey: hasPasskey,
            attachmentCount: attachmentCount
        )

        let detail: ProtonPassItemDetail?
        if detected.hasContent {
            detail = ProtonPassItemDetail(
                item: item,
                password: password,
                totpUri: totpUri,
                urls: urls,
                note: note,
                extraFields: allExtraFields,
                typeFields: typeFields
            )
        } else {
            detail = nil
        }

        return (item, detail)
    }

    private static func normalizeURLs(_ raw: Any?) -> [String] {
        guard let arr = array(raw) else { return [] }
        return arr.compactMap { entry in
            if let str = trimOrNil(entry) { return str }
            if let obj = dict(entry) {
                return trimOrNil(obj["url"] ?? obj["href"] ?? obj["value"] ?? obj["link"])
            }
            return nil
        }
    }

    /// `idPrefix` keeps field IDs unique between sections with the same name, or without one.
    private static func normalizeExtraFields(
        _ raw: Any?,
        section: String?,
        idPrefix: String = ""
    ) -> [ProtonPassExtraField] {
        guard let arr = array(raw) else { return [] }
        var fields: [ProtonPassExtraField] = []

        for (index, entry) in arr.enumerated() {
            guard let obj = dict(entry) else { continue }
            guard let name = trimOrNil(obj["name"] ?? obj["key"]) else { continue }

            let fieldId = "\(idPrefix)\(section ?? "root")-\(name)-\(index)"

            // pass-cli 2.5+ shape: {"name": "PIN", "content": {"Hidden": "1234"}}
            if let content = dict(obj["content"]) {
                if let text = trimOrNil(content["Text"]) {
                    fields.append(ProtonPassExtraField(id: fieldId, name: name, value: text, kind: .text, section: section))
                } else if let hidden = exactOrNil(content["Hidden"]) {
                    fields.append(ProtonPassExtraField(id: fieldId, name: name, value: hidden, kind: .hidden, section: section))
                } else if let totp = exactOrNil(content["Totp"]) {
                    fields.append(ProtonPassExtraField(id: fieldId, name: name, value: totp, kind: .totp, section: section))
                } else if let ts = content["Timestamp"] as? Double {
                    let date = Date(timeIntervalSince1970: ts > 1e12 ? ts / 1000.0 : ts)
                    let formatted = date.formatted(date: .abbreviated, time: .omitted)
                    fields.append(ProtonPassExtraField(id: fieldId, name: name, value: formatted, kind: .date, section: section))
                } else if let tsInt = content["Timestamp"] as? Int {
                    let date = Date(timeIntervalSince1970: Double(tsInt))
                    let formatted = date.formatted(date: .abbreviated, time: .omitted)
                    fields.append(ProtonPassExtraField(id: fieldId, name: name, value: formatted, kind: .date, section: section))
                }
                continue
            }

            // Legacy shape: {"name": "...", "type": "text|hidden|totp", "value": "..."}
            let rawType = trimOrNil(obj["type"])?.lowercased() ?? "hidden"
            let kind: ProtonPassExtraField.Kind
            let value: String?
            switch rawType {
            case "text":
                kind = .text
                value = trimOrNil(obj["value"])
            case "totp":
                kind = .totp
                value = exactOrNil(obj["value"])
            case "date", "timestamp":
                kind = .date
                value = trimOrNil(obj["value"])
            default:
                kind = .hidden
                value = exactOrNil(obj["value"])
            }
            if let value {
                fields.append(ProtonPassExtraField(id: fieldId, name: name, value: value, kind: kind, section: section))
            }
        }

        return fields
    }

    private static func normalizeSectionFields(type: ProtonPassItemType, payload: [String: Any]?) -> [ProtonPassExtraField] {
        guard let payload else { return [] }
        var results: [ProtonPassExtraField] = []

        if type == .identity {
            let groups: [(key: String, title: String)] = [
                ("extra_personal_details", "Personal"),
                ("extra_address_details", "Address"),
                ("extra_contact_details", "Contact"),
                ("extra_work_details", "Work"),
            ]
            for group in groups {
                results.append(contentsOf: normalizeExtraFields(payload[group.key], section: group.title))
            }
            results.append(contentsOf: normalizeSections(payload["extra_sections"]))
        } else {
            results.append(contentsOf: normalizeSections(payload["sections"]))
        }

        return results
    }

    private static func normalizeSections(_ raw: Any?) -> [ProtonPassExtraField] {
        guard let arr = array(raw) else { return [] }
        var fields: [ProtonPassExtraField] = []
        for (index, entry) in arr.enumerated() {
            guard let sectionObj = dict(entry) else { continue }
            let sectionName = trimOrNil(sectionObj["section_name"] ?? sectionObj["name"])
            let sectionFields = normalizeExtraFields(
                sectionObj["section_fields"] ?? sectionObj["fields"],
                section: sectionName,
                idPrefix: "section\(index)-"
            )
            fields.append(contentsOf: sectionFields)
        }
        return fields
    }

    private static func normalizeTypeFields(
        type: ProtonPassItemType,
        payload: [String: Any]?,
        raw: [String: Any]
    ) -> [String: String] {
        var fields: [String: String] = [:]

        switch type {
        case .creditCard:
            if let p = payload {
                if let v = trimOrNil(p["cardholder_name"] ?? p["cardholderName"]) { fields["cardholderName"] = v }
                if let v = exactOrNil(p["number"]) { fields["cardNumber"] = v }
                if let v = trimOrNil(p["expiration_date"] ?? p["expirationDate"]) {
                    fields["expirationDate"] = formatExpirationDate(v)
                }
                if let v = exactOrNil(p["verification_number"] ?? p["verificationNumber"] ?? p["cvv"]) {
                    fields["securityCode"] = v
                }
                if let v = exactOrNil(p["pin"]) { fields["pin"] = v }
            }

        case .alias:
            if let alias = trimOrNil(raw["alias_email"] ?? raw["aliasEmail"] ?? payload?["alias_email"]) {
                fields["aliasAddress"] = alias
            }

        case .wifi:
            if let p = payload {
                if let v = trimOrNil(p["ssid"]) { fields["ssid"] = v }
                if let v = exactOrNil(p["password"]) { fields["wifiPassword"] = v }
                if let v = formatWifiSecurity(p["security"]) { fields["security"] = v }
            }

        case .sshKey:
            if let p = payload {
                if let v = trimOrNil(p["public_key"] ?? p["publicKey"]) { fields["publicKey"] = v }
                if let v = exactOrNil(p["private_key"] ?? p["privateKey"]) { fields["privateKey"] = v }
            }

        case .identity:
            if let p = payload {
                let mapping: [(id: String, key: String, secret: Bool)] = [
                    ("fullName", "full_name", false),
                    ("identityEmail", "email", false),
                    ("phoneNumber", "phone_number", false),
                    ("firstName", "first_name", false),
                    ("middleName", "middle_name", false),
                    ("lastName", "last_name", false),
                    ("birthdate", "birthdate", false),
                    ("organization", "organization", false),
                    ("streetAddress", "street_address", false),
                    ("floor", "floor", false),
                    ("zipOrPostalCode", "zip_or_postal_code", false),
                    ("city", "city", false),
                    ("stateOrProvince", "state_or_province", false),
                    ("countryOrRegion", "country_or_region", false),
                    ("socialSecurityNumber", "social_security_number", true),
                    ("passportNumber", "passport_number", true),
                    ("licenseNumber", "license_number", true),
                    ("identityWebsite", "website", false),
                    ("xHandle", "x_handle", false),
                    ("secondPhoneNumber", "second_phone_number", false),
                    ("linkedin", "linkedin", false),
                    ("company", "company", false),
                    ("jobTitle", "job_title", false),
                    ("personalWebsite", "personal_website", false),
                    ("workPhoneNumber", "work_phone_number", false),
                    ("workEmail", "work_email", false),
                ]
                for item in mapping {
                    let val = item.secret ? exactOrNil(p[item.key]) : trimOrNil(p[item.key])
                    if let val { fields[item.id] = val }
                }
                if fields["fullName"] == nil {
                    let joined = [fields["firstName"], fields["middleName"], fields["lastName"]]
                        .compactMap { $0 }
                        .joined(separator: " ")
                    if !joined.isEmpty { fields["fullName"] = joined }
                }
                let addressParts = [
                    fields["streetAddress"],
                    fields["floor"],
                    fields["city"],
                    fields["stateOrProvince"],
                    fields["zipOrPostalCode"],
                    fields["countryOrRegion"],
                ].compactMap { $0 }
                if !addressParts.isEmpty {
                    fields["address"] = addressParts.joined(separator: ", ")
                }
            }

        default:
            break
        }

        return fields
    }

    private static func formatExpirationDate(_ raw: String) -> String {
        // Proton Pass stores expiration_date as "YYYY-MM" (e.g. "2028-04")
        let parts = raw.split(separator: "-")
        if parts.count == 2, parts[0].count == 4, parts[1].count == 2 {
            return "\(parts[1])/\(parts[0].suffix(2))"
        }
        return raw
    }

    private static func formatWifiSecurity(_ raw: Any?) -> String? {
        if let str = trimOrNil(raw) {
            switch str.lowercased() {
            case "unspecified", "none", "open": return str.capitalized
            case "wpa": return "WPA"
            case "wpa2": return "WPA2"
            case "wpa3": return "WPA3"
            case "wep": return "WEP"
            default: return str
            }
        }
        if let num = intValue(raw) {
            switch num {
            case 1: return "WPA"
            case 2: return "WPA2"
            case 3: return "WPA3"
            case 4: return "WEP"
            default: return nil
            }
        }
        return nil
    }

    private static func computeSummary(
        type: ProtonPassItemType,
        typeFields: [String: String],
        raw: [String: Any],
        note: String?
    ) -> String? {
        switch type {
        case .creditCard:
            if let num = typeFields["cardNumber"] {
                let digits = num.filter { $0.isNumber }
                if digits.count >= 4 {
                    return "•••• \(digits.suffix(4))"
                }
            }
            return typeFields["cardholderName"]
        case .alias:
            return typeFields["aliasAddress"] ?? trimOrNil(raw["alias_email"] ?? raw["aliasEmail"])
        case .wifi:
            return typeFields["ssid"]
        case .identity:
            return typeFields["fullName"] ?? typeFields["identityEmail"]
        case .note:
            // Never surface any part of a secure note body (list subtitle, search index).
            return nil
        default:
            return nil
        }
    }

    static func parseTOTPCodes(from data: Data) -> [String: String] {
        guard let root = try? JSONSerialization.jsonObject(with: data),
              let obj = dict(root) else { return [:] }
        let target = dict(obj["totps"]) ?? obj
        var result: [String: String] = [:]
        for (key, value) in target {
            if let code = trimOrNil(value) {
                result[key] = code
            }
        }
        return result
    }
}
