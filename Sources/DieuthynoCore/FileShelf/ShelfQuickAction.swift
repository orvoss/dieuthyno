import Foundation

/// Target type for a Quick Send action displayed in the File Shelf floating action dock.
public enum ShelfQuickActionKind: Codable, Equatable, Hashable, Sendable {
    case airDrop
    case messages
    case mail
    case shareSheet
    case copyToClipboard
    case application(bundleIdentifier: String, appPath: String?, displayName: String)

    private enum CodingKeys: String, CodingKey {
        case type
        case bundleIdentifier
        case appPath
        case displayName
    }

    private enum KindType: String, Codable {
        case airDrop
        case messages
        case mail
        case shareSheet
        case copyToClipboard
        case application
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let type = try container.decode(KindType.self, forKey: .type)
        switch type {
        case .airDrop:
            self = .airDrop
        case .messages:
            self = .messages
        case .mail:
            self = .mail
        case .shareSheet:
            self = .shareSheet
        case .copyToClipboard:
            self = .copyToClipboard
        case .application:
            let bundleID = try container.decode(String.self, forKey: .bundleIdentifier)
            let appPath = try container.decodeIfPresent(String.self, forKey: .appPath)
            let displayName = try container.decodeIfPresent(String.self, forKey: .displayName) ?? bundleID
            self = .application(bundleIdentifier: bundleID, appPath: appPath, displayName: displayName)
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .airDrop:
            try container.encode(KindType.airDrop, forKey: .type)
        case .messages:
            try container.encode(KindType.messages, forKey: .type)
        case .mail:
            try container.encode(KindType.mail, forKey: .type)
        case .shareSheet:
            try container.encode(KindType.shareSheet, forKey: .type)
        case .copyToClipboard:
            try container.encode(KindType.copyToClipboard, forKey: .type)
        case .application(let bundleIdentifier, let appPath, let displayName):
            try container.encode(KindType.application, forKey: .type)
            try container.encode(bundleIdentifier, forKey: .bundleIdentifier)
            try container.encodeIfPresent(appPath, forKey: .appPath)
            try container.encode(displayName, forKey: .displayName)
        }
    }
}

/// A configurable Quick Send target (system sharing service, built-in action, or macOS application)
/// shown as a circular bubble beneath the floating File Shelf card.
public struct ShelfQuickAction: Codable, Identifiable, Equatable, Hashable, Sendable {
    public static let maxActions = 8

    public let id: String
    public let kind: ShelfQuickActionKind

    public init(kind: ShelfQuickActionKind) {
        self.kind = kind
        self.id = Self.stableID(for: kind)
    }

    public static let airDrop = ShelfQuickAction(kind: .airDrop)
    public static let messages = ShelfQuickAction(kind: .messages)
    public static let mail = ShelfQuickAction(kind: .mail)
    public static let shareSheet = ShelfQuickAction(kind: .shareSheet)
    public static let copyToClipboard = ShelfQuickAction(kind: .copyToClipboard)

    public static func application(
        bundleIdentifier: String,
        appPath: String? = nil,
        displayName: String
    ) -> ShelfQuickAction {
        let trimmedBundle = bundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedName = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedPath = appPath?.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectivePath = (trimmedPath?.isEmpty == false) ? trimmedPath : nil
        let effectiveName = trimmedName.isEmpty ? trimmedBundle : trimmedName
        return ShelfQuickAction(
            kind: .application(
                bundleIdentifier: trimmedBundle,
                appPath: effectivePath,
                displayName: effectiveName
            )
        )
    }

    /// Default set of Quick Send bubbles shown below the floating shelf.
    public static let defaultActions: [ShelfQuickAction] = [
        .airDrop,
        .messages,
        .mail,
        .shareSheet
    ]

    /// All built-in non-app actions that users can add or restore.
    public static let builtInActions: [ShelfQuickAction] = [
        .airDrop,
        .messages,
        .mail,
        .shareSheet,
        .copyToClipboard
    ]

    public var displayName: String {
        switch kind {
        case .airDrop:
            return "AirDrop"
        case .messages:
            return "Messages"
        case .mail:
            return "Mail"
        case .shareSheet:
            return "Share Sheet"
        case .copyToClipboard:
            return "Copy to Clipboard"
        case .application(_, _, let displayName):
            return displayName
        }
    }

    public var subtitle: String {
        switch kind {
        case .airDrop, .messages, .mail, .shareSheet:
            return "System Service"
        case .copyToClipboard:
            return "Built-in Action"
        case .application(let bundleIdentifier, let appPath, _):
            return appPath ?? bundleIdentifier
        }
    }

    public var isBuiltIn: Bool {
        switch kind {
        case .application:
            return false
        case .airDrop, .messages, .mail, .shareSheet, .copyToClipboard:
            return true
        }
    }

    public var isValid: Bool {
        switch kind {
        case .application(let bundleIdentifier, let appPath, _):
            let hasBundle = !bundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            let hasPath = !(appPath?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
            return hasBundle || hasPath
        case .airDrop, .messages, .mail, .shareSheet, .copyToClipboard:
            return true
        }
    }

    /// Deduplicates actions by stable `id`, drops invalid entries, and caps at `maxActions`.
    public static func sanitized(_ actions: [ShelfQuickAction]) -> [ShelfQuickAction] {
        var seen: Set<String> = []
        var result: [ShelfQuickAction] = []
        for action in actions {
            guard action.isValid else { continue }
            guard seen.insert(action.id).inserted else { continue }
            result.append(action)
            if result.count >= maxActions {
                break
            }
        }
        return result
    }

    private static func stableID(for kind: ShelfQuickActionKind) -> String {
        switch kind {
        case .airDrop:
            return "builtin.airdrop"
        case .messages:
            return "builtin.messages"
        case .mail:
            return "builtin.mail"
        case .shareSheet:
            return "builtin.shareSheet"
        case .copyToClipboard:
            return "builtin.copyToClipboard"
        case .application(let bundleIdentifier, let appPath, _):
            let normalizedBundle = bundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if !normalizedBundle.isEmpty {
                return "app.\(normalizedBundle)"
            }
            let normalizedPath = (appPath ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return "app.path.\(normalizedPath)"
        }
    }

    // MARK: - Codable

    private enum CodingKeys: String, CodingKey {
        case kind
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let decodedKind = try container.decode(ShelfQuickActionKind.self, forKey: .kind)
        self.init(kind: decodedKind)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(kind, forKey: .kind)
    }
}

/// Lossy decoding helper so an unknown future Quick Action kind never discards valid entries.
struct LossyShelfQuickActionArray: Decodable {
    let elements: [ShelfQuickAction]

    private struct IgnoredElement: Decodable {}

    init(from decoder: Decoder) throws {
        var container = try decoder.unkeyedContainer()
        var decoded: [ShelfQuickAction] = []
        while !container.isAtEnd {
            if let value = try? container.decode(ShelfQuickAction.self) {
                decoded.append(value)
            } else {
                _ = try? container.decode(IgnoredElement.self)
            }
        }
        self.elements = decoded
    }
}
