//
//  OmniaModels.swift
//  boringNotch
//
//  Models, brand colours and settings keys for the omnia (Matrix bridge hub) integration.
//

import Defaults
import Foundation
import SwiftUI

// MARK: - Network

/// A chat network bridged into omnia by a mautrix bridge. The raw value is the bridge's name on the omnia server:
/// its bot is `@<bridge>bot` and its ghost users (the people on that network) are `@<bridge>_<id>`.
enum OmniaNetwork: String, CaseIterable, Codable, Hashable, Identifiable, Sendable {
    case whatsapp
    case signal
    case telegram
    case gmessages
    case instagram
    case meta
    case discord
    case linkedin

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .whatsapp: return "WhatsApp"
        case .signal: return "Signal"
        case .telegram: return "Telegram"
        case .gmessages: return "Google Messages"
        case .instagram: return "Instagram"
        case .meta: return "Messenger"
        case .discord: return "Discord"
        case .linkedin: return "LinkedIn"
        }
    }

    var primaryColor: Color {
        switch self {
        case .whatsapp: return OmniaBrand.requiredColor("#25D366")
        case .signal: return OmniaBrand.requiredColor("#3A76F0")
        case .telegram: return OmniaBrand.requiredColor("#26A5E4")
        case .gmessages: return OmniaBrand.requiredColor("#1A73E8")
        case .instagram: return OmniaBrand.requiredColor("#E4405F")
        case .meta: return OmniaBrand.requiredColor("#0866FF")
        case .discord: return OmniaBrand.requiredColor("#5865F2")
        case .linkedin: return OmniaBrand.requiredColor("#0A66C2")
        }
    }

    /// Colour stops of the network's icon gradient (bottom left to top right), or `nil` when the badge is `primaryColor`.
    var gradientColors: [Color]? {
        switch self {
        case .instagram:
            return ["#FEDA75", "#FA7E1E", "#D62976", "#962FBF", "#4F5BD5"].map(OmniaBrand.requiredColor)
        case .meta:
            return ["#0099FF", "#A033FF", "#FF5280", "#FF7061"].map(OmniaBrand.requiredColor)
        default:
            return nil
        }
    }

    /// The Meta bridge names Messenger users `@facebook_<id>` (its own template), not after the bridge.
    private var ghostPrefixes: [String] {
        switch self {
        case .meta: return ["meta", "facebook"]
        default: return [rawValue]
        }
    }

    /// The network with this bridge name, if any.
    static func fromBridge(_ name: String) -> OmniaNetwork? {
        OmniaNetwork(rawValue: name)
    }

    /// The network whose bridge bot or ghost user `userID` is, if any.
    static func fromUserID(_ userID: String) -> OmniaNetwork? {
        let local = localpart(of: userID)
        return allCases.first { network in
            local == "\(network.rawValue)bot"
                || network.ghostPrefixes.contains { local.hasPrefix("\($0)_") }
        }
    }

    /// Whether `userID` is a bridge's bot, rather than a ghost user or a person on omnia.
    static func isBridgeBot(_ userID: String) -> Bool {
        let local = localpart(of: userID)
        return allCases.contains { local == "\($0.rawValue)bot" }
    }

    /// `@local:server` to `local`.
    private static func localpart(of userID: String) -> String {
        var id = Substring(userID)
        if id.hasPrefix("@") { id = id.dropFirst() }
        if let colon = id.firstIndex(of: ":") { id = id[..<colon] }
        return String(id)
    }
}

// MARK: - Settings enums

enum OmniaDefaultFilter: String, CaseIterable, Defaults.Serializable, Sendable {
    case unread = "unread"
    case all = "all"

    var displayName: String {
        switch self {
        case .unread: return "Unread"
        case .all: return "All Chats"
        }
    }
}

enum OmniaClosedNotchMode: String, CaseIterable, Defaults.Serializable, Sendable {
    case sneakPeekOnly = "sneakPeekOnly"
    case unreadWhenIdle = "unreadWhenIdle"
    case off = "off"

