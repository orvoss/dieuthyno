//
//  ProtonPassModels.swift
//  boringNotch
//

import CryptoKit
import Foundation
import Security
import SwiftUI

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

    // Precomputed once at construction so per-keystroke ranking never re-lowercases or re-parses URLs.
    let searchTitle: String
    let searchTitleWords: [String]
    let searchTitleCompact: String
    let searchHosts: [String]
    let searchDomainLabels: [String]
    let searchSubtitleFields: [String]
    let searchPrimaryHost: String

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

        let lowerTitle = title.lowercased()
        self.searchTitle = lowerTitle
        self.searchTitleWords = ProtonPassSearchEngine.titleWords(lowerTitle)
        self.searchTitleCompact = lowerTitle.replacingOccurrences(of: " ", with: "")

        var hosts: [String] = []
        for raw in urls {
            if let host = Self.extractHost(from: raw)?.lowercased(), !hosts.contains(host) {
                hosts.append(host)
            }
        }
        self.searchHosts = hosts
        self.searchPrimaryHost = hosts.first ?? ""
        self.searchDomainLabels = hosts.compactMap(ProtonPassSearchEngine.primaryDomainLabel)

        var subtitleFields: [String] = []
        if let username { subtitleFields.append(username.lowercased()) }
        if let email { subtitleFields.append(email.lowercased()) }
        if let summary { subtitleFields.append(summary.lowercased()) }
        subtitleFields.append(contentsOf: hosts)
        self.searchSubtitleFields = subtitleFields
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
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let candidate = trimmed.contains("://") ? trimmed : "https://\(trimmed)"
        guard let url = URL(string: candidate), var host = url.host, !host.isEmpty else {
            return nil
        }
        if host.hasPrefix("www.") {
            host = String(host.dropFirst(4))
        }
        return host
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

    private static func normalizeExtraFields(_ raw: Any?, section: String?) -> [ProtonPassExtraField] {
        guard let arr = array(raw) else { return [] }
        var fields: [ProtonPassExtraField] = []

        for (index, entry) in arr.enumerated() {
            guard let obj = dict(entry) else { continue }
            guard let name = trimOrNil(obj["name"] ?? obj["key"]) else { continue }

            let fieldId = "\(section ?? "root")-\(name)-\(index)"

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
        for entry in arr {
            guard let sectionObj = dict(entry) else { continue }
            let sectionName = trimOrNil(sectionObj["section_name"] ?? sectionObj["name"])
            let sectionFields = normalizeExtraFields(
                sectionObj["section_fields"] ?? sectionObj["fields"],
                section: sectionName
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

// MARK: - Native CryptoKit RFC 6238 TOTP Generator

struct TOTPCodeSnapshot: Equatable, Sendable {
    let code: String
    let remainingSeconds: Int
    let period: Int

    var progress: Double {
        guard period > 0 else { return 0 }
        return Double(remainingSeconds) / Double(period)
    }

    var formattedCode: String {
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

enum TOTPGenerator {
    enum Algorithm: Equatable, Hashable, Sendable {
        case sha1
        case sha256
        case sha512
    }

    struct Parameters: Equatable, Hashable, Sendable {
        let secret: Data
        let algorithm: Algorithm
        let digits: Int
        let period: Int
    }

    /// Base32 (RFC 4648) lookup keyed by ASCII uppercase byte, built once.
    private static let base32Lookup: [UInt8: UInt8] = {
        var table: [UInt8: UInt8] = [:]
        for (idx, byte) in Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ234567".utf8).enumerated() {
            table[byte] = UInt8(idx)
        }
        return table
    }()

    static func parse(uriOrSecret: String) -> Parameters? {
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
    static func normalizedAlgorithm(_ raw: String?) -> Algorithm {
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

    static func generate(uriOrSecret: String, at date: Date = Date()) -> TOTPCodeSnapshot? {
        guard let params = parse(uriOrSecret: uriOrSecret) else { return nil }
        return generate(parameters: params, at: date)
    }

    static func generate(parameters: Parameters, at date: Date = Date()) -> TOTPCodeSnapshot {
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

    static func base32Decode(_ input: String) -> Data? {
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

struct CachedFallbackTOTP: Equatable, Hashable, Sendable {
    let code: String
    let expiresAt: Date

    func isValid(at date: Date = Date()) -> Bool {
        date < expiresAt
    }
}

// MARK: - Search & Ranking Engine

enum ProtonPassSearchEngine {
    static let sharedWithMeVaultID = "__shared_with_me__"

    /// Lowercased names of web browsers. A browser's *name* says nothing about which login the user wants,
    /// but the host of its active tab does (see `browserHostBoost`).
    static let knownBrowserNames: Set<String> = [
        "safari", "google chrome", "chrome", "arc", "firefox", "brave browser", "brave",
        "microsoft edge", "edge", "orion", "zen", "zen browser", "vivaldi", "opera",
        "chromium", "helium", "dia",
    ]

    /// Lowercased system / self app names that never indicate a login.
    static let nonBrowserIgnoredApps: Set<String> = [
        "finder", "boringnotch", "boring.notch", "orvios",
        "loginwindow", "system settings", "system preferences", "spotlight",
    ]

    /// Names that must not boost logins by *app name* (browsers are matched by active-tab host instead).
    static let ignoredContextApps: Set<String> = knownBrowserNames.union(nonBrowserIgnoredApps)

    static func normalizedBoostAppName(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard name.count >= 2, !ignoredContextApps.contains(name) else { return nil }
        return name
    }

    static func isBrowserAppName(_ raw: String?) -> Bool {
        guard let raw else { return false }
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return knownBrowserNames.contains(name)
    }

    /// Lowercased host without a leading `www.`; `nil` for empty input.
    static func normalizedBrowserHost(_ raw: String?) -> String? {
        guard let raw else { return nil }
        var host = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if host.hasPrefix("www.") { host = String(host.dropFirst(4)) }
        return host.isEmpty ? nil : host
    }

    static func availableCategories(for items: [ProtonPassItem]) -> [ProtonPassFilterCategory] {
        var result: [ProtonPassFilterCategory] = [.all]
        for category in ProtonPassFilterCategory.allCases where category != .all {
            if items.contains(where: { category.matches($0.type) }) {
                result.append(category)
            }
        }
        return result
    }

    static func filterAndRank(
        items: [ProtonPassItem],
        query: String,
        category: ProtonPassFilterCategory,
        vaultShareId: String?,
        recentIDs: [String],
        frontmostAppName: String?,
        activeBrowserHost: String? = nil
    ) -> [ProtonPassItem] {
        let scoped = items.filter { item in
            guard category.matches(item.type) else { return false }
            if let vaultShareId {
                if vaultShareId == sharedWithMeVaultID { return item.sharedWithMe }
                return item.shareId == vaultShareId
            }
            return true
        }

        var recentRanks: [String: Int] = [:]
        for (idx, id) in recentIDs.enumerated() where recentRanks[id] == nil {
            recentRanks[id] = idx
        }

        let normalizedApp = normalizedBoostAppName(frontmostAppName)
        let browserHost = normalizedBrowserHost(activeBrowserHost)
        let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        if trimmedQuery.isEmpty {
            let decorated = scoped.map { item in
                (
                    item: item,
                    boost: frontmostAppBoost(for: item, normalizedAppName: normalizedApp)
                        + browserHostBoost(for: item, normalizedHost: browserHost),
                    recent: recentRanks[item.id]
                )
            }
            return decorated.sorted { lhs, rhs in
                if lhs.boost != rhs.boost { return lhs.boost > rhs.boost }
                switch (lhs.recent, rhs.recent) {
                case let (l?, r?) where l != r: return l < r
                case (.some, .none): return true
                case (.none, .some): return false
                default: break
                }
                if lhs.item.pinned != rhs.item.pinned { return lhs.item.pinned }
                return lhs.item.title.localizedCaseInsensitiveCompare(rhs.item.title) == .orderedAscending
            }.map(\.item)
        }

        let tokens = trimmedQuery.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        var scored: [(item: ProtonPassItem, score: Int)] = []
        for item in scoped {
            if let score = matchScore(
                item: item,
                query: trimmedQuery,
                tokens: tokens,
                recentRank: recentRanks[item.id],
                normalizedAppName: normalizedApp,
                browserHost: browserHost
            ) {
                scored.append((item, score))
            }
        }
        return scored.sorted { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            return lhs.item.title.localizedCaseInsensitiveCompare(rhs.item.title) == .orderedAscending
        }.map(\.item)
    }

    /// Returns `nil` when the item does not match the query. `query` and `tokens` must already be lowercased/trimmed.
    /// Uses only the fields precomputed on `ProtonPassItem`, so no per-call lowercasing or URL parsing happens.
    static func matchScore(
        item: ProtonPassItem,
        query: String,
        tokens: [String],
        recentRank: Int?,
        normalizedAppName: String?,
        browserHost: String? = nil
    ) -> Int? {
        let title = item.searchTitle
        let host = item.searchPrimaryHost
        let blob = item.searchBlob
        let subtitleFields = item.searchSubtitleFields
        var score = 0

        if title == query || (!host.isEmpty && host == query) {
            score += 1000
        } else if title.hasPrefix(query) || (!host.isEmpty && host.hasPrefix(query)) {
            score += 650
        } else if item.searchTitleWords.contains(where: { $0.hasPrefix(query) }) {
            score += 450
        } else if title.contains(query) {
            score += 320
        } else if subtitleFields.contains(where: { $0.contains(query) }) {
            score += 210
        } else if blob.contains(query) {
            score += 130
        }

        // Per-token points; every token must match somewhere (or fuzzily in the title).
        var tokenPoints = 0
        for token in tokens {
            if title.contains(token) {
                tokenPoints += 60
            } else if subtitleFields.contains(where: { $0.contains(token) }) {
                tokenPoints += 40
            } else if blob.contains(token) {
                tokenPoints += 20
            } else if token.count >= 2, isSubsequence(token, in: title) {
                tokenPoints += 8
            } else {
                return nil
            }
        }
        if score == 0 && tokenPoints == 0 { return nil }
        score += tokenPoints

        return finalize(score, item, recentRank, normalizedAppName, normalizedBrowserHost(browserHost))
    }

    private static func finalize(
        _ base: Int,
        _ item: ProtonPassItem,
        _ recentRank: Int?,
        _ normalizedAppName: String?,
        _ normalizedHost: String?
    ) -> Int {
        var score = base
        if item.pinned { score += 35 }
        if let recentRank { score += max(0, 80 - recentRank * 8) }
        score += frontmostAppBoost(for: item, normalizedAppName: normalizedAppName) / 2
        score += browserHostBoost(for: item, normalizedHost: normalizedHost) / 3
        return score
    }

    /// Boost for logins whose saved website matches the host of the browser's active tab.
    /// Exact host 600, sub/parent-domain 480, same registrable label 260. `normalizedHost` must come from
    /// `normalizedBrowserHost`.
    static func browserHostBoost(for item: ProtonPassItem, normalizedHost: String?) -> Int {
        guard item.type == .login,
              let host = normalizedHost, !host.isEmpty,
              !item.searchHosts.isEmpty else { return 0 }

        var best = 0
        for itemHost in item.searchHosts {
            if itemHost == host { return 600 }
            if host.hasSuffix("." + itemHost) || itemHost.hasSuffix("." + host) {
                best = max(best, 480)
            }
        }
        if best == 0, let label = primaryDomainLabel(host), item.searchDomainLabels.contains(label) {
            best = 260
        }
        return best
    }

    static func frontmostAppBoost(for item: ProtonPassItem, normalizedAppName: String?) -> Int {
        guard item.type == .login, let app = normalizedAppName, !app.isEmpty else { return 0 }

        var candidates: Set<String> = [app]
        for suffix in [" desktop", " app"] where app.hasSuffix(suffix) {
            let stripped = String(app.dropLast(suffix.count)).trimmingCharacters(in: .whitespaces)
            if !stripped.isEmpty { candidates.insert(stripped) }
        }
        for candidate in candidates {
            let compact = candidate.replacingOccurrences(of: " ", with: "")
            if !compact.isEmpty { candidates.insert(compact) }
        }

        let title = item.searchTitle
        let titleCompact = item.searchTitleCompact
        let labels = item.searchDomainLabels

        // Exact title or primary domain label match.
        for candidate in candidates {
            if title == candidate || titleCompact == candidate { return 240 }
            if labels.contains(candidate) { return 240 }
        }

        // Word / prefix / contains match.
        let words = item.searchTitleWords
        for candidate in candidates where candidate.count >= 2 {
            if words.contains(candidate) || title.hasPrefix(candidate) { return 140 }
            if candidate.count >= 3 {
                if title.contains(candidate) { return 140 }
                if labels.contains(where: { $0.hasPrefix(candidate) || $0.contains(candidate) }) { return 140 }
            }
        }
        return 0
    }

    static func isSubsequence(_ needle: String, in haystack: String) -> Bool {
        guard !needle.isEmpty else { return true }
        var idx = needle.startIndex
        for ch in haystack {
            if ch == needle[idx] {
                idx = needle.index(after: idx)
                if idx == needle.endIndex { return true }
            }
        }
        return false
    }

    // MARK: Helpers

    static func titleWords(_ title: String) -> [String] {
        title.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
    }

    /// Main registrable label of a host (`app.slack.com` -> `slack`, `login.example.co.uk` -> `example`).
    static func primaryDomainLabel(_ host: String) -> String? {
        var h = host.lowercased()
        for prefix in ["app.", "auth.", "login.", "accounts.", "account.", "id.", "sso.", "my.", "web."] where h.hasPrefix(prefix) {
            h = String(h.dropFirst(prefix.count))
            break
        }
        let parts = h.split(separator: ".").map(String.init)
        guard !parts.isEmpty else { return nil }
        if parts.count == 1 { return parts[0] }
        let secondLevelTLDs: Set<String> = ["co", "com", "org", "net", "gov", "edu", "ac"]
        if parts.count >= 3, let last = parts.last, last.count == 2, secondLevelTLDs.contains(parts[parts.count - 2]) {
            return parts[parts.count - 3]
        }
        return parts[parts.count - 2]
    }
}

// MARK: - Password & Passphrase Generator (SecRandomCopyBytes)

enum ProtonPassGenerator {
    struct PasswordOptions: Equatable, Sendable {
        var length: Int = 20
        var includeUppercase: Bool = true
        var includeLowercase: Bool = true
        var includeDigits: Bool = true
        var includeSymbols: Bool = true
    }

    struct PassphraseOptions: Equatable, Sendable {
        var wordCount: Int = 6
        var separator: String = "-"
        var capitalize: Bool = false
        var appendNumber: Bool = false
    }

    static let passwordLengthRange = 8...64
    static let passphraseWordRange = 3...12

    private static let uppercaseSet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ")
    private static let lowercaseSet = Array("abcdefghijklmnopqrstuvwxyz")
    private static let digitSet = Array("0123456789")
    private static let symbolSet = Array("!@#$%^&*()-_=+[]{};:,.?/~")

    // MARK: Secure randomness

    /// Cryptographically secure random 32-bit value; `nil` if the system RNG fails (never falls back to a weak source).
    static func secureRandomUInt32() -> UInt32? {
        var value: UInt32 = 0
        let status = withUnsafeMutableBytes(of: &value) { buffer -> Int32 in
            guard let base = buffer.baseAddress else { return errSecParam }
            return SecRandomCopyBytes(kSecRandomDefault, MemoryLayout<UInt32>.size, base)
        }
        return status == errSecSuccess ? value : nil
    }

    /// Uniform random integer in `0..<upperBound` using rejection sampling (no modulo bias).
    static func secureRandomIndex(upperBound: Int) -> Int? {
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
    static func generatePassword(_ options: PasswordOptions) -> String? {
        let selectedPools = pools(for: options)
        guard !selectedPools.isEmpty else { return nil }

        let length = min(max(options.length, max(selectedPools.count, passwordLengthRange.lowerBound)), 128)
        let union = selectedPools.flatMap { $0 }

        var chars: [Character] = []
        chars.reserveCapacity(length)
        for pool in selectedPools {
            guard let idx = secureRandomIndex(upperBound: pool.count) else { return nil }
            chars.append(pool[idx])
        }
        while chars.count < length {
            guard let idx = secureRandomIndex(upperBound: union.count) else { return nil }
            chars.append(union[idx])
        }

        // Fisher-Yates shuffle so the guaranteed characters are not in predictable positions.
        var i = chars.count - 1
        while i > 0 {
            guard let j = secureRandomIndex(upperBound: i + 1) else { return nil }
            chars.swapAt(i, j)
            i -= 1
        }
        return String(chars)
    }

    static func passwordEntropyBits(_ options: PasswordOptions) -> Double {
        let poolSize = pools(for: options).reduce(0) { $0 + $1.count }
        guard poolSize > 1 else { return 0 }
        let length = min(max(options.length, passwordLengthRange.lowerBound), 128)
        return Double(length) * log2(Double(poolSize))
    }

    // MARK: Passphrase

    static func generatePassphrase(_ options: PassphraseOptions) -> String? {
        let count = min(max(options.wordCount, passphraseWordRange.lowerBound), passphraseWordRange.upperBound)
        var words: [String] = []
        for _ in 0..<count {
            guard let idx = secureRandomIndex(upperBound: wordList.count) else { return nil }
            let word = wordList[idx]
            words.append(options.capitalize ? String(word.prefix(1)).uppercased() + String(word.dropFirst()) : word)
        }
        var phrase = words.joined(separator: options.separator)
        if options.appendNumber {
            guard let number = secureRandomIndex(upperBound: 100) else { return nil }
            phrase += options.separator + String(number)
        }
        return phrase
    }

    static func passphraseEntropyBits(_ options: PassphraseOptions) -> Double {
        let count = min(max(options.wordCount, passphraseWordRange.lowerBound), passphraseWordRange.upperBound)
        var bits = Double(count) * log2(Double(wordList.count))
        if options.appendNumber { bits += log2(100.0) }
        return bits
    }

    /// Curated list of short, distinct, easy-to-type words (uniformly sampled; entropy is log2(count) per word).
    static let wordList: [String] = [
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

// MARK: - Offline Vault Index Cache (Non-Secret Metadata Only)

/// Serialized snapshot of vault and item metadata kept on disk so the Proton Pass tab opens immediately
/// and refreshes in the background. Only non-secret fields (titles, usernames, emails, URLs, flags) are
/// stored; passwords, TOTP seeds, note bodies, card numbers, CVVs and private keys are never persisted.
struct ProtonPassOfflineCacheSnapshot: Codable, Equatable, Sendable {
    static let currentVersion = 1

    struct CachedVault: Codable, Equatable, Sendable {
        let shareId: String
        let name: String
        let itemCount: Int?
        let lastUpdated: Date?

        init(_ vault: ProtonPassVault) {
            self.shareId = vault.shareId
            self.name = vault.name
            self.itemCount = vault.itemCount
            self.lastUpdated = vault.lastUpdated
        }

        func toVault() -> ProtonPassVault {
            ProtonPassVault(
                shareId: shareId,
                name: name,
                itemCount: itemCount,
                lastUpdated: lastUpdated
            )
        }
    }

    struct CachedItem: Codable, Equatable, Sendable {
        let shareId: String
        let itemId: String
        let title: String
        let type: ProtonPassItemType
        let vaultName: String
        let username: String?
        let email: String?
        let urls: [String]
        let hasTotp: Bool
        let hasPassword: Bool
        let hasNote: Bool
        let summary: String?
        let searchBlob: String
        let modifiedAt: Date?
        let pinned: Bool
        let sharedWithMe: Bool
        let isFavorite: Bool
        let hasPasskey: Bool
        let attachmentCount: Int

        init(_ item: ProtonPassItem) {
            self.shareId = item.shareId
            self.itemId = item.itemId
            self.title = item.title
            self.type = item.type
            self.vaultName = item.vaultName
            self.username = item.username
            self.email = item.email
            self.urls = item.urls
            self.hasTotp = item.hasTotp
            self.hasPassword = item.hasPassword
            self.hasNote = item.hasNote
            self.summary = item.summary
            self.searchBlob = item.searchBlob
            self.modifiedAt = item.modifiedAt
            self.pinned = item.pinned
            self.sharedWithMe = item.sharedWithMe
            self.isFavorite = item.isFavorite
            self.hasPasskey = item.hasPasskey
            self.attachmentCount = item.attachmentCount
        }

        func toItem() -> ProtonPassItem {
            ProtonPassItem(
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
        }
    }

    let version: Int
    let savedAt: Date
    let accountEmail: String?
    let vaults: [CachedVault]
    let items: [CachedItem]

    init(
        version: Int = ProtonPassOfflineCacheSnapshot.currentVersion,
        savedAt: Date,
        accountEmail: String?,
        vaults: [ProtonPassVault],
        items: [ProtonPassItem]
    ) {
        self.version = version
        self.savedAt = savedAt
        self.accountEmail = accountEmail
        self.vaults = vaults.map(CachedVault.init)
        self.items = items.map(CachedItem.init)
    }

    func toVaults() -> [ProtonPassVault] {
        vaults.map { $0.toVault() }
    }

    func toItems() -> [ProtonPassItem] {
        items.map { $0.toItem() }
    }
}

/// Persists `ProtonPassOfflineCacheSnapshot` in a `0600` file under
/// `~/Library/Application Support/orvios/proton-pass-cache.json`, excluded from backups.
/// All async operations serialize through a single FIFO queue so a delete can never race an older save.
/// A cache left by an older build in `Application Support/boringNotch` is copied over once on first load.
enum ProtonPassOfflineCacheStore {
    private static let ioQueue = DispatchQueue(label: "com.orvoss.orvios.protonpass.cache-io", qos: .utility)
    private static let fileName = "proton-pass-cache.json"

    static var defaultFileURL: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("orvios", isDirectory: true)
            .appendingPathComponent(fileName, isDirectory: false)
    }

    private static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        return encoder
    }

    private static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return decoder
    }

    static func load(from fileURL: URL? = nil) -> ProtonPassOfflineCacheSnapshot? {
        if fileURL == nil, let defaultURL = defaultFileURL {
            LegacyStorageMigration.migrateFileIfNeeded(to: defaultURL)
        }
        guard let url = fileURL ?? defaultFileURL,
              let data = try? Data(contentsOf: url),
              let snapshot = try? makeDecoder().decode(ProtonPassOfflineCacheSnapshot.self, from: data),
              snapshot.version == ProtonPassOfflineCacheSnapshot.currentVersion else {
            return nil
        }
        return snapshot
    }

    @discardableResult
    static func save(_ snapshot: ProtonPassOfflineCacheSnapshot, to fileURL: URL? = nil) -> Bool {
        guard let destURL = fileURL ?? defaultFileURL,
              let data = try? makeEncoder().encode(snapshot) else {
            return false
        }
        return writePrivateFile(data, to: destURL)
    }

    static func delete(at fileURL: URL? = nil) {
        guard let url = fileURL ?? defaultFileURL else { return }
        try? FileManager.default.removeItem(at: url)
        if fileURL == nil {
            LegacyStorageMigration.removeLegacyFile(named: fileName)
        }
    }

    static func loadAsync(from fileURL: URL? = nil) async -> ProtonPassOfflineCacheSnapshot? {
        await withCheckedContinuation { continuation in
            ioQueue.async {
                continuation.resume(returning: load(from: fileURL))
            }
        }
    }

    static func enqueueSave(_ snapshot: ProtonPassOfflineCacheSnapshot, to fileURL: URL? = nil) {
        ioQueue.async {
            _ = save(snapshot, to: fileURL)
        }
    }

    static func enqueueDelete(at fileURL: URL? = nil) {
        ioQueue.async {
            delete(at: fileURL)
        }
    }

    private static func writePrivateFile(_ data: Data, to destURL: URL) -> Bool {
        let dir = destURL.deletingLastPathComponent()
        let fm = FileManager.default
        do {
            try fm.createDirectory(
                at: dir,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: NSNumber(value: 0o700)]
            )
        } catch {
            return false
        }
        try? fm.setAttributes([.posixPermissions: NSNumber(value: 0o700)], ofItemAtPath: dir.path)
        excludeFromBackup(dir)

        let tempURL = dir.appendingPathComponent(".\(destURL.lastPathComponent).\(UUID().uuidString).tmp", isDirectory: false)
        guard fm.createFile(
            atPath: tempURL.path,
            contents: data,
            attributes: [.posixPermissions: NSNumber(value: 0o600)]
        ) else {
            return false
        }

        do {
            if fm.fileExists(atPath: destURL.path) {
                _ = try fm.replaceItemAt(destURL, withItemAt: tempURL)
            } else {
                try fm.moveItem(at: tempURL, to: destURL)
            }
            try? fm.setAttributes([.posixPermissions: NSNumber(value: 0o600)], ofItemAtPath: destURL.path)
            excludeFromBackup(destURL)
            return true
        } catch {
            try? fm.removeItem(at: tempURL)
            return false
        }
    }

    private static func excludeFromBackup(_ url: URL) {
        var target = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? target.setResourceValues(values)
    }
}