    var displayName: String {
        switch self {
        case .sneakPeekOnly: return "Sneak Peeks and Calls Only"
        case .unreadWhenIdle: return "Unread Badge When Idle"
        case .off: return "Off"
        }
    }
}

// MARK: - Session

struct OmniaCredentials: Codable, Equatable, Sendable {
    let homeserverURL: String
    let userID: String
    let deviceID: String
    let accessToken: String
}

// MARK: - Messages and chats

struct OmniaReactionSummary: Identifiable, Equatable, Sendable {
    var id: String { emoji }
    let emoji: String
    let count: Int
    let includesMe: Bool
    let myEventID: String?
}

/// Delivery state of one of the user's own messages.
enum OmniaSendState: Equatable, Sendable {
    case sent
    case sending
    case failed(String)

    var isFailed: Bool {
        if case .failed = self { return true }
        return false
    }
}

struct OmniaMessage: Identifiable, Equatable, Sendable {
    let id: String
    let roomID: String
    let senderID: String
    let senderName: String
    let body: String
    let msgtype: String
    let timestamp: Date
    let isFromMe: Bool
    let isEncrypted: Bool
    let isRedacted: Bool
    let isLocalEcho: Bool
    let replyToBody: String?
    let replyToSender: String?
    let mediaThumbnailMXC: String?
    var reactions: [OmniaReactionSummary]
    var sendState: OmniaSendState = .sent
    var isEdited: Bool = false
    /// The event being replied to (`m.relates_to.m.in_reply_to.event_id`), if any.
    var replyToEventID: String? = nil
    /// The full-size media `mxc://` URI (images, video, audio, files, stickers).
    var mediaMXC: String? = nil
    var mediaFileName: String? = nil
    var mediaMimeType: String? = nil
    var mediaSizeBytes: Int64? = nil

    var isMedia: Bool {
        switch msgtype {
        case "m.image", "m.video", "m.audio", "m.file", "m.sticker": return true
        default: return false
        }
    }

    /// A one-line summary for chat rows and sneak peeks (collapses newlines and extra whitespace).
    var previewText: String {
        if isRedacted { return "Message removed" }
        if isEncrypted { return "Encrypted message" }
        let trimmed = Self.collapsedWhitespace(body)
        let mediaLabel: String
        switch msgtype {
        case "m.image": mediaLabel = "Photo"
        case "m.video": mediaLabel = "Video"
        case "m.audio": mediaLabel = "Voice message"
        case "m.file": mediaLabel = "File"
        case "m.sticker": mediaLabel = "Sticker"
        default: return trimmed
        }
        // Media events carry the file name as body unless the sender added a caption.
        return trimmed.isEmpty || Self.looksLikeFilename(trimmed) ? mediaLabel : trimmed
    }

    private static func collapsedWhitespace(_ text: String) -> String {
        let parts = text.split(whereSeparator: \.isWhitespace)
        return parts.joined(separator: " ")
    }

    private static func looksLikeFilename(_ text: String) -> Bool {
        guard !text.contains(where: \.isWhitespace),
              let dot = text.lastIndex(of: "."),
              dot != text.startIndex
        else { return false }
        let ext = text[text.index(after: dot)...]
        return (1...5).contains(ext.count) && ext.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) }
    }
}

struct OmniaChat: Identifiable, Equatable, Sendable {
    let id: String
    let memberRoomIDs: [String]
    let displayName: String
    let avatarMXC: String?
    let networks: [OmniaNetwork]
    let lastMessage: OmniaMessage?
    let lastMessageTimestamp: Date
    let unreadCount: Int
    let highlightCount: Int
    let isMarkedUnread: Bool
    let isMuted: Bool
    let isPinned: Bool
    let isLowPriority: Bool
    let isDirect: Bool
    let isEncryptedRoom: Bool
    let typingUsers: [String]
    let verificationCode: String?
    let snoozedUntil: Date?
    let effectiveSendRoomID: String

    var isUnread: Bool { unreadCount > 0 || highlightCount > 0 || isMarkedUnread }
    var primaryNetwork: OmniaNetwork? { networks.first }
}

/// A pending room invitation (`rooms.invite` in /sync).
struct OmniaInvite: Identifiable, Codable, Equatable, Sendable {
    var id: String { roomID }
    let roomID: String
    let name: String
    let inviterName: String?
    let avatarMXC: String?
    let isDirect: Bool
}

/// One room a merged chat can send to (shown in the network switcher).
struct OmniaSendTarget: Identifiable, Equatable, Sendable {
    var id: String { roomID }
    let roomID: String
    let network: OmniaNetwork?
    let title: String
    let isSelected: Bool
    let isEncrypted: Bool
}

// MARK: - Calls, bridge health, sneak peeks

struct OmniaCallAlert: Identifiable, Equatable, Sendable {
    let id: String
    let state: String
    let callerName: String
    let number: String?
    let app: String?
    let deviceName: String?
    let receivedAt: Date

    var isRinging: Bool { state == "ringing" }
}

struct OmniaBridgeIssue: Identifiable, Codable, Equatable, Sendable {
    enum Severity: String, Sendable {
        case warning
        case error
    }

    var id: String { network }
    let network: String
    let state: String
    let message: String?
    let needsPhone: Bool

    var omniaNetwork: OmniaNetwork? {
        OmniaNetwork.fromBridge(network)
    }

    var displayName: String {
        omniaNetwork?.displayName ?? network.capitalized
    }

    var severity: Severity {
        switch state {
        case "BRIDGE_DOWN", "BAD_CREDENTIALS", "LOGGED_OUT", "UNKNOWN_ERROR":
            return .error
        default:
            return .warning
        }
    }

    var summary: String {
        if needsPhone {
            return "\(displayName) needs your phone"
        }
        switch state {
        case "BRIDGE_DOWN":
            return "\(displayName) bridge is down"
        case "BAD_CREDENTIALS", "LOGGED_OUT":
            return "\(displayName) needs login"
        case "TRANSIENT_DISCONNECT", "CONNECTING":
            return "\(displayName) reconnecting"
        default:
            return message ?? "\(displayName) issue (\(state.lowercased()))"
        }
    }
}

struct OmniaSneakPeekItem: Identifiable, Equatable, Sendable {
    let id: String
    let roomID: String
    let chatName: String
    let senderName: String?
    let preview: String
    let network: OmniaNetwork?
    let avatarMXC: String?
    let verificationCode: String?
    let timestamp: Date
}

// MARK: - Account data

struct OmniaRoomMapEntry: Codable, Equatable, Sendable {
    let network: String?
    let lastMessageAt: Int64?

    var omniaNetwork: OmniaNetwork? {
        network.flatMap { OmniaNetwork.fromBridge($0) }
    }
}

struct OmniaFolder: Identifiable, Codable, Equatable, Sendable {
    let id: String
    let name: String
    let roomIDs: [String]
    let muted: Bool
    let pinned: Bool
}

struct OmniaChatOverride: Codable, Equatable, Sendable {
    let name: String?
    let avatar: String?
}

struct OmniaReminder: Codable, Equatable, Sendable {
    let roomID: String
    let at: Int64
    let name: String?
    let snoozedAt: Int64?
    let returned: Bool
}

struct OmniaAccountDataState: Codable, Equatable, Sendable {
    var roomMap: [String: OmniaRoomMapEntry] = [:]
    var hiddenRoomIDs: Set<String> = []
    var hiddenFolderIDs: Set<String> = []
    var folders: [OmniaFolder] = []
    var archivedRooms: [String: Int64] = [:]
    var mergedChats: [[String]] = []
    var chatOverrides: [String: OmniaChatOverride] = [:]
    var mutedUntil: [String: Int64] = [:]
    var networkNotifications: [String: String] = [:]
    var favouriteReactions: [String] = ["👍", "❤️", "😂", "😮", "😢", "🙏"]
    var reminders: [String: OmniaReminder] = [:]
    var noteToSelfRoomID: String? = nil
    var noteToSelfSetUp: Bool = false
    var bridgeIssues: [OmniaBridgeIssue] = []
    var statusCheckedAt: Int64? = nil
    var appearanceAccent: String? = nil
    var appearanceMyBubble: String? = nil
    var appearanceOtherBubble: String? = nil
    var appearanceDarkBackground: String? = nil
    var appearanceLightBackground: String? = nil
    var appearanceShowMessageTimes: Bool = false
    var appearanceMode: String? = nil
    var appearanceChangedAt: Int64 = 0

    /// Whether the room is hidden: hidden itself, in a hidden folder, or sharing a merged chat with a hidden room.
    func isRoomHidden(_ roomID: String) -> Bool {
        if isHiddenDirectly(roomID) { return true }
        return mergedChats.contains { group in
            group.contains(roomID) && group.contains(where: isHiddenDirectly)
        }
    }

    private func isHiddenDirectly(_ roomID: String) -> Bool {
        if hiddenRoomIDs.contains(roomID) { return true }
        return folders.contains { folder in
            hiddenFolderIDs.contains(folder.id) && folder.roomIDs.contains(roomID)
        }
    }
}

// MARK: - Brand

enum OmniaBrand {
    /// `#9171F9`
    static let purple = Color(red: 0.569, green: 0.443, blue: 0.976)
    /// `#7B5CF5`
    static let purpleBadge = Color(red: 0.482, green: 0.361, blue: 0.961)

    /// Parses `#RRGGBB` or `#AARRGGBB` (the `#` is optional); `nil` for anything else.
    static func color(fromHex hex: String?) -> Color? {
        guard var digits = hex?.trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
        if digits.hasPrefix("#") { digits.removeFirst() }
        guard digits.count == 6 || digits.count == 8,
              let value = UInt32(digits, radix: 16)
        else { return nil }
        let alpha: Double
        let rgb: UInt32
        if digits.count == 8 {
            alpha = Double((value >> 24) & 0xFF) / 255
            rgb = value & 0x00FF_FFFF
        } else {
            alpha = 1
            rgb = value
        }
        return Color(
            .sRGB,
            red: Double((rgb >> 16) & 0xFF) / 255,
            green: Double((rgb >> 8) & 0xFF) / 255,
            blue: Double(rgb & 0xFF) / 255,
            opacity: alpha
        )
    }

    /// For the compile-time constants above; falls back to the omnia purple if one is ever malformed.
    fileprivate static func requiredColor(_ hex: String) -> Color {
        color(fromHex: hex) ?? purple
    }
}

// MARK: - Persisted sync filter

struct OmniaSavedSyncFilter: Codable, Equatable, Defaults.Serializable, Sendable {
    let homeserverURL: String
    let userID: String
    let version: Int
    let filterID: String
}

// MARK: - Settings keys

extension Defaults.Keys {
    static let enableOmnia = Key<Bool>("enableOmnia", default: true)
    static let omniaHomeserverURL = Key<String>("omniaHomeserverURL", default: "https://hermes.tail20ea33.ts.net:8448")
    static let omniaDefaultFilter = Key<OmniaDefaultFilter>("omniaDefaultFilter", default: .unread)
    static let omniaMarkReadOnReply = Key<Bool>("omniaMarkReadOnReply", default: true)
    static let omniaMarkReadOnCopyCode = Key<Bool>("omniaMarkReadOnCopyCode", default: false)
    static let omniaClosedNotchMode = Key<OmniaClosedNotchMode>("omniaClosedNotchMode", default: .sneakPeekOnly)
    static let omniaSneakPeekEnabled = Key<Bool>("omniaSneakPeekEnabled", default: true)
    static let omniaHidePreviewText = Key<Bool>("omniaHidePreviewText", default: false)
    static let omniaShow2FABanner = Key<Bool>("omniaShow2FABanner", default: true)
    static let omniaShowCallAlerts = Key<Bool>("omniaShowCallAlerts", default: true)
    static let omniaLastSignedInUser = Key<String>("omniaLastSignedInUser", default: "")
    static let omniaSavedSyncFilter = Key<OmniaSavedSyncFilter?>("omniaSavedSyncFilter", default: nil)
}
