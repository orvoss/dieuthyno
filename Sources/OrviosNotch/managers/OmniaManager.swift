//
//  OmniaManager.swift
//  boringNotch
//
//  State, Matrix /sync loop, account data, quick reply, reactions, snooze,
//  sneak peeks, call alerts and deep-linking for the omnia integration.
//
//  Security: never log access tokens or message content.
//

import AppKit
import Combine
import Defaults
import Foundation
import ImageIO
import Network
import os
import OrviosCore
import SwiftUI

// MARK: - Inbox Filter

enum OmniaInboxFilter: String, CaseIterable, Identifiable, Sendable {
    case unread = "unread"
    case all = "all"
    case codes = "codes"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .unread: return "Unread"
        case .all: return "All"
        case .codes: return "Codes"
        }
    }
}

// MARK: - Notifications

extension Notification.Name {
    static let omniaKeyInputChanged = Notification.Name("omniaKeyInputChanged")
    static let omniaDidClickOutside = Notification.Name("omniaDidClickOutside")
    static let omniaOpenNotchToChat = Notification.Name("omniaOpenNotchToChat")
}

// MARK: - Persistent Sync Cache Types (nonisolated for background encoding/decoding)

private struct OmniaMemberInfo: Codable, Sendable {
    var displayName: String?
    var avatarMXC: String?
    var membership: String
}

private struct OmniaReactionRecord: Codable, Sendable {
    let sender: String
    let emoji: String
}

private struct OmniaEditRecord: Codable, Sendable {
    let body: String
    let ts: Int64
    /// Who sent the `m.replace` event. An edit only applies when this is the original message's sender.
    let sender: String?
}

private struct OmniaCachedRoomState: Codable, Sendable {
    let roomID: String
    let name: String?
    let avatarMXC: String?
    let isSpace: Bool
    let isEncrypted: Bool
    let bridgeProtocol: String?
    let bridgeBotID: String?
    let members: [String: OmniaMemberInfo]
    let heroes: [String]
    let joinedMemberCount: Int?
    let invitedMemberCount: Int?
    let eventsByID: [String: MatrixRawEvent]
    let timelineOrder: [String]
    let redactedEventIDs: Set<String>
    let reactionsByTarget: [String: [String: OmniaReactionRecord]]
    let reactionTargetByEventID: [String: String]
    let editsByTarget: [String: OmniaEditRecord]
    let notificationCount: Int
    let highlightCount: Int
    let isMarkedUnread: Bool
    let isMarkedUnreadLegacy: Bool?
    let isPinned: Bool
    let isLowPriority: Bool?
    let fullyReadEventID: String?
    let lastReadReceiptEventID: String?
    let lastReadReceiptTs: Int64?
    let lastActivityTs: Int64
    /// Optional so caches written by older versions still decode.
    let prevBatch: String?
}

private struct OmniaSyncCacheSnapshot: Codable, Sendable {
    static let currentVersion = 2

    let version: Int
    let homeserverURL: String
    let userID: String
    let nextBatch: String
    let directRoomIDs: [String]
    let accountData: OmniaAccountDataState
    let rooms: [OmniaCachedRoomState]
    /// Optional so caches written by older versions still decode.
    let invites: [OmniaInvite]?
}

// MARK: - Closed Notch State Slice

/// The handful of values the closed notch needs, so `ContentView` can observe this instead of
/// all of `OmniaManager`'s `@Published` properties (which change on every sync, typing event, etc).
/// `OmniaManager` keeps it in sync and only publishes when a value actually changes.
@MainActor
final class OmniaClosedNotchState: ObservableObject {
    /// `true` while the notch must not auto-close (the user is typing in omnia).
    @Published fileprivate(set) var isKeepingNotchOpen: Bool = false
    @Published fileprivate(set) var activeSneakPeek: OmniaSneakPeekItem? = nil
    @Published fileprivate(set) var activeCallAlert: OmniaCallAlert? = nil
    /// Unread messages across non-muted, non-snoozed chats.
    @Published fileprivate(set) var unreadCount: Int = 0
    /// Signed in, past the first sync and not currently failing.
    @Published fileprivate(set) var isConnected: Bool = false
    /// The verification code of `activeSneakPeek`, if it carries one.
    @Published fileprivate(set) var activeVerificationCode: String? = nil
    @Published fileprivate(set) var isSignedIn: Bool = false
    /// The code most recently copied (drives the "Copied" state of the sneak peek).
    @Published fileprivate(set) var copiedCode: String? = nil
    @Published fileprivate(set) var sneakPeekAvatar: NSImage? = nil
    @Published fileprivate(set) var accentColor: Color = OmniaBrand.purple

    fileprivate init() {}

    var shouldShowCall: Bool {
        Defaults[.enableOmnia] && Defaults[.omniaShowCallAlerts] && activeCallAlert != nil
    }

    var shouldShowSneakPeek: Bool {
        guard Defaults[.enableOmnia], let peek = activeSneakPeek else { return false }
        if peek.verificationCode != nil && Defaults[.omniaShow2FABanner] {
            return true
        }
        return Defaults[.omniaSneakPeekEnabled] && Defaults[.omniaClosedNotchMode] != .off
    }

    var shouldShowUnreadBadge: Bool {
        guard Defaults[.enableOmnia], isSignedIn, unreadCount > 0 else { return false }
        switch Defaults[.closedNotchDefaultView] {
        case .omnia:
            return true
        case .automatic:
            return Defaults[.omniaClosedNotchMode] == .unreadWhenIdle
        case .music, .aiUsage, .face, .cat, .none:
            return false
        }
    }

    // Each setter only assigns (and so only publishes) on a real change.
    fileprivate func apply(
        isKeepingNotchOpen: Bool,
        activeSneakPeek: OmniaSneakPeekItem?,
        activeCallAlert: OmniaCallAlert?,
        unreadCount: Int,
        isConnected: Bool,
        isSignedIn: Bool,
        copiedCode: String?,
        sneakPeekAvatar: NSImage?,
        accentColor: Color
    ) {
        if self.isKeepingNotchOpen != isKeepingNotchOpen { self.isKeepingNotchOpen = isKeepingNotchOpen }
        if self.activeSneakPeek != activeSneakPeek { self.activeSneakPeek = activeSneakPeek }
        if self.activeCallAlert != activeCallAlert { self.activeCallAlert = activeCallAlert }
        if self.unreadCount != unreadCount { self.unreadCount = unreadCount }
        if self.isConnected != isConnected { self.isConnected = isConnected }
        if self.isSignedIn != isSignedIn { self.isSignedIn = isSignedIn }
        if self.copiedCode != copiedCode { self.copiedCode = copiedCode }
        if self.sneakPeekAvatar !== sneakPeekAvatar { self.sneakPeekAvatar = sneakPeekAvatar }
        if self.accentColor != accentColor { self.accentColor = accentColor }
        let code = activeSneakPeek?.verificationCode
        if activeVerificationCode != code { activeVerificationCode = code }
    }
}

/// Asks the conversation view to focus its composer (e.g. from the closed-notch "Reply" pill).
struct OmniaComposerFocusRequest: Equatable {
    let chatID: String
    let token: UUID = UUID()
}

/// Least-recently-used bookkeeping for the in-memory image caches.
private struct OmniaLRUTracker {
    private var counter: UInt64 = 0
    private var stamps: [String: UInt64] = [:]

    mutating func touch(_ key: String) {
        counter &+= 1
        stamps[key] = counter
    }

    mutating func remove(_ key: String) {
        stamps.removeValue(forKey: key)
    }

    mutating func removeAll() {
        stamps.removeAll()
        counter = 0
    }

    func leastRecentlyUsed() -> String? {
        stamps.min { $0.value < $1.value }?.key
    }
}

/// `NSImage` isn't `Sendable`; images decoded off the main actor are handed over exactly once.
private struct OmniaDecodedImage: @unchecked Sendable {
    let image: NSImage
}

// MARK: - Manager

@MainActor
final class OmniaManager: ObservableObject {
    static let shared = OmniaManager()

    // MARK: Published State

    /// A tiny `ObservableObject` for `ContentView`'s closed-notch decisions, so it need not observe the whole manager.
    let closedNotchState = OmniaClosedNotchState()

    @Published private(set) var isSignedIn: Bool = false { didSet { syncClosedNotchState() } }
    @Published private(set) var signedInUserID: String? = nil
    @Published private(set) var homeserverURL: String = Defaults[.omniaHomeserverURL]
    @Published private(set) var isSyncing: Bool = false
    @Published private(set) var hasCompletedInitialSync: Bool = false { didSet { syncClosedNotchState() } }
    @Published private(set) var connectionError: String? = nil { didSet { syncClosedNotchState() } }

    @Published private(set) var chats: [OmniaChat] = []
    @Published var selectedChatID: String? = nil
    @Published private(set) var activeMessages: [OmniaMessage] = []
    /// Rooms whose history is being fetched right now (per room, so one slow room never blocks another).
    @Published private(set) var loadingMessageRoomIDs: Set<String> = []
    @Published private(set) var isLoadingEarlierMessages: Bool = false
    /// Whether the selected chat has older messages to show (cached or on the server).
    @Published private(set) var canLoadEarlierMessages: Bool = false

    @Published private(set) var totalUnreadCount: Int = 0 { didSet { syncClosedNotchState() } }
    @Published private(set) var unreadChatCount: Int = 0
    @Published private(set) var accountData: OmniaAccountDataState = OmniaAccountDataState() {
        didSet { syncClosedNotchState() }
    }

    @Published private(set) var activeCallAlert: OmniaCallAlert? = nil { didSet { syncClosedNotchState() } }
    @Published private(set) var activeSneakPeek: OmniaSneakPeekItem? = nil { didSet { syncClosedNotchState() } }
    @Published private(set) var avatarImages: [String: NSImage] = [:] { didSet { syncClosedNotchState() } }
    @Published private(set) var mediaImages: [String: NSImage] = [:]

    @Published var activeFilter: OmniaInboxFilter = .unread
    /// Free-text chat search; a non-empty query searches every chat regardless of `activeFilter`.
    @Published var searchQuery: String = ""
    /// The folder the chat list is narrowed to (`OmniaFolder.id`), or `nil` for no folder filter.
    @Published var selectedFolderID: String? = nil
    @Published var drafts: [String: String] = [:]
    @Published var isComposing: Bool = false {
        didSet {
            let value = isComposing
            composingLock.withLock { $0 = value }
            syncClosedNotchState()
        }
    }
    @Published private(set) var sendingRoomIDs: Set<String> = []
    @Published private(set) var sendError: String? = nil
    @Published private(set) var copiedCodeFeedback: String? = nil { didSet { syncClosedNotchState() } }

    /// Pending room invitations (`rooms.invite`).
    @Published private(set) var pendingInvites: [OmniaInvite] = []
    @Published private(set) var processingInviteIDs: Set<String> = []
    @Published private(set) var inviteError: String? = nil
    /// Per chat ID: the message being replied to / edited (shown above the composer).
    @Published private(set) var replyTargets: [String: OmniaMessage] = [:]
    @Published private(set) var editTargets: [String: OmniaMessage] = [:]
    /// Upload progress (0...1) by local echo transaction ID (`"local_<txnID>"` is the message ID).
    @Published private(set) var uploadProgress: [String: Double] = [:]
    @Published private(set) var composerFocusRequest: OmniaComposerFocusRequest? = nil
    /// Cached `NSWorkspace` lookup; refreshed on app launches rather than from SwiftUI `body`.
    @Published private(set) var isOmniaAppInstalled: Bool = false

    /// Thread-safe snapshot for non-`@MainActor` callers (e.g. `BoringViewModel.close()`).
    private nonisolated let composingLock = OSAllocatedUnfairLock(initialState: false)
    nonisolated var isComposingSnapshot: Bool {
        composingLock.withLock { $0 }
    }

    var isSending: Bool {
        !sendingRoomIDs.isEmpty
    }

    func isSending(in chat: OmniaChat) -> Bool {
        chat.memberRoomIDs.contains { sendingRoomIDs.contains($0) }
    }

    // MARK: Internal Types

    private enum LocalEchoState: Equatable {
        case sending
        case failed(String)
    }

    private struct LocalEcho {
        let txnID: String
        let roomID: String
        let body: String
        let msgtype: String
        let timestamp: Date
        var assignedEventID: String?
        var assignedAt: Date? = nil
        var state: LocalEchoState = .sending
        var replyToEventID: String? = nil
        var replyToBody: String? = nil
        var replyToSender: String? = nil
        /// Set for file/image echoes so a failed upload can be retried.
        var fileURL: URL? = nil
        /// `true` when `fileURL` is a temporary file we created (pasted image), deleted once done.
        var isTemporaryFile: Bool = false
    }

    private struct RoomState {
        let roomID: String
        var name: String?
        var avatarMXC: String?
        var isSpace: Bool = false
        var isEncrypted: Bool = false
        var bridgeProtocol: String?
        var bridgeBotID: String?
        var members: [String: OmniaMemberInfo] = [:]
        var heroes: [String] = []
        var joinedMemberCount: Int?
        var invitedMemberCount: Int?

        var eventsByID: [String: MatrixRawEvent] = [:]
        var timelineOrder: [String] = []
        var redactedEventIDs: Set<String> = []
        var reactionsByTarget: [String: [String: OmniaReactionRecord]] = [:]
        var reactionTargetByEventID: [String: String] = [:]
        var editsByTarget: [String: OmniaEditRecord] = [:]
        var localEchoes: [LocalEcho] = []

        var notificationCount: Int = 0
        var highlightCount: Int = 0
        var isMarkedUnread: Bool = false
        var isMarkedUnreadLegacy: Bool = false
        var isPinned: Bool = false
        var isLowPriority: Bool = false
        var fullyReadEventID: String?
        var lastReadReceiptEventID: String?
        var lastReadReceiptTs: Int64?
        var typingUserIDs: [String] = []

        var isAnyMarkedUnread: Bool {
            isMarkedUnread || isMarkedUnreadLegacy
        }
        var lastActivityTs: Int64 = 0
        var hasFetchedHistory: Bool = false
        /// Token to paginate backwards from (`timeline.prev_batch` or the last `/messages` `end`).
        var prevBatch: String?
        /// Set once `/messages` reports the start of the room.
        var hasReachedStart: Bool = false
        /// A limited sync dropped events between our last known event and the newest chunk.
        var needsBackfill: Bool = false

        /// Members that are currently in the room. Left, kicked and banned users stay in `members`
        /// only so older messages keep their sender's display name.
        var activeMemberIDs: [String] {
            members.compactMap { $0.value.membership == "join" ? $0.key : nil }.sorted()
        }
    }

    // MARK: Private Properties

    private var credentials: OmniaCredentials?
    private var syncTask: Task<Void, Never>?
    /// Bumped whenever a sync loop starts or is stopped, so an exiting loop never clears its successor's task.
    private var syncGeneration: UInt64 = 0
    private var nextBatch: String?
    private var syncFilterID: String?
    private var hasSyncedWithServerSinceLaunch: Bool = false

    private var rooms: [String: RoomState] = [:]
    private var directRoomIDs: Set<String> = []
    private var inFlightAvatars: Set<String> = []
    private var inFlightMedia: Set<String> = []
    private var inFlightDownloads: [String: Task<URL?, Never>] = [:]
    private let maxCachedAvatars = 150
    private let maxCachedMedia = 60
    private var avatarLRU = OmniaLRUTracker()
    private var mediaLRU = OmniaLRUTracker()
    /// MXC URLs that failed to load, retried only after `failedMXCTTL` (stops retry storms).
    private var failedMXCUntil: [String: Date] = [:]
    private let failedMXCTTL: TimeInterval = 300
    private var diskWritesSincePrune = 0

    private static let defaultMessageWindow = 30
    private static let messageWindowStep = 30
    /// How many messages of the selected chat are shown (grows with "Load earlier messages").
    private var activeMessageWindow = OmniaManager.defaultMessageWindow
    private var hasMoreLocalMessages = false
    private var gapBackfillRoomIDs: Set<String> = []
    private var deliveringTxnIDs: Set<String> = []
    private var uploadTasks: [String: Task<String, Error>] = [:]
    private var cancelledLocalReactionIDs: Set<String> = []
    private var sendRoomOverrides: [String: String] = [:]
    private var editReturnDrafts: [String: String] = [:]
    private var verificationCodeCache: [String: (body: String, code: String?)] = [:]
    private var echoMaintenanceTask: Task<Void, Never>?
    private var inviteErrorClearTask: Task<Void, Never>?
    private var resignKeyCheckTask: Task<Void, Never>?
    private var focusedFieldOwners: Set<String> = []

    private var sendingCountsByRoom: [String: Int] = [:]
    private var lastTypingSentAt: [String: Date] = [:]
    private var typingStopTasks: [String: Task<Void, Never>] = [:]

    private var sneakPeekHideTask: Task<Void, Never>?
    private var isSneakPeekHovered: Bool = false
    private var callAlertExpireTask: Task<Void, Never>?
    private var copiedFeedbackTask: Task<Void, Never>?
    private var sendErrorClearTask: Task<Void, Never>?
    private var snoozeWakeTask: Task<Void, Never>?
    private var saveCacheTask: Task<Void, Never>?
    private var reconnectDebounceTask: Task<Void, Never>?

    private var pathMonitor: NWPathMonitor?
    private let pathMonitorQueue = DispatchQueue(label: "com.orvoss.orvios.omnia.network")
    private var lastNetworkPathSignature: String?

    private var globalClickMonitor: Any?
    private var cancellables: Set<AnyCancellable> = []

    private let omniaBundleID = "au.dominicrichards.omnia"
    /// Kept in memory per room (older ones are dropped; "Load earlier messages" can fetch them again).
    private static let maxCachedEventsPerRoom = 400
    private static let maxPersistedEventsPerRoom = 10
    private static let maxMembersPerRoom = 300
    private static let maxTrackedReactionTargets = 400
    private static let maxRedactedIDsPerRoom = 800

    // Disk cache budgets (oldest files are deleted first).
    private nonisolated static let avatarCacheFolder = "omnia-avatars"
    private nonisolated static let mediaCacheFolder = "omnia-media"
    private nonisolated static let filesCacheFolder = "omnia-files"
    private nonisolated static let diskCacheBudgets: [(folder: String, maxBytes: Int64)] = [
        ("omnia-avatars", 24 * 1024 * 1024),
        ("omnia-media", 96 * 1024 * 1024),
        ("omnia-files", 256 * 1024 * 1024)
    ]

    // MARK: Init

    private init() {
        activeFilter = Defaults[.omniaDefaultFilter] == .all ? .all : .unread
        refreshOmniaAppInstalled()
        observeDefaults()
        observeSystemEvents()
        restoreSessionIfPossible()
        Task.detached(priority: .background) {
            Self.pruneDiskCaches()
        }
    }

    /// Pushes the few values the closed notch needs into `closedNotchState` (publishes only on change).
    private func syncClosedNotchState() {
        let avatar = activeSneakPeek?.avatarMXC.flatMap { avatarImages[$0] }
        closedNotchState.apply(
            isKeepingNotchOpen: isComposing,
            activeSneakPeek: activeSneakPeek,
            activeCallAlert: activeCallAlert,
            unreadCount: totalUnreadCount,
            isConnected: isSignedIn && hasCompletedInitialSync && connectionError == nil,
            isSignedIn: isSignedIn,
            copiedCode: copiedCodeFeedback,
            sneakPeekAvatar: avatar,
            accentColor: OmniaBrand.color(fromHex: accountData.appearanceAccent) ?? OmniaBrand.purple
        )
    }

    private func refreshOmniaAppInstalled() {
        let installed = NSWorkspace.shared.urlForApplication(withBundleIdentifier: omniaBundleID) != nil
        if isOmniaAppInstalled != installed {
            isOmniaAppInstalled = installed
        }
    }

    private func handleApplicationLaunched(bundleID: String?) {
        // The omnia app may have just been installed; re-check only when it could change the answer.
        if !isOmniaAppInstalled || bundleID == omniaBundleID {
            refreshOmniaAppInstalled()
        }
    }

    private func handleAppResignedActive() {
        if isComposing {
            endComposing()
        }
    }

    /// Cmd+Tab away from the (non-activating) notch panel: end composing unless one of our own
    /// windows (a popover, the file picker) took over key status.
    private func handleWindowResignedKey(_ window: NSWindow) {
        guard isComposing, window is BoringNotchWindow || window is BoringNotchSkyLightWindow else { return }
        resignKeyCheckTask?.cancel()
        resignKeyCheckTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard let self, !Task.isCancelled else { return }
            if self.isComposing && NSApp.keyWindow == nil {
                self.endComposing()
            }
        }
    }

    private func isCurrentSession(_ creds: OmniaCredentials) -> Bool {
        credentials == creds
    }

    private func observeDefaults() {
        Defaults.publisher(.enableOmnia)
            .dropFirst()
            .sink { [weak self] change in
                let enabled = change.newValue
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if enabled {
                        self.startNetworkMonitor()
                        if self.credentials != nil {
                            self.startSyncLoop()
                        } else {
                            self.restoreSessionIfPossible()
                        }
                    } else {
                        self.stopSyncLoop()
                        self.stopNetworkMonitor()
                        self.endComposing()
                        self.dismissSneakPeek()
                        self.dismissCallAlert()
                        if BoringViewCoordinator.shared.currentView == .omnia {
                            BoringViewCoordinator.shared.currentView = .home
                        }
                    }
                }
            }
            .store(in: &cancellables)

        Defaults.publisher(.omniaDefaultFilter)
            .dropFirst()
            .sink { [weak self] change in
                let filter = change.newValue
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.activeFilter = filter == .all ? .all : .unread
                }
            }
            .store(in: &cancellables)
    }

    private func observeSystemEvents() {
        NSWorkspace.shared.notificationCenter
            .publisher(for: NSWorkspace.didWakeNotification)
            .sink { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.scheduleReconnectAfterSystemEvent(delaySeconds: 1.5)
                }
            }
            .store(in: &cancellables)

        NSWorkspace.shared.notificationCenter
            .publisher(for: NSWorkspace.didLaunchApplicationNotification)
            .sink { [weak self] notification in
                let launched = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                let bundleID = launched?.bundleIdentifier
                Task { @MainActor [weak self] in
                    self?.handleApplicationLaunched(bundleID: bundleID)
                }
            }
            .store(in: &cancellables)

        // A stuck `isComposing` keeps the notch open and the panel key: end it when focus leaves the app.
        NotificationCenter.default
            .publisher(for: NSApplication.didResignActiveNotification)
            .sink { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.handleAppResignedActive()
                }
            }
            .store(in: &cancellables)

        NotificationCenter.default
            .publisher(for: NSWindow.didResignKeyNotification)
            .sink { [weak self] notification in
                guard let window = notification.object as? NSWindow else { return }
                Task { @MainActor [weak self] in
                    self?.handleWindowResignedKey(window)
                }
            }
            .store(in: &cancellables)

        if Defaults[.enableOmnia] {
            startNetworkMonitor()
        }
    }

    private func startNetworkMonitor() {
        guard pathMonitor == nil else { return }
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            let interfaces = path.availableInterfaces
                .map { "\($0.type):\($0.name)" }
                .sorted()
                .joined(separator: ",")
            let signature = "\(path.status)|\(interfaces)"
            let isSatisfied = path.status == .satisfied
            Task { @MainActor [weak self] in
                guard let self else { return }
                let previous = self.lastNetworkPathSignature
                self.lastNetworkPathSignature = signature
                guard previous != nil, previous != signature, isSatisfied else { return }
                self.scheduleReconnectAfterSystemEvent(delaySeconds: 1.2)
            }
        }
        monitor.start(queue: pathMonitorQueue)
        pathMonitor = monitor
    }

    private func stopNetworkMonitor() {
        pathMonitor?.cancel()
        pathMonitor = nil
        lastNetworkPathSignature = nil
    }

    private func scheduleReconnectAfterSystemEvent(delaySeconds: Double) {
        guard Defaults[.enableOmnia], credentials != nil else { return }
        reconnectDebounceTask?.cancel()
        reconnectDebounceTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delaySeconds))
            guard let self, !Task.isCancelled else { return }
            guard Defaults[.enableOmnia], self.credentials != nil else { return }
            self.reconnect()
        }
    }

    // MARK: Computed Helpers

    var selectedChat: OmniaChat? {
        guard let selectedChatID else { return nil }
        return chats.first { $0.id == selectedChatID }
    }

    /// Whether the selected chat is loading history (per-room flags, so unrelated rooms never show a spinner).
    var isLoadingMessages: Bool {
        guard let chat = selectedChat else { return false }
        return chat.memberRoomIDs.contains { loadingMessageRoomIDs.contains($0) }
    }

    var filteredChats: [OmniaChat] {
        let now = Date()
        let query = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)

        var result: [OmniaChat]
        if !query.isEmpty {
            // Searching looks through every chat, not just the active filter.
            result = chats.filter { chat in
                chat.displayName.localizedCaseInsensitiveContains(query)
                    || (chat.lastMessage.map { !$0.isEncrypted && $0.body.localizedCaseInsensitiveContains(query) } ?? false)
            }
        } else {
            switch activeFilter {
            case .unread:
                result = chats.filter { chat in
                    guard chat.isUnread,
                          !chat.isLowPriority,
                          chat.verificationCode == nil else { return false }
                    if let snoozedUntil = chat.snoozedUntil, snoozedUntil > now {
                        return false
                    }
                    return true
                }
            case .all:
                result = chats
            case .codes:
                result = chats.filter { $0.verificationCode != nil }
            }
        }

        if let folderID = selectedFolderID,
           let folder = accountData.folders.first(where: { $0.id == folderID }) {
            let folderRoomIDs = Set(folder.roomIDs)
            result = result.filter { chat in
                chat.memberRoomIDs.contains { folderRoomIDs.contains($0) }
            }
        }
        return result
    }

    /// Folders worth showing as filter pills (named, not hidden).
    var visibleFolders: [OmniaFolder] {
        accountData.folders.filter { folder in
            !accountData.hiddenFolderIDs.contains(folder.id)
                && !folder.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    var verificationCodeChatsCount: Int {
        chats.filter { $0.verificationCode != nil }.count
    }

    var favouriteReactions: [String] {
        accountData.favouriteReactions.isEmpty
            ? OmniaAccountDataParser.defaultFavouriteReactions
            : accountData.favouriteReactions
    }

    var accentColor: Color {
        OmniaBrand.color(fromHex: accountData.appearanceAccent) ?? OmniaBrand.purple
    }

    var myBubbleColor: Color {
        OmniaBrand.color(fromHex: accountData.appearanceMyBubble) ?? accentColor
    }

    var otherBubbleColor: Color {
        OmniaBrand.color(fromHex: accountData.appearanceOtherBubble) ?? Color.white.opacity(0.11)
    }

    var bridgeIssues: [OmniaBridgeIssue] {
        accountData.bridgeIssues
    }

    var hasBridgeError: Bool {
        accountData.bridgeIssues.contains { $0.severity == .error }
    }

    var noteToSelfChatID: String? {
        guard let roomID = accountData.noteToSelfRoomID else { return nil }
        if let chat = chats.first(where: { $0.id == roomID || $0.memberRoomIDs.contains(roomID) }) {
            return chat.id
        }
        return rooms[roomID] != nil ? roomID : nil
    }

    var shouldShowClosedNotchCall: Bool {
        Defaults[.enableOmnia] && Defaults[.omniaShowCallAlerts] && activeCallAlert != nil
    }

    var shouldShowClosedNotchSneakPeek: Bool {
        guard Defaults[.enableOmnia], let peek = activeSneakPeek else { return false }
        if peek.verificationCode != nil && Defaults[.omniaShow2FABanner] {
            return true
        }
        return Defaults[.omniaSneakPeekEnabled] && Defaults[.omniaClosedNotchMode] != .off
    }

    var shouldShowClosedNotchUnreadBadge: Bool {
        guard Defaults[.enableOmnia], isSignedIn, totalUnreadCount > 0 else { return false }
        switch Defaults[.closedNotchDefaultView] {
        case .omnia:
            return true
        case .automatic:
            return Defaults[.omniaClosedNotchMode] == .unreadWhenIdle
        case .music, .aiUsage, .face, .cat, .none:
            return false
        }
    }

    // MARK: Lifecycle & Authentication

    func startIfEnabled() {
        guard Defaults[.enableOmnia] else { return }
        startNetworkMonitor()
        if credentials == nil {
            restoreSessionIfPossible()
        } else if syncTask == nil {
            startSyncLoop()
        }
    }

    func stop() {
        saveSyncCacheNow()
        stopSyncLoop()
        stopNetworkMonitor()
        endComposing()
        sneakPeekHideTask?.cancel()
        callAlertExpireTask?.cancel()
        snoozeWakeTask?.cancel()
        saveCacheTask?.cancel()
        reconnectDebounceTask?.cancel()
        resignKeyCheckTask?.cancel()
        echoMaintenanceTask?.cancel()
        echoMaintenanceTask = nil
        for task in typingStopTasks.values { task.cancel() }
        typingStopTasks.removeAll()
        lastTypingSentAt.removeAll()
    }

    private func restoreSessionIfPossible() {
        guard let saved = OmniaKeychain.load() else {
            isSignedIn = false
            signedInUserID = nil
            return
        }
        credentials = saved
        isSignedIn = true
        signedInUserID = saved.userID
        homeserverURL = saved.homeserverURL
        Defaults[.omniaLastSignedInUser] = saved.userID
        if Defaults[.enableOmnia] {
            startNetworkMonitor()
            startSyncLoop()
        }
    }

    func signIn(homeserverURL rawURL: String, username: String, password: String) async throws {
        let creds = try await OmniaMatrixService.login(
            homeserverURL: rawURL,
            username: username,
            password: password
        )
        try applySignedInCredentials(creds)
    }

    func signInWithToken(homeserverURL rawURL: String, accessToken: String) async throws {
        let token = accessToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else {
            throw OmniaMatrixError.forbidden("Missing access token")
        }
        let creds = try await OmniaMatrixService.whoami(
            homeserverURL: rawURL,
            accessToken: token
        )
        try applySignedInCredentials(creds)
    }

    private func applySignedInCredentials(_ creds: OmniaCredentials) throws {
        try OmniaKeychain.save(creds)
        stopSyncLoop()
        OmniaKeychain.deleteSyncCache()
        if let savedFilter = Defaults[.omniaSavedSyncFilter],
           savedFilter.homeserverURL != creds.homeserverURL || savedFilter.userID != creds.userID {
            Defaults[.omniaSavedSyncFilter] = nil
        }
        resetRoomState()
        // Never show the previous account's avatars or media to the new one.
        Task.detached(priority: .utility) {
            Self.purgeDiskCaches()
        }

        credentials = creds
        isSignedIn = true
        signedInUserID = creds.userID
        homeserverURL = creds.homeserverURL
        connectionError = nil
        Defaults[.omniaHomeserverURL] = creds.homeserverURL
        Defaults[.omniaLastSignedInUser] = creds.userID

        if Defaults[.enableOmnia] {
            startNetworkMonitor()
            startSyncLoop()
        }
    }

    func signOut() async {
        let existing = credentials
        stopSyncLoop()
        endComposing()
        dismissSneakPeek()
        dismissCallAlert()

        OmniaKeychain.delete()
        OmniaKeychain.deleteSyncCache()
        Defaults[.omniaSavedSyncFilter] = nil
        credentials = nil
        isSignedIn = false
        signedInUserID = nil
        connectionError = nil
        resetRoomState()

        // Also remove everything cached on disk: avatars, thumbnails, downloaded media, pasted images.
        await Task.detached(priority: .utility) {
            Self.purgeDiskCaches()
        }.value

        if let existing {
            await OmniaMatrixService.logout(credentials: existing)
        }
    }

    private func resetRoomState() {
        nextBatch = nil
        syncFilterID = nil
        hasCompletedInitialSync = false
        hasSyncedWithServerSinceLaunch = false
        rooms.removeAll()
        directRoomIDs.removeAll()
        accountData = OmniaAccountDataState()
        chats = []
        selectedChatID = nil
        activeMessages = []
        totalUnreadCount = 0
        unreadChatCount = 0
        drafts.removeAll()
        sendingCountsByRoom.removeAll()
        sendingRoomIDs.removeAll()
        lastTypingSentAt.removeAll()
        for task in typingStopTasks.values { task.cancel() }
        typingStopTasks.removeAll()
        avatarImages.removeAll()
        mediaImages.removeAll()
        avatarLRU.removeAll()
        mediaLRU.removeAll()
        failedMXCUntil.removeAll()
        inFlightAvatars.removeAll()
        inFlightMedia.removeAll()
        for task in inFlightDownloads.values { task.cancel() }
        inFlightDownloads.removeAll()
        for task in uploadTasks.values { task.cancel() }
        uploadTasks.removeAll()
        uploadProgress.removeAll()
        deliveringTxnIDs.removeAll()
        cancelledLocalReactionIDs.removeAll()
        gapBackfillRoomIDs.removeAll()
        loadingMessageRoomIDs.removeAll()
        isLoadingEarlierMessages = false
        canLoadEarlierMessages = false
        hasMoreLocalMessages = false
        activeMessageWindow = Self.defaultMessageWindow
        pendingInvites = []
        processingInviteIDs.removeAll()
        inviteError = nil
        replyTargets.removeAll()
        editTargets.removeAll()
        editReturnDrafts.removeAll()
        sendRoomOverrides.removeAll()
        verificationCodeCache.removeAll()
        composerFocusRequest = nil
        searchQuery = ""
        selectedFolderID = nil
        echoMaintenanceTask?.cancel()
        echoMaintenanceTask = nil
        sendError = nil
        snoozeWakeTask?.cancel()
        snoozeWakeTask = nil
        saveCacheTask?.cancel()
        saveCacheTask = nil
    }

    // MARK: Sync Loop

    func reconnect() {
        guard credentials != nil, Defaults[.enableOmnia] else { return }
        stopSyncLoop()
        connectionError = nil
        startSyncLoop()
    }

    func dismissConnectionError() {
        connectionError = nil
    }

    private func startSyncLoop() {
        guard syncTask == nil, let initialCreds = credentials, Defaults[.enableOmnia] else { return }
        isSyncing = true
        connectionError = nil

        syncGeneration &+= 1
        let generation = syncGeneration

        syncTask = Task { [weak self] in
            guard let self else { return }
            var backoffSeconds: Double = 2.0

            // Restore persisted filter ID and lightweight room cache on cold start.
            if self.nextBatch == nil && self.rooms.isEmpty {
                if let savedFilter = Defaults[.omniaSavedSyncFilter],
                   savedFilter.homeserverURL == initialCreds.homeserverURL,
                   savedFilter.userID == initialCreds.userID,
                   savedFilter.version == OmniaMatrixService.syncFilterVersion {
                    self.syncFilterID = savedFilter.filterID
                }

                let cachedSnapshot = await Task.detached(priority: .utility) { () -> OmniaSyncCacheSnapshot? in
                    guard let data = OmniaKeychain.loadSyncCacheData(),
                          let decoded = try? JSONDecoder().decode(OmniaSyncCacheSnapshot.self, from: data),
                          decoded.version == OmniaSyncCacheSnapshot.currentVersion,
                          decoded.homeserverURL == initialCreds.homeserverURL,
                          decoded.userID == initialCreds.userID,
                          !decoded.nextBatch.isEmpty else {
                        return nil
                    }
                    return decoded
                }.value

                guard !Task.isCancelled, self.isCurrentSession(initialCreds) else {
                    self.finishSyncLoop(generation: generation)
                    return
                }

                if let cachedSnapshot, self.nextBatch == nil && self.rooms.isEmpty {
                    self.applySyncCacheSnapshot(cachedSnapshot)
                }
            }

            while !Task.isCancelled {
                guard generation == self.syncGeneration,
                      let currentCreds = self.credentials, Defaults[.enableOmnia] else { break }

                do {
                    if self.syncFilterID == nil {
                        let newFilterID = try await OmniaMatrixService.createSyncFilter(credentials: currentCreds)
                        guard !Task.isCancelled, generation == self.syncGeneration,
                              self.isCurrentSession(currentCreds) else { break }
                        self.syncFilterID = newFilterID
                        Defaults[.omniaSavedSyncFilter] = OmniaSavedSyncFilter(
                            homeserverURL: currentCreds.homeserverURL,
                            userID: currentCreds.userID,
                            version: OmniaMatrixService.syncFilterVersion,
                            filterID: newFilterID
                        )
                    }

                    let response = try await OmniaMatrixService.sync(
                        credentials: currentCreds,
                        since: self.nextBatch,
                        filterID: self.syncFilterID,
                        timeoutMs: 30000
                    )
                    guard !Task.isCancelled, generation == self.syncGeneration,
                          self.isCurrentSession(currentCreds) else { break }

                    backoffSeconds = 2.0
                    if self.connectionError != nil { self.connectionError = nil }
                    self.applySyncResponse(response, credentials: currentCreds)
                } catch is CancellationError {
                    break
                } catch OmniaMatrixError.unauthorized {
                    guard generation == self.syncGeneration, self.isCurrentSession(currentCreds) else { break }
                    self.connectionError = "Session expired — sign in again in Settings"
                    self.finishSyncLoop(generation: generation)
                    return
                } catch {
                    guard !Task.isCancelled, generation == self.syncGeneration,
                          self.isCurrentSession(currentCreds) else { break }
                    // If filter or cached `since` token was rejected (e.g. 400/404), recreate next iteration
                    if case OmniaMatrixError.httpStatus(let code, _) = error, code == 400 || code == 404 {
                        self.syncFilterID = nil
                        Defaults[.omniaSavedSyncFilter] = nil
                        if !self.hasSyncedWithServerSinceLaunch && self.nextBatch != nil {
                            self.nextBatch = nil
                            self.hasCompletedInitialSync = false
                            OmniaKeychain.deleteSyncCache()
                        }
                    }
                    self.connectionError = error.localizedDescription
                    let delay = backoffSeconds
                    backoffSeconds = min(backoffSeconds * 2.0, 60.0)
                    try? await Task.sleep(for: .seconds(delay))
                }
            }

            self.finishSyncLoop(generation: generation)
        }
    }

    /// Clears the loop's bookkeeping, but only if no newer loop (or stop) has superseded this one.
    private func finishSyncLoop(generation: UInt64) {
        guard generation == syncGeneration else { return }
        syncTask = nil
        isSyncing = false
    }

    private func stopSyncLoop() {
        syncGeneration &+= 1
        syncTask?.cancel()
        syncTask = nil
        isSyncing = false
    }

    // MARK: Sync Cache Persistence

    private func applySyncCacheSnapshot(_ snapshot: OmniaSyncCacheSnapshot) {
        nextBatch = snapshot.nextBatch
        directRoomIDs = Set(snapshot.directRoomIDs)
        accountData = snapshot.accountData

        var restoredRooms: [String: RoomState] = [:]
        restoredRooms.reserveCapacity(snapshot.rooms.count)
        for cached in snapshot.rooms {
            var room = RoomState(roomID: cached.roomID)
            room.name = cached.name
            room.avatarMXC = cached.avatarMXC
            room.isSpace = cached.isSpace
            room.isEncrypted = cached.isEncrypted
            room.bridgeProtocol = cached.bridgeProtocol
            room.bridgeBotID = cached.bridgeBotID
            room.members = cached.members
            room.heroes = cached.heroes
            room.joinedMemberCount = cached.joinedMemberCount
            room.invitedMemberCount = cached.invitedMemberCount
            room.eventsByID = cached.eventsByID
            room.timelineOrder = cached.timelineOrder
            room.redactedEventIDs = cached.redactedEventIDs
            room.reactionsByTarget = cached.reactionsByTarget
            room.reactionTargetByEventID = cached.reactionTargetByEventID
            room.editsByTarget = cached.editsByTarget
            room.notificationCount = cached.notificationCount
            room.highlightCount = cached.highlightCount
            room.isMarkedUnread = cached.isMarkedUnread
            room.isMarkedUnreadLegacy = cached.isMarkedUnreadLegacy ?? false
            room.isPinned = cached.isPinned
            room.isLowPriority = cached.isLowPriority ?? false
            room.fullyReadEventID = cached.fullyReadEventID
            room.lastReadReceiptEventID = cached.lastReadReceiptEventID
            room.lastReadReceiptTs = cached.lastReadReceiptTs
            room.lastActivityTs = cached.lastActivityTs
            room.prevBatch = cached.prevBatch
            restoredRooms[cached.roomID] = room
        }
        rooms = restoredRooms
        pendingInvites = snapshot.invites ?? []
        hasCompletedInitialSync = true
        rebuildChatsAndSelection()
        scheduleNextSnoozeWake()
    }

    private func makeSyncCacheSnapshot() -> OmniaSyncCacheSnapshot? {
        guard let creds = credentials,
              let nextBatch, !nextBatch.isEmpty,
              hasCompletedInitialSync else { return nil }

        let cachedRooms: [OmniaCachedRoomState] = rooms.values.map { room in
            let keptOrder = Array(room.timelineOrder.suffix(Self.maxPersistedEventsPerRoom))
            var keptIDs = Set(keptOrder)
            for id in keptOrder {
                if let replyID = room.eventsByID[id]?.content["m.relates_to"]?["m.in_reply_to"]?["event_id"]?.stringValue {
                    keptIDs.insert(replyID)
                }
            }
            var keptEvents: [String: MatrixRawEvent] = [:]
            keptEvents.reserveCapacity(keptIDs.count)
            for id in keptIDs {
                if let ev = room.eventsByID[id] {
                    keptEvents[id] = ev
                }
            }

            let keptReactions = room.reactionsByTarget.filter { keptIDs.contains($0.key) }
            let keptReactionTargets = room.reactionTargetByEventID.filter { keptIDs.contains($0.value) }
            let keptEdits = room.editsByTarget.filter { keptIDs.contains($0.key) }
            let keptRedactions = room.redactedEventIDs.intersection(keptIDs)

            return OmniaCachedRoomState(
                roomID: room.roomID,
                name: room.name,
                avatarMXC: room.avatarMXC,
                isSpace: room.isSpace,
                isEncrypted: room.isEncrypted,
                bridgeProtocol: room.bridgeProtocol,
                bridgeBotID: room.bridgeBotID,
                members: room.members,
                heroes: room.heroes,
                joinedMemberCount: room.joinedMemberCount,
                invitedMemberCount: room.invitedMemberCount,
                eventsByID: keptEvents,
                timelineOrder: keptOrder,
                redactedEventIDs: keptRedactions,
                reactionsByTarget: keptReactions,
                reactionTargetByEventID: keptReactionTargets,
                editsByTarget: keptEdits,
                notificationCount: room.notificationCount,
                highlightCount: room.highlightCount,
                isMarkedUnread: room.isMarkedUnread,
                isMarkedUnreadLegacy: room.isMarkedUnreadLegacy,
                isPinned: room.isPinned,
                isLowPriority: room.isLowPriority,
                fullyReadEventID: room.fullyReadEventID,
                lastReadReceiptEventID: room.lastReadReceiptEventID,
                lastReadReceiptTs: room.lastReadReceiptTs,
                lastActivityTs: room.lastActivityTs,
                // Not persisted: the cache keeps only the newest few events, so an older token would
                // make pagination skip the events in between. It is re-established from the next sync
                // chunk or the newest `/messages` page.
                prevBatch: nil
            )
        }

        return OmniaSyncCacheSnapshot(
            version: OmniaSyncCacheSnapshot.currentVersion,
            homeserverURL: creds.homeserverURL,
            userID: creds.userID,
            nextBatch: nextBatch,
            directRoomIDs: Array(directRoomIDs),
            accountData: accountData,
            rooms: cachedRooms,
            invites: pendingInvites
        )
    }

    private func scheduleSaveSyncCache() {
        saveCacheTask?.cancel()
        saveCacheTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3.0))
            guard let self, !Task.isCancelled else { return }
            guard let snapshot = self.makeSyncCacheSnapshot() else { return }
            await Task.detached(priority: .utility) {
                if let data = try? JSONEncoder().encode(snapshot) {
                    OmniaKeychain.saveSyncCacheData(data)
                }
            }.value
        }
    }

    private func saveSyncCacheNow() {
        saveCacheTask?.cancel()
        saveCacheTask = nil
        guard let snapshot = makeSyncCacheSnapshot(),
              let data = try? JSONEncoder().encode(snapshot) else { return }
        OmniaKeychain.saveSyncCacheData(data)
    }

    // MARK: Applying Sync Responses

    private func applySyncResponse(_ response: MatrixSyncResponse, credentials creds: OmniaCredentials) {
        let wasInitialSync = !hasCompletedInitialSync
        let allowLiveSneakPeeks = !wasInitialSync && hasSyncedWithServerSinceLaunch
        let batchChanged = nextBatch != response.nextBatch
        nextBatch = response.nextBatch

        var didMutateChats = wasInitialSync
        var didMutatePersistentState = wasInitialSync || batchChanged
        var typingOnlyRoomIDs: Set<String> = []
        var roomsWithGap: [String] = []

        // 1. Global account data
        if !response.globalAccountData.isEmpty {
            for event in response.globalAccountData {
                if event.type == "m.direct" {
                    parseDirectRooms(event.content)
                    didMutateChats = true
                    didMutatePersistentState = true
                } else if event.type.hasPrefix(OmniaAccountDataParser.typePrefix) {
                    OmniaAccountDataParser.apply(event: event, to: &accountData)
                    didMutateChats = true
                    didMutatePersistentState = true
                }
            }
        }

        // 2. Left rooms
        if !response.leftRoomIDs.isEmpty {
            for leftID in response.leftRoomIDs {
                if rooms.removeValue(forKey: leftID) != nil {
                    didMutateChats = true
                    didMutatePersistentState = true
                }
                sendRoomOverrides = sendRoomOverrides.filter { $0.value != leftID }
            }
        }

        // 2b. Invitations (a room that is now joined or left is no longer an invite)
        let resolvedRoomIDs = Set(response.joinedRooms.map(\.roomID)).union(response.leftRoomIDs)
        if applyInvites(response.invites, resolvedRoomIDs: resolvedRoomIDs) {
            didMutatePersistentState = true
        }

        // 3. Joined rooms
        var newlyReceivedMessages: [(roomID: String, event: MatrixRawEvent)] = []

        for joined in response.joinedRooms {
            let isNewRoom = rooms[joined.roomID] == nil
            var room = rooms[joined.roomID] ?? RoomState(roomID: joined.roomID)
            let myID = creds.userID
            var roomChanged = isNewRoom
            var roomPersistentChanged = isNewRoom
            var roomTypingChanged = false

            // Pagination token: a limited chunk (or a room we have no token for) restarts it at this chunk.
            if let prev = joined.prevBatch, !prev.isEmpty,
               isNewRoom || joined.limited || room.prevBatch == nil, room.prevBatch != prev {
                room.prevBatch = prev
                room.hasReachedStart = false
                roomPersistentChanged = true
            }
            // A limited incremental sync dropped events between our newest event and this chunk.
            if joined.limited, !isNewRoom, !wasInitialSync {
                room.needsBackfill = true
                roomsWithGap.append(joined.roomID)
                roomPersistentChanged = true
            }

            // Summary
            if !joined.heroes.isEmpty && room.heroes != joined.heroes {
                room.heroes = joined.heroes
                roomChanged = true
                roomPersistentChanged = true
            }
            if let count = joined.joinedMemberCount, room.joinedMemberCount != count {
                room.joinedMemberCount = count
                roomChanged = true
                roomPersistentChanged = true
            }
            if let count = joined.invitedMemberCount, room.invitedMemberCount != count {
                room.invitedMemberCount = count
                roomChanged = true
                roomPersistentChanged = true
            }

            // Unread counts: only update when present in the sync payload (incremental sync omits unchanged counts)
            if let count = joined.notificationCount, room.notificationCount != count {
                room.notificationCount = count
                roomChanged = true
                roomPersistentChanged = true
            }
            if let count = joined.highlightCount, room.highlightCount != count {
                room.highlightCount = count
                roomChanged = true
                roomPersistentChanged = true
            }

            // State events
            if !joined.stateEvents.isEmpty {
                for event in joined.stateEvents {
                    applyStateEvent(event, to: &room)
                }
                roomChanged = true
                roomPersistentChanged = true
            }

            // Timeline events (may include state events as well as messages/reactions/redactions)
            if !joined.timelineEvents.isEmpty {
                var timelineDirty = false
                for event in joined.timelineEvents {
                    if event.stateKey != nil {
                        applyStateEvent(event, to: &room)
                    }
                    let isNewIncoming = applyTimelineEvent(
                        event,
                        to: &room,
                        myUserID: myID,
                        timelineDirty: &timelineDirty
                    )
                    if allowLiveSneakPeeks && isNewIncoming {
                        newlyReceivedMessages.append((joined.roomID, event))
                    }
                }
                if timelineDirty {
                    sortAndTrimTimeline(&room)
                }
                roomChanged = true
                roomPersistentChanged = true
            }

            // Ephemeral events
            for event in joined.ephemeralEvents {
                if event.type == "m.typing" {
                    let users = event.content["user_ids"]?.arrayValue?.compactMap { $0.stringValue } ?? []
                    let filtered = users.filter { $0 != myID }
                    if room.typingUserIDs != filtered {
                        room.typingUserIDs = filtered
                        roomTypingChanged = true
                    }
                } else if event.type == "m.receipt" {
                    if applyReceiptEvent(event, myUserID: myID, to: &room) {
                        roomChanged = true
                        roomPersistentChanged = true
                    }
                }
            }

            // Room account data
            if !joined.accountDataEvents.isEmpty {
                for event in joined.accountDataEvents {
                    switch event.type {
                    case "m.marked_unread":
                        room.isMarkedUnread = event.content["unread"]?.boolValue ?? false
                    case "com.famedly.marked_unread":
                        room.isMarkedUnreadLegacy = event.content["unread"]?.boolValue ?? false
                    case "m.tag":
                        let tags = event.content["tags"]?.objectValue
                        room.isPinned = tags?["m.favourite"] != nil
                        room.isLowPriority = tags?["m.lowpriority"] != nil
                    case "m.fully_read":
                        room.fullyReadEventID = event.content["event_id"]?.stringValue
                    default:
                        break
                    }
                }
                roomChanged = true
                roomPersistentChanged = true
            }

            if roomChanged || roomPersistentChanged || roomTypingChanged {
                rooms[joined.roomID] = room
            }
            if roomChanged {
                didMutateChats = true
            } else if roomTypingChanged {
                typingOnlyRoomIDs.insert(joined.roomID)
            }
            if roomPersistentChanged {
                didMutatePersistentState = true
            }
        }

        // 4. Recompute chats and active messages only when chat-visible state changed.
        //    Typing-only updates patch just the affected chats instead of rebuilding the whole list.
        if !hasCompletedInitialSync { hasCompletedInitialSync = true }
        hasSyncedWithServerSinceLaunch = true
        if didMutateChats {
            rebuildChatsAndSelection()
            scheduleNextSnoozeWake()
        } else if !typingOnlyRoomIDs.isEmpty {
            patchChats(forRoomIDs: typingOnlyRoomIDs)
        }

        // 4b. Fill gaps left by limited syncs for rooms the user is looking at or that have unread messages
        for roomID in roomsWithGap {
            guard let room = rooms[roomID] else { continue }
            let isSelected = selectedChat?.memberRoomIDs.contains(roomID) ?? false
            if isSelected || room.notificationCount > 0 || room.isAnyMarkedUnread {
                Task { [weak self] in
                    await self?.fillGap(roomID: roomID, credentials: creds)
                }
            }
        }

        // 5. Sneak peeks for newly arrived live incoming messages
        if allowLiveSneakPeeks, !newlyReceivedMessages.isEmpty {
            handleNewIncomingMessages(newlyReceivedMessages)
        }

        // 6. To-device events (account_data pokes & relay call alerts)
        for event in response.toDeviceEvents {
            handleToDeviceEvent(event, credentials: creds)
        }

        // 7. Persist lightweight sync cache if state or batch changed
        if didMutatePersistentState {
            scheduleSaveSyncCache()
        }
    }

    private func parseDirectRooms(_ content: [String: SendableJSONValue]) {
        var ids = Set<String>()
        for (_, value) in content {
            if let arr = value.arrayValue {
                for item in arr {
                    if let roomID = item.stringValue {
                        ids.insert(roomID)
                    }
                }
            }
        }
        directRoomIDs = ids
    }

    /// Parses our own `m.read` / `m.read.private` entries from an `m.receipt` ephemeral event,
    /// advancing `room.lastReadReceiptEventID` / `room.lastReadReceiptTs` if a newer receipt arrived.
    private func applyReceiptEvent(_ event: MatrixRawEvent, myUserID: String, to room: inout RoomState) -> Bool {
        var bestEventID: String? = room.lastReadReceiptEventID
        var bestTs: Int64? = room.lastReadReceiptTs
        var bestTimelineIndex: Int? = bestEventID.flatMap { room.timelineOrder.firstIndex(of: $0) }
        var changed = false

        for (eventID, receiptTypesValue) in event.content {
            guard let receiptTypes = receiptTypesValue.objectValue else { continue }
            for receiptType in ["m.read", "m.read.private"] {
                guard let users = receiptTypes[receiptType]?.objectValue,
                      let myEntry = users[myUserID]?.objectValue else { continue }
                // Ignore thread-scoped receipts for non-main threads.
                if let threadID = myEntry["thread_id"]?.stringValue, !threadID.isEmpty, threadID != "main" {
                    continue
                }
                let ts = myEntry["ts"]?.int64Value
                let candidateIndex = room.timelineOrder.firstIndex(of: eventID)

                let isNewer: Bool
                if bestEventID == nil {
                    isNewer = true
                } else if let candidateIndex, let currentIndex = bestTimelineIndex {
                    isNewer = candidateIndex > currentIndex || (candidateIndex == currentIndex && (ts ?? 0) > (bestTs ?? 0))
                } else if candidateIndex != nil && bestTimelineIndex == nil {
                    // Prefer a receipt that points to a known event in our current timeline over an older off-window one.
                    isNewer = (ts ?? Int64.max) >= (bestTs ?? 0)
                } else if let ts, let currentTs = bestTs {
                    isNewer = ts > currentTs
                } else {
                    isNewer = eventID != bestEventID && ts != nil
                }

                if isNewer {
                    bestEventID = eventID
                    if let ts { bestTs = ts }
                    bestTimelineIndex = candidateIndex
                    changed = true
                }
            }
        }

        if changed {
            room.lastReadReceiptEventID = bestEventID
            room.lastReadReceiptTs = bestTs
        }
        return changed
    }

    /// Reconciles server `notificationCount`/`highlightCount` with timeline events, our own sent messages,
    /// `m.fully_read` and `m.receipt` (`m.read` / `m.read.private`) so unread state stays accurate across
    /// devices, bridges and muted rooms.
    private func effectiveUnreadCounts(for room: RoomState, myUserID: String) -> (unread: Int, highlight: Int) {
        let serverUnread = max(0, room.notificationCount)
        let serverHighlight = max(0, room.highlightCount)

        // Collect displayable timeline events (non-redacted messages, stickers, encrypted messages).
        var displayable: [(timelineIndex: Int, eventID: String, sender: String, ts: Int64)] = []
        displayable.reserveCapacity(room.timelineOrder.count)
        for (idx, eventID) in room.timelineOrder.enumerated() {
            guard !room.redactedEventIDs.contains(eventID),
                  let ev = room.eventsByID[eventID] else { continue }
            if ev.type == "m.room.message" && ev.content.isEmpty { continue }
            displayable.append((idx, eventID, ev.sender ?? "", ev.originServerTs ?? 0))
        }

        guard !displayable.isEmpty else {
            // If we have timeline events (all redacted), nothing is unread; if timeline is empty, trust server.
            if !room.timelineOrder.isEmpty {
                return (0, 0)
            }
            return (max(serverUnread, serverHighlight), serverHighlight)
        }

        // If our own message (or a pending local echo) is the latest message in the room, we're caught up.
        if let lastDisplayable = displayable.last, lastDisplayable.sender == myUserID {
            return (0, 0)
        }
        if let latestEcho = room.localEchoes.max(by: { $0.timestamp < $1.timestamp }),
           let lastDisplayable = displayable.last,
           Int64(latestEcho.timestamp.timeIntervalSince1970 * 1000) >= lastDisplayable.ts {
            return (0, 0)
        }

        // Locate our read markers (`m.fully_read` and `m.read` / `m.read.private`) in `timelineOrder`.
        var markerTimelineIndex: Int? = nil
        if let fullyRead = room.fullyReadEventID,
           let idx = room.timelineOrder.firstIndex(of: fullyRead) {
            markerTimelineIndex = idx
        }
        if let receiptID = room.lastReadReceiptEventID,
           let idx = room.timelineOrder.firstIndex(of: receiptID) {
            markerTimelineIndex = max(markerTimelineIndex ?? idx, idx)
        }

        let myLastTimelineIndex = displayable.last(where: { $0.sender == myUserID })?.timelineIndex

        if let markerIdx = markerTimelineIndex {
            let readFrontier = max(markerIdx, myLastTimelineIndex ?? -1)
            let localUnread = displayable.reduce(0) { count, entry in
                (entry.timelineIndex > readFrontier && entry.sender != myUserID) ? count + 1 : count
            }
            if localUnread == 0 {
                // Read marker is at or past the latest incoming message -> caught up even if server count lagged.
                return (0, 0)
            }
            // Use the higher of local and server counts so muted rooms (serverUnread == 0) still show unread.
            return (max(localUnread, serverUnread, serverHighlight), serverHighlight)
        }

        return (max(serverUnread, serverHighlight), serverHighlight)
    }

    private func applyStateEvent(_ event: MatrixRawEvent, to room: inout RoomState) {
        switch event.type {
        case "m.room.name":
            if let name = event.content["name"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
               !name.isEmpty {
                room.name = name
            } else {
                room.name = nil
            }
        case "m.room.avatar":
            if let url = event.content["url"]?.stringValue, url.hasPrefix("mxc://") {
                room.avatarMXC = url
            } else {
                room.avatarMXC = nil
            }
        case "m.room.create":
            room.isSpace = event.content["type"]?.stringValue == "m.space"
        case "m.room.encryption":
            room.isEncrypted = true
        case "m.bridge":
            if let proto = event.content["protocol"]?["id"]?.stringValue {
                room.bridgeProtocol = proto
            }
            if let bot = event.content["bridgebot"]?.stringValue {
                room.bridgeBotID = bot
            }
        case "m.room.member":
            guard let userID = event.stateKey else { return }
            let membership = event.content["membership"]?.stringValue ?? "leave"
            let displayName = event.content["displayname"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
            let avatar = event.content["avatar_url"]?.stringValue
            // Left, kicked and banned users keep an entry (so older messages still show their name),
            // but only `membership == "join"` counts as an active member (see `RoomState.activeMemberIDs`).
            room.members[userID] = OmniaMemberInfo(
                displayName: (displayName?.isEmpty == false) ? displayName : nil,
                avatarMXC: (avatar?.hasPrefix("mxc://") == true) ? avatar : nil,
                membership: membership
            )
            capMembers(&room)
        default:
            break
        }
    }

    /// Bounds `members` (large groups with lazy loading can still send hundreds of member events).
    private func capMembers(_ room: inout RoomState) {
        guard room.members.count > Self.maxMembersPerRoom else { return }
        var protected = Set<String>(room.heroes)
        for event in room.eventsByID.values {
            if let sender = event.sender { protected.insert(sender) }
        }
        if let myID = credentials?.userID { protected.insert(myID) }
        // Drop users who are no longer in the room first, then anyone not needed for names or networks.
        for (userID, info) in room.members where info.membership != "join" && !protected.contains(userID) {
            room.members.removeValue(forKey: userID)
        }
        if room.members.count > Self.maxMembersPerRoom {
            for userID in room.members.keys where !protected.contains(userID) && !OmniaNetwork.isBridgeBot(userID) {
                room.members.removeValue(forKey: userID)
                if room.members.count <= Self.maxMembersPerRoom { break }
            }
        }
    }

    private func sortAndTrimTimeline(_ room: inout RoomState) {
        room.timelineOrder.sort { lhs, rhs in
            (room.eventsByID[lhs]?.originServerTs ?? 0) < (room.eventsByID[rhs]?.originServerTs ?? 0)
        }
        if room.timelineOrder.count > Self.maxCachedEventsPerRoom {
            let overflow = room.timelineOrder.count - Self.maxCachedEventsPerRoom
            let dropped = room.timelineOrder.prefix(overflow)
            for droppedID in dropped {
                room.eventsByID.removeValue(forKey: droppedID)
            }
            room.timelineOrder.removeFirst(overflow)
        }
        pruneAuxiliaryMaps(&room)
        capMembers(&room)
    }

    /// Keeps reactions, edits and redaction markers bounded: they are only useful for events we still hold.
    private func pruneAuxiliaryMaps(_ room: inout RoomState) {
        if room.reactionsByTarget.count > Self.maxTrackedReactionTargets
            || room.editsByTarget.count > Self.maxTrackedReactionTargets {
            let known = room.eventsByID
            room.reactionsByTarget = room.reactionsByTarget.filter { known[$0.key] != nil }
            room.editsByTarget = room.editsByTarget.filter { known[$0.key] != nil }
            room.reactionTargetByEventID = room.reactionTargetByEventID.filter { known[$0.value] != nil }
        }
        if room.redactedEventIDs.count > Self.maxRedactedIDsPerRoom {
            let keep = Set(room.eventsByID.keys).union(room.reactionTargetByEventID.keys)
            room.redactedEventIDs = room.redactedEventIDs.intersection(keep)
        }
    }

    /// Returns `true` if `event` is a new non-edit incoming message suitable for sneak-peek consideration.
    @discardableResult
    private func applyTimelineEvent(
        _ event: MatrixRawEvent,
        to room: inout RoomState,
        myUserID: String,
        timelineDirty: inout Bool
    ) -> Bool {
        if let ts = event.originServerTs, ts > room.lastActivityTs {
            if event.type == "m.room.message" || event.type == "m.sticker" || event.type == "m.room.encrypted" {
                room.lastActivityTs = ts
            }
        }

        switch event.type {
        case "m.room.redaction":
            if let target = event.redacts {
                room.redactedEventIDs.insert(target)
                // If it redacted a reaction, remove that reaction
                if let reactionTarget = room.reactionTargetByEventID.removeValue(forKey: target) {
                    room.reactionsByTarget[reactionTarget]?.removeValue(forKey: target)
                }
            }
            return false

        case "m.reaction":
            guard let eventID = event.eventID,
                  let sender = event.sender,
                  let relatesTo = event.content["m.relates_to"],
                  relatesTo["rel_type"]?.stringValue == "m.annotation",
                  let targetEventID = relatesTo["event_id"]?.stringValue,
                  let key = relatesTo["key"]?.stringValue, !key.isEmpty else {
                return false
            }
            if !room.redactedEventIDs.contains(eventID) {
                var targetMap = room.reactionsByTarget[targetEventID] ?? [:]
                targetMap[eventID] = OmniaReactionRecord(sender: sender, emoji: key)
                room.reactionsByTarget[targetEventID] = targetMap
                room.reactionTargetByEventID[eventID] = targetEventID
            }
            return false

        case "m.room.message", "m.sticker", "m.room.encrypted":
            guard let eventID = event.eventID else { return false }

            // Handle m.replace edits
            if event.type == "m.room.message",
               let relatesTo = event.content["m.relates_to"],
               relatesTo["rel_type"]?.stringValue == "m.replace",
               let targetID = relatesTo["event_id"]?.stringValue,
               let newBody = event.content["m.new_content"]?["body"]?.stringValue {
                // Only the original sender may edit a message: a different sender's m.replace is spoofing.
                guard let editor = event.sender else { return false }
                if let originalEvent = room.eventsByID[targetID], originalEvent.sender != editor {
                    return false
                }
                let ts = event.originServerTs ?? 0
                if let existing = room.editsByTarget[targetID], existing.ts > ts, existing.sender == editor {
                    return false
                }
                room.editsByTarget[targetID] = OmniaEditRecord(body: newBody, ts: ts, sender: editor)
                return false
            }

            let alreadyKnown = room.eventsByID[eventID] != nil
            room.eventsByID[eventID] = event
            if !alreadyKnown {
                room.timelineOrder.append(eventID)
                timelineDirty = true
            }

            // Reconcile matching local echo (prefer eventID or transactionID; fallback to single firstIndex)
            if event.sender == myUserID {
                if let idx = room.localEchoes.firstIndex(where: { $0.assignedEventID == eventID }) {
                    room.localEchoes.remove(at: idx)
                } else if let txnID = event.transactionID,
                          let idx = room.localEchoes.firstIndex(where: { $0.txnID == txnID }) {
                    room.localEchoes.remove(at: idx)
                } else {
                    let body = event.content["body"]?.stringValue ?? ""
                    if let idx = room.localEchoes.firstIndex(where: { $0.assignedEventID == nil && $0.body == body }) {
                        room.localEchoes.remove(at: idx)
                    }
                }
                return false
            }

            return !alreadyKnown

        default:
            return false
        }
    }

    // MARK: To-Device Handling

    private func handleToDeviceEvent(_ event: MatrixRawEvent, credentials creds: OmniaCredentials) {
        switch event.type {
        case "au.dominicrichards.omnia.account_data":
            guard let changedType = event.content["type"]?.stringValue,
                  changedType.hasPrefix(OmniaAccountDataParser.typePrefix) else { return }
            Task { [weak self] in
                guard let self else { return }
                guard let data = try? await OmniaMatrixService.fetchAccountData(
                    credentials: creds,
                    type: changedType
                ) else { return }
                guard self.isCurrentSession(creds) else { return }
                let synthetic = MatrixRawEvent(
                    eventID: nil,
                    type: changedType,
                    sender: creds.userID,
                    stateKey: nil,
                    originServerTs: nil,
                    redacts: nil,
                    content: data
                )
                OmniaAccountDataParser.apply(event: synthetic, to: &self.accountData)
                self.rebuildChatsAndSelection()
                self.scheduleNextSnoozeWake()
                self.scheduleSaveSyncCache()
            }

        case "au.dominicrichards.omnia.relay":
            guard let relayID = event.content["id"]?.stringValue, !relayID.isEmpty else { return }
            Task { [weak self] in
                guard let self else { return }
                guard let item = try? await OmniaMatrixService.fetchRelayItem(
                    credentials: creds,
                    id: relayID
                ) else { return }
                guard self.isCurrentSession(creds) else { return }
                self.handleRelayItem(id: relayID, item: item)
            }

        default:
            break
        }
    }

    private func handleRelayItem(id: String, item: [String: SendableJSONValue]) {
        guard item["kind"]?.stringValue == "call" else { return }
        let state = (item["state"]?.stringValue ?? "").lowercased()

        switch state {
        case "ended", "idle", "missed", "rejected", "disconnected":
            dismissCallAlert()

        case "ringing", "active", "offhook", "incoming":
            guard Defaults[.enableOmnia], Defaults[.omniaShowCallAlerts] else { return }
            let normalizedState = state == "incoming" ? "ringing" : state
            let caller = nonBlank(item["caller"]?.stringValue)
                ?? nonBlank(item["name"]?.stringValue)
                ?? nonBlank(item["number"]?.stringValue)
                ?? "Incoming call"
            let alert = OmniaCallAlert(
                id: id,
                state: normalizedState,
                callerName: caller,
                number: nonBlank(item["number"]?.stringValue),
                app: nonBlank(item["app"]?.stringValue),
                deviceName: nonBlank(item["device"]?.stringValue) ?? nonBlank(item["device_name"]?.stringValue),
                receivedAt: Date()
            )
            withAnimation(.spring(response: 0.35, dampingFraction: 0.82)) {
                activeCallAlert = alert
            }
            callAlertExpireTask?.cancel()
            let timeoutSeconds: Double = normalizedState == "ringing" ? 45 : 120
            callAlertExpireTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(timeoutSeconds))
                guard let self, !Task.isCancelled else { return }
                if self.activeCallAlert?.id == id {
                    self.dismissCallAlert()
                }
            }

        default:
            break
        }
    }

    func dismissCallAlert() {
        callAlertExpireTask?.cancel()
        callAlertExpireTask = nil
        if activeCallAlert != nil {
            withAnimation(.smooth) {
                activeCallAlert = nil
            }
        }
    }

    // MARK: Building Chats & Messages

    private func rebuildChatsAndSelection() {
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        let myID = credentials?.userID ?? ""

        // Map rooms belonging to merged chats
        var roomToMergedIndex: [String: Int] = [:]
        for (idx, group) in accountData.mergedChats.enumerated() {
            for roomID in group {
                roomToMergedIndex[roomID] = idx
            }
        }

        var visibleSingleRoomIDs: [String] = []
        var mergedGroupsSeen: Set<Int> = []
        var builtChats: [OmniaChat] = []

        // First collect eligible room IDs
        let eligibleRoomIDs = Set(rooms.values.compactMap { room -> String? in
            guard isRoomEligible(room, myUserID: myID, nowMs: nowMs) else { return nil }
            return room.roomID
        })

        for roomID in eligibleRoomIDs {
            if let groupIndex = roomToMergedIndex[roomID] {
                if mergedGroupsSeen.insert(groupIndex).inserted {
                    let groupMembers = accountData.mergedChats[groupIndex].filter { eligibleRoomIDs.contains($0) }
                    if !groupMembers.isEmpty,
                       let chat = buildChat(memberRoomIDs: groupMembers, myUserID: myID, nowMs: nowMs) {
                        builtChats.append(chat)
                    }
                }
            } else {
                visibleSingleRoomIDs.append(roomID)
            }
        }

        for roomID in visibleSingleRoomIDs {
            if let chat = buildChat(memberRoomIDs: [roomID], myUserID: myID, nowMs: nowMs) {
                builtChats.append(chat)
            }
        }

        // Sort: pinned first, then most recent activity descending, then displayName
        builtChats.sort { lhs, rhs in
            if lhs.isPinned != rhs.isPinned { return lhs.isPinned }
            if lhs.lastMessageTimestamp != rhs.lastMessageTimestamp {
                return lhs.lastMessageTimestamp > rhs.lastMessageTimestamp
            }
            return lhs.displayName.localizedCaseInsensitiveCompare(rhs.displayName) == .orderedAscending
        }

        // Only publish when something actually changed, so SwiftUI doesn't re-render for no-op rebuilds.
        if builtChats != chats {
            chats = builtChats
        }

        // Unread totals (non-muted, non-low-priority, non-snoozed, non-code visible chats)
        let now = Date()
        var msgTotal = 0
        var chatTotal = 0
        for chat in builtChats where !chat.isMuted && !chat.isLowPriority && chat.verificationCode == nil && chat.isUnread {
            if let snoozedUntil = chat.snoozedUntil, snoozedUntil > now {
                continue
            }
            chatTotal += 1
            msgTotal += max(1, chat.unreadCount)
        }
        if unreadChatCount != chatTotal { unreadChatCount = chatTotal }
        if totalUnreadCount != msgTotal { totalUnreadCount = msgTotal }

        // Maintain selection or auto-select first visible chat
        if let current = selectedChatID, builtChats.contains(where: { $0.id == current }) {
            rebuildActiveMessages()
        } else {
            let nextSelection = filteredChats.first?.id ?? builtChats.first?.id
            if selectedChatID != nextSelection {
                selectedChatID = nextSelection
            }
            rebuildActiveMessages()
        }

        // Avatars load lazily as chat rows appear (see `loadAvatarIfNeeded(for:)`), for every chat.
        scheduleEchoMaintenanceIfNeeded()
    }

    /// Rebuilds only the chats containing `roomIDs` in place (typing indicators don't affect order or totals).
    private func patchChats(forRoomIDs roomIDs: Set<String>) {
        let myID = credentials?.userID ?? ""
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        var updated = chats
        var changed = false
        for roomID in roomIDs {
            guard let index = updated.firstIndex(where: { $0.memberRoomIDs.contains(roomID) }),
                  let rebuilt = buildChat(memberRoomIDs: updated[index].memberRoomIDs, myUserID: myID, nowMs: nowMs),
                  rebuilt != updated[index] else { continue }
            updated[index] = rebuilt
            changed = true
        }
        if changed {
            chats = updated
        }
    }

    private func isRoomEligible(_ room: RoomState, myUserID: String, nowMs: Int64) -> Bool {
        if room.isSpace { return false }
        if accountData.isRoomHidden(room.roomID) { return false }

        // Skip bridge bot management DMs
        if isBridgeBotManagementRoom(room, myUserID: myUserID) {
            return false
        }

        // Skip WhatsApp Status Broadcast (shown as Stories in omnia, not a chat)
        if room.name == "WhatsApp Status Broadcast",
           resolveNetwork(for: room, myUserID: myUserID) == .whatsapp {
            return false
        }

        // Check archived: hide until a message newer than archivedAt arrives (matches omnia)
        let effectiveActivity = max(room.lastActivityTs, accountData.roomMap[room.roomID]?.lastMessageAt ?? 0)
        if let archivedAt = accountData.archivedRooms[room.roomID] {
            if effectiveActivity <= archivedAt {
                return false
            }
        }

        return true
    }

    private func isBridgeBotManagementRoom(_ room: RoomState, myUserID: String) -> Bool {
        // Never filter out Note to self
        if room.roomID == accountData.noteToSelfRoomID { return false }
        // If omnia's room map explicitly lists a network for it, it's a real bridged portal
        if accountData.roomMap[room.roomID]?.omniaNetwork != nil { return false }

        let otherMembers = room.activeMemberIDs.filter { $0 != myUserID }
        let otherHeroes = room.heroes.filter { $0 != myUserID }
        let candidates = !otherHeroes.isEmpty ? otherHeroes : otherMembers
        guard !candidates.isEmpty else { return false }

        // If every other member in a 1-on-1 room is a bridge bot, it's the bot's control room
        let joinedCount = room.joinedMemberCount ?? (otherMembers.count + 1)
        if joinedCount <= 2 && candidates.allSatisfy({ OmniaNetwork.isBridgeBot($0) }) {
            return true
        }
        return false
    }

    private func buildChat(memberRoomIDs: [String], myUserID: String, nowMs: Int64) -> OmniaChat? {
        let memberStates = memberRoomIDs.compactMap { rooms[$0] }
        guard let mainRoom = memberStates.first else { return nil }

        // Networks in order (deduplicated)
        var networks: [OmniaNetwork] = []
        for state in memberStates {
            if let net = resolveNetwork(for: state, myUserID: myUserID), !networks.contains(net) {
                networks.append(net)
            }
        }

        // Display name (override -> Note to self -> room name -> hero names)
        let displayName = resolveDisplayName(for: memberStates, myUserID: myUserID)

        // Avatar (override -> main room avatar -> first available member/hero avatar)
        let avatarMXC = resolveAvatarMXC(for: memberStates, myUserID: myUserID)

        // Most recent message & effective send room
        var latestMessage: OmniaMessage? = nil
        var latestTs: Int64 = 0
        var bestSendRoomID = mainRoom.roomID

        for state in memberStates {
            let roomLastTs = max(state.lastActivityTs, accountData.roomMap[state.roomID]?.lastMessageAt ?? 0)
            if roomLastTs > latestTs {
                latestTs = roomLastTs
                bestSendRoomID = state.roomID
            }
            if let lastMsg = latestDisplayableMessage(in: state, myUserID: myUserID) {
                if latestMessage == nil || lastMsg.timestamp > latestMessage!.timestamp {
                    latestMessage = lastMsg
                    bestSendRoomID = state.roomID
                }
                let msgMs = Int64(lastMsg.timestamp.timeIntervalSince1970 * 1000)
                if msgMs > latestTs {
                    latestTs = msgMs
                }
            }
        }

        var unreadCount = 0
        var highlightCount = 0
        for state in memberStates {
            let counts = effectiveUnreadCounts(for: state, myUserID: myUserID)
            unreadCount += counts.unread
            highlightCount += counts.highlight
        }
        let isMarkedUnread = memberStates.contains { $0.isAnyMarkedUnread }
        let isPinned = memberStates.contains { $0.isPinned }
        let isLowPriority = !isPinned && memberStates.allSatisfy { $0.isLowPriority }
        let isMuted = memberStates.allSatisfy { isRoomMuted($0, myUserID: myUserID, nowMs: nowMs) }
        let isDirect = memberStates.allSatisfy { state in
            directRoomIDs.contains(state.roomID) || (state.joinedMemberCount ?? 0) == 2
        }

        // The user can pin the send target of a merged chat with the network switcher.
        if let override = sendRoomOverrides[mainRoom.roomID], memberRoomIDs.contains(override), rooms[override] != nil {
            bestSendRoomID = override
        }

        let sendRoom = rooms[bestSendRoomID] ?? mainRoom
        let isEncryptedRoom = sendRoom.isEncrypted

        // Typing users
        var typingNames: [String] = []
        for state in memberStates {
            for uid in state.typingUserIDs {
                let name = displayNameForUser(uid, in: state)
                if !typingNames.contains(name) {
                    typingNames.append(name)
                }
            }
        }

        // Snooze / reminder
        var snoozedUntil: Date? = nil
        var reminderReturned = false
        for state in memberStates {
            if let reminder = accountData.reminders[state.roomID] {
                let readAfterReminder: Bool = {
                    if let receiptTs = state.lastReadReceiptTs, receiptTs >= reminder.at {
                        return true
                    }
                    if let last = latestMessage, last.isFromMe,
                       Int64(last.timestamp.timeIntervalSince1970 * 1000) >= reminder.at {
                        return true
                    }
                    return false
                }()
                if reminder.returned {
                    if !readAfterReminder {
                        reminderReturned = true
                    }
                } else if let snoozedAt = reminder.snoozedAt, latestTs > snoozedAt {
                    // A new message arrived after the chat was snoozed — resurface it
                    if !readAfterReminder {
                        reminderReturned = true
                    }
                } else {
                    let wakeDate = Date(timeIntervalSince1970: Double(reminder.at) / 1000.0)
                    if wakeDate > Date() {
                        snoozedUntil = wakeDate
                    } else if !readAfterReminder {
                        // Reminder time passed — resurface
                        reminderReturned = true
                    }
                }
            }
        }
        if reminderReturned {
            snoozedUntil = nil
        }

        // Verification code on latest incoming message (if unread or recent within 30 minutes)
        var verificationCode: String? = nil
        if let last = latestMessage,
           !last.isFromMe,
           !last.isRedacted,
           !last.isEncrypted {
            let isRecent = Date().timeIntervalSince(last.timestamp) <= 30 * 60
            if isRecent || unreadCount > 0 || highlightCount > 0 || isMarkedUnread || reminderReturned {
                verificationCode = cachedVerificationCode(for: last)
            }
        }

        let lastDate = latestTs > 0
            ? Date(timeIntervalSince1970: Double(latestTs) / 1000.0)
            : Date.distantPast

        return OmniaChat(
            id: mainRoom.roomID,
            memberRoomIDs: memberRoomIDs,
            displayName: displayName,
            avatarMXC: avatarMXC,
            networks: networks,
            lastMessage: latestMessage,
            lastMessageTimestamp: lastDate,
            unreadCount: unreadCount,
            highlightCount: highlightCount,
            isMarkedUnread: isMarkedUnread || reminderReturned,
            isMuted: isMuted,
            isPinned: isPinned,
            isLowPriority: isLowPriority,
            isDirect: isDirect,
            isEncryptedRoom: isEncryptedRoom,
            typingUsers: typingNames,
            verificationCode: verificationCode,
            snoozedUntil: snoozedUntil,
            effectiveSendRoomID: bestSendRoomID
        )
    }

    private func resolveNetwork(for room: RoomState, myUserID: String) -> OmniaNetwork? {
        if let mapped = accountData.roomMap[room.roomID]?.omniaNetwork {
            return mapped
        }
        if let proto = room.bridgeProtocol?.lowercased() {
            if let net = OmniaNetwork.fromBridge(proto) { return net }
            if proto.contains("facebook") || proto.contains("messenger") || proto == "meta" { return .meta }
            if proto.contains("google") || proto == "gmessages" { return .gmessages }
            if proto.contains("whatsapp") { return .whatsapp }
            if proto.contains("signal") { return .signal }
            if proto.contains("telegram") { return .telegram }
            if proto.contains("instagram") { return .instagram }
            if proto.contains("discord") { return .discord }
            if proto.contains("linkedin") { return .linkedin }
        }
        if let bot = room.bridgeBotID, let net = OmniaNetwork.fromUserID(bot) {
            return net
        }
        for uid in room.heroes where uid != myUserID {
            if let net = OmniaNetwork.fromUserID(uid) { return net }
        }
        for uid in room.activeMemberIDs where uid != myUserID && !OmniaNetwork.isBridgeBot(uid) {
            if let net = OmniaNetwork.fromUserID(uid) { return net }
        }
        return nil
    }

    private func resolveDisplayName(for states: [RoomState], myUserID: String) -> String {
        for state in states {
            if let overrideName = accountData.chatOverrides[state.roomID]?.name {
                return overrideName
            }
        }
        if let noteID = accountData.noteToSelfRoomID,
           states.contains(where: { $0.roomID == noteID }) {
            if let custom = states.first(where: { $0.roomID == noteID })?.name, !custom.isEmpty {
                return custom
            }
            return "Note to self"
        }
        for state in states {
            if let name = state.name, !name.isEmpty {
                return name
            }
        }
        if let main = states.first {
            let heroIDs = main.heroes.filter { $0 != myUserID && !OmniaNetwork.isBridgeBot($0) }
            if !heroIDs.isEmpty {
                let names = heroIDs.prefix(2).map { displayNameForUser($0, in: main) }
                return names.joined(separator: ", ")
            }
            let otherMembers = main.activeMemberIDs.filter { $0 != myUserID && !OmniaNetwork.isBridgeBot($0) }
            if !otherMembers.isEmpty {
                let names = otherMembers.prefix(2).map { displayNameForUser($0, in: main) }
                return names.joined(separator: ", ")
            }
        }
        return "Chat"
    }

    private func resolveAvatarMXC(for states: [RoomState], myUserID: String) -> String? {
        for state in states {
            if let overrideAvatar = accountData.chatOverrides[state.roomID]?.avatar,
               overrideAvatar.hasPrefix("mxc://") {
                return overrideAvatar
            }
        }
        for state in states {
            if let mxc = state.avatarMXC {
                return mxc
            }
        }
        for state in states {
            let heroIDs = state.heroes.filter { $0 != myUserID && !OmniaNetwork.isBridgeBot($0) }
            for uid in heroIDs {
                if let mxc = state.members[uid]?.avatarMXC {
                    return mxc
                }
            }
            let active = state.activeMemberIDs
            if active.count <= 3 {
                for uid in active where uid != myUserID && !OmniaNetwork.isBridgeBot(uid) {
                    if let mxc = state.members[uid]?.avatarMXC {
                        return mxc
                    }
                }
            }
        }
        return nil
    }

    private func isRoomMuted(_ room: RoomState, myUserID: String, nowMs: Int64) -> Bool {
        if let until = accountData.mutedUntil[room.roomID] {
            if until > nowMs || until == 0 {
                return true
            }
        }
        if accountData.folders.contains(where: { $0.muted && $0.roomIDs.contains(room.roomID) }) {
            return true
        }
        if let network = resolveNetwork(for: room, myUserID: myUserID),
           accountData.networkNotifications[network.rawValue] == "off" {
            return true
        }
        return false
    }

    private func displayNameForUser(_ userID: String, in room: RoomState) -> String {
        if let name = room.members[userID]?.displayName, !name.isEmpty {
            return name
        }
        var local = Substring(userID)
        if local.hasPrefix("@") { local = local.dropFirst() }
        if let colon = local.firstIndex(of: ":") { local = local[..<colon] }
        return String(local)
    }

    private func latestDisplayableMessage(in room: RoomState, myUserID: String) -> OmniaMessage? {
        var latest: OmniaMessage? = nil
        for eventID in room.timelineOrder.reversed() {
            guard let event = room.eventsByID[eventID] else { continue }
            latest = makeMessage(from: event, in: room, myUserID: myUserID)
            break
        }
        // A pending/failed local echo only leads the preview while it is genuinely the newest message.
        if let echo = room.localEchoes.max(by: { $0.timestamp < $1.timestamp }) {
            let echoMessage = makeMessage(from: echo, myUserID: myUserID)
            if let current = latest {
                if echoMessage.timestamp >= current.timestamp { return echoMessage }
                return current
            }
            return echoMessage
        }
        return latest
    }

    /// 2FA code detection is a regex scan; remember the result per message so unrelated rebuilds don't repeat it.
    private func cachedVerificationCode(for message: OmniaMessage) -> String? {
        if let hit = verificationCodeCache[message.id], hit.body == message.body {
            return hit.code
        }
        if verificationCodeCache.count > 400 {
            verificationCodeCache.removeAll(keepingCapacity: true)
        }
        let code = OmniaVerificationCodes.code(in: message.body)
        verificationCodeCache[message.id] = (body: message.body, code: code)
        return code
    }

    private func makeMessage(from event: MatrixRawEvent, in room: RoomState, myUserID: String) -> OmniaMessage {
        let eventID = event.eventID ?? UUID().uuidString
        let sender = event.sender ?? ""
        let senderName = displayNameForUser(sender, in: room)
        let isRedacted = room.redactedEventIDs.contains(eventID)
            || (event.content.isEmpty && event.type == "m.room.message")
        let isEncrypted = event.type == "m.room.encrypted"
        let msgtype = event.type == "m.sticker"
            ? "m.sticker"
            : (event.content["msgtype"]?.stringValue ?? (isEncrypted ? "m.encrypted" : "m.text"))

        // An edit only counts when the editor is the original sender (checked again here, not just on ingest).
        let verifiedEdit = verifiedEditBody(for: event, eventID: eventID, in: room)
        let rawBody = verifiedEdit ?? (event.content["body"]?.stringValue ?? "")
        let (cleanBody, fallbackReplyBody) = stripMatrixReplyFallback(rawBody)

        // Reply-to resolution
        var replyBody: String? = fallbackReplyBody
        var replySender: String? = nil
        let replyEventID = event.content["m.relates_to"]?["m.in_reply_to"]?["event_id"]?.stringValue
        if let replyID = replyEventID,
           let target = room.eventsByID[replyID] {
            let targetBody = verifiedEditBody(for: target, eventID: replyID, in: room)
                ?? (target.content["body"]?.stringValue ?? "")
            let (strippedTarget, _) = stripMatrixReplyFallback(targetBody)
            replyBody = strippedTarget
            if let targetSender = target.sender {
                replySender = displayNameForUser(targetSender, in: room)
            }
        }

        // Media thumbnail MXC
        var thumbMXC: String? = nil
        if msgtype == "m.image" || msgtype == "m.sticker" {
            thumbMXC = event.content["info"]?["thumbnail_url"]?.stringValue
                ?? event.content["url"]?.stringValue
        } else if msgtype == "m.video" {
            thumbMXC = event.content["info"]?["thumbnail_url"]?.stringValue
        }
        if let mxc = thumbMXC, !mxc.hasPrefix("mxc://") {
            thumbMXC = nil
        }

        // Full-size media (for the lightbox, playback and "open")
        var mediaMXC: String? = nil
        var mediaFileName: String? = nil
        var mediaMimeType: String? = nil
        var mediaSize: Int64? = nil
        switch msgtype {
        case "m.image", "m.video", "m.audio", "m.file", "m.sticker":
            if let url = event.content["url"]?.stringValue, url.hasPrefix("mxc://") {
                mediaMXC = url
            }
            mediaFileName = nonBlank(event.content["filename"]?.stringValue) ?? nonBlank(cleanBody)
            mediaMimeType = event.content["info"]?["mimetype"]?.stringValue
            mediaSize = event.content["info"]?["size"]?.int64Value
        default:
            break
        }

        // Reactions aggregation
        let reactions = aggregateReactions(for: eventID, in: room, myUserID: myUserID)

        let tsMs = event.originServerTs ?? 0
        let timestamp = tsMs > 0
            ? Date(timeIntervalSince1970: Double(tsMs) / 1000.0)
            : Date()

        return OmniaMessage(
            id: eventID,
            roomID: room.roomID,
            senderID: sender,
            senderName: senderName,
            body: cleanBody,
            msgtype: msgtype,
            timestamp: timestamp,
            isFromMe: sender == myUserID,
            isEncrypted: isEncrypted,
            isRedacted: isRedacted,
            isLocalEcho: false,
            replyToBody: replyBody,
            replyToSender: replySender,
            mediaThumbnailMXC: thumbMXC,
            reactions: reactions,
            sendState: .sent,
            isEdited: verifiedEdit != nil,
            replyToEventID: replyEventID,
            mediaMXC: mediaMXC,
            mediaFileName: mediaFileName,
            mediaMimeType: mediaMimeType,
            mediaSizeBytes: mediaSize
        )
    }

    /// The text of the latest edit of `event`, but only if it was sent by the event's own sender.
    private func verifiedEditBody(for event: MatrixRawEvent, eventID: String, in room: RoomState) -> String? {
        guard let edit = room.editsByTarget[eventID],
              let editor = edit.sender,
              editor == event.sender else { return nil }
        return edit.body
    }

    private func makeMessage(from echo: LocalEcho, myUserID: String) -> OmniaMessage {
        let sendState: OmniaSendState
        if echo.assignedEventID != nil {
            sendState = .sent
        } else {
            switch echo.state {
            case .sending: sendState = .sending
            case .failed(let reason): sendState = .failed(reason)
            }
        }
        return OmniaMessage(
            id: echo.assignedEventID ?? "local_\(echo.txnID)",
            roomID: echo.roomID,
            senderID: myUserID,
            senderName: "You",
            body: echo.body,
            msgtype: echo.msgtype,
            timestamp: echo.timestamp,
            isFromMe: true,
            isEncrypted: false,
            isRedacted: false,
            isLocalEcho: true,
            replyToBody: echo.replyToBody,
            replyToSender: echo.replyToSender,
            mediaThumbnailMXC: nil,
            reactions: [],
            sendState: sendState,
            replyToEventID: echo.replyToEventID,
            mediaFileName: echo.fileURL != nil ? echo.body : nil
        )
    }

    private func aggregateReactions(for eventID: String, in room: RoomState, myUserID: String) -> [OmniaReactionSummary] {
        guard let map = room.reactionsByTarget[eventID], !map.isEmpty else { return [] }
        var counts: [String: Int] = [:]
        var order: [String] = []
        var myEvents: [String: String] = [:]

        for (reactionEventID, record) in map {
            if counts[record.emoji] == nil {
                order.append(record.emoji)
            }
            counts[record.emoji, default: 0] += 1
            if record.sender == myUserID {
                myEvents[record.emoji] = reactionEventID
            }
        }

        return order.map { emoji in
            OmniaReactionSummary(
                emoji: emoji,
                count: counts[emoji] ?? 1,
                includesMe: myEvents[emoji] != nil,
                myEventID: myEvents[emoji]
            )
        }
    }

    /// Strips legacy Matrix rich-reply `> <@user> quote\n\nactual body` fallback lines.
    private func stripMatrixReplyFallback(_ body: String) -> (body: String, quotedFallback: String?) {
        guard body.hasPrefix("> ") else { return (body, nil) }
        let lines = body.components(separatedBy: "\n")
        var idx = 0
        var quotedLines: [String] = []
        while idx < lines.count, lines[idx].hasPrefix("> ") || lines[idx] == ">" {
            let stripped = lines[idx].hasPrefix("> ") ? String(lines[idx].dropFirst(2)) : ""
            quotedLines.append(stripped)
            idx += 1
        }
        // Skip blank separator line after fallback block
        if idx < lines.count, lines[idx].trimmingCharacters(in: .whitespaces).isEmpty {
            idx += 1
        }
        guard idx < lines.count else { return (body, nil) }
        let remainder = lines[idx...].joined(separator: "\n")
        let quotedText = quotedLines.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        return (remainder, quotedText.isEmpty ? nil : quotedText)
    }

    private func rebuildActiveMessages() {
        guard let chat = selectedChat else {
            if !activeMessages.isEmpty { activeMessages = [] }
            if hasMoreLocalMessages { hasMoreLocalMessages = false }
            if canLoadEarlierMessages { canLoadEarlierMessages = false }
            return
        }
        let myID = credentials?.userID ?? ""

        // Pick the newest `activeMessageWindow` events across the chat's rooms first, then build only those.
        var refs: [(ts: Int64, roomID: String, eventID: String)] = []
        for roomID in chat.memberRoomIDs {
            guard let room = rooms[roomID] else { continue }
            for eventID in room.timelineOrder {
                refs.append((room.eventsByID[eventID]?.originServerTs ?? 0, roomID, eventID))
            }
        }
        refs.sort { lhs, rhs in
            lhs.ts != rhs.ts ? lhs.ts < rhs.ts : lhs.eventID < rhs.eventID
        }
        let moreLocal = refs.count > activeMessageWindow
        var combined: [OmniaMessage] = []
        var seenIDs = Set<String>()
        for ref in refs.suffix(activeMessageWindow) {
            guard let room = rooms[ref.roomID], let event = room.eventsByID[ref.eventID] else { continue }
            let message = makeMessage(from: event, in: room, myUserID: myID)
            if seenIDs.insert(message.id).inserted {
                combined.append(message)
            }
        }
        for roomID in chat.memberRoomIDs {
            guard let room = rooms[roomID] else { continue }
            for echo in room.localEchoes {
                let message = makeMessage(from: echo, myUserID: myID)
                // An accepted echo can share its ID with the real event that has just arrived.
                if seenIDs.insert(message.id).inserted {
                    combined.append(message)
                }
            }
        }

        // Actual timestamps decide the order, so a stale local echo can't stay stuck ahead of newer messages.
        combined.sort { lhs, rhs in
            lhs.timestamp != rhs.timestamp ? lhs.timestamp < rhs.timestamp : lhs.id < rhs.id
        }

        if combined != activeMessages {
            activeMessages = combined
        }

        // A room with no token yet (restored from the cache) can still page back via its newest `/messages` page.
        let serverHasMore = chat.memberRoomIDs.contains { roomID in
            guard let room = rooms[roomID] else { return false }
            return !room.hasReachedStart && (room.prevBatch != nil || !room.timelineOrder.isEmpty)
        }
        if hasMoreLocalMessages != moreLocal { hasMoreLocalMessages = moreLocal }
        let canLoad = moreLocal || serverHasMore
        if canLoadEarlierMessages != canLoad { canLoadEarlierMessages = canLoad }

        // Prefetch any media thumbnails in the active timeline
        for msg in combined {
            if let mxc = msg.mediaThumbnailMXC {
                requestMediaThumbnail(for: mxc)
            }
        }
    }

    // MARK: Chat Selection & History Backfill

    func selectChat(_ chatID: String?) {
        if selectedChatID != chatID {
            // The composer of the previous chat goes away with its view: never leave `isComposing` stuck.
            if isComposing { endComposing() }
            activeMessageWindow = Self.defaultMessageWindow
            selectedChatID = chatID
        }
        if sendError != nil { sendError = nil }
        rebuildActiveMessages()

        guard let chat = selectedChat, let creds = credentials else { return }

        // Rooms with a gap from a limited sync get it filled; rooms with little cached history get their latest messages.
        let gapRoomIDs = chat.memberRoomIDs.filter { rooms[$0]?.needsBackfill == true }
        let roomsNeedingHistory = chat.memberRoomIDs.filter { roomID in
            guard let room = rooms[roomID], !room.needsBackfill,
                  !loadingMessageRoomIDs.contains(roomID) else { return false }
            return !room.hasFetchedHistory && room.timelineOrder.count < 10
        }

        for roomID in gapRoomIDs {
            Task { [weak self] in
                await self?.fillGap(roomID: roomID, credentials: creds)
            }
        }
        guard !roomsNeedingHistory.isEmpty else { return }

        loadingMessageRoomIDs.formUnion(roomsNeedingHistory)
        Task { [weak self] in
            guard let self else { return }
            var didBackfill = false
            for roomID in roomsNeedingHistory {
                defer { self.loadingMessageRoomIDs.remove(roomID) }
                guard let page = try? await OmniaMatrixService.fetchMessagesPage(
                    credentials: creds,
                    roomID: roomID,
                    from: nil,
                    limit: 30
                ) else { continue }
                guard self.isCurrentSession(creds) else { return }
                guard var room = self.rooms[roomID] else { continue }
                room.hasFetchedHistory = true
                // Continue pagination from here when a sync never gave us a token.
                if room.prevBatch == nil {
                    room.prevBatch = page.end
                    room.hasReachedStart = page.end == nil
                }
                self.applyHistoryPage(page, to: &room, myUserID: creds.userID)
                self.rooms[roomID] = room
                didBackfill = true
            }
            guard self.isCurrentSession(creds) else { return }
            if didBackfill {
                self.rebuildChatsAndSelection()
                self.scheduleSaveSyncCache()
            }
        }
    }

    /// Applies a `/messages` page (newest first) oldest-first so edits and reactions resolve cleanly.
    /// Only message-level events are applied: history never rewrites room state.
    private func applyHistoryPage(_ page: MatrixMessagesPage, to room: inout RoomState, myUserID: String) {
        var timelineDirty = false
        for event in page.events.reversed() {
            applyTimelineEvent(event, to: &room, myUserID: myUserID, timelineDirty: &timelineDirty)
        }
        if timelineDirty {
            sortAndTrimTimeline(&room)
        }
    }

    /// Fetches the events a limited `/sync` skipped, walking back from the chunk's `prev_batch`
    /// until we reach an event we already have (or give up after a few pages).
    private func fillGap(roomID: String, credentials creds: OmniaCredentials) async {
        guard gapBackfillRoomIDs.insert(roomID).inserted else { return }
        loadingMessageRoomIDs.insert(roomID)
        defer {
            gapBackfillRoomIDs.remove(roomID)
            loadingMessageRoomIDs.remove(roomID)
        }

        var didApply = false
        var didFail = false
        var pagesFetched = 0
        while pagesFetched < 4 {
            guard isCurrentSession(creds), let current = rooms[roomID], let token = current.prevBatch else { break }
            guard let page = try? await OmniaMatrixService.fetchMessagesPage(
                credentials: creds,
                roomID: roomID,
                from: token,
                limit: 50
            ) else {
                // Network failure: `needsBackfill` stays set, so selecting the chat retries.
                didFail = true
                break
            }
            guard isCurrentSession(creds), var room = rooms[roomID] else { return }

            let reachedKnownEvent = page.events.contains { event in
                guard let id = event.eventID else { return false }
                return room.eventsByID[id] != nil
            }
            applyHistoryPage(page, to: &room, myUserID: creds.userID)
            room.prevBatch = page.end
            if page.end == nil { room.hasReachedStart = true }
            if reachedKnownEvent || page.end == nil || page.events.isEmpty {
                room.needsBackfill = false
            }
            rooms[roomID] = room
            didApply = true
            pagesFetched += 1
            if !room.needsBackfill { break }
        }

        guard isCurrentSession(creds) else { return }
        if !didFail, var room = rooms[roomID], room.needsBackfill {
            // Bigger than we're willing to fetch: stop retrying so we don't loop forever.
            room.needsBackfill = false
            rooms[roomID] = room
        }
        if didApply {
            rebuildChatsAndSelection()
            scheduleSaveSyncCache()
        }
    }

    // MARK: History pagination

    /// Shows older messages of the selected chat: first from what is already cached, then from the server.
    func loadEarlierMessages() async {
        guard let chat = selectedChat, let creds = credentials, !isLoadingEarlierMessages else { return }

        if hasMoreLocalMessages {
            activeMessageWindow += Self.messageWindowStep
            rebuildActiveMessages()
            return
        }

        isLoadingEarlierMessages = true
        defer { isLoadingEarlierMessages = false }

        var fetchedAny = false
        for roomID in chat.memberRoomIDs {
            guard let room = rooms[roomID], !room.hasReachedStart,
                  room.prevBatch != nil || !room.timelineOrder.isEmpty else { continue }
            // Without a token (restored from the cache) the first page is the newest one, which also yields a token.
            let token = room.prevBatch
            guard let page = try? await OmniaMatrixService.fetchMessagesPage(
                credentials: creds,
                roomID: roomID,
                from: token,
                limit: token == nil ? 60 : Self.messageWindowStep
            ) else {
                showSendError("Couldn't load earlier messages")
                continue
            }
            guard isCurrentSession(creds), var updated = rooms[roomID] else { return }
            updated.prevBatch = page.end
            if page.end == nil { updated.hasReachedStart = true }
            applyHistoryPage(page, to: &updated, myUserID: creds.userID)
            rooms[roomID] = updated
            fetchedAny = true
        }

        guard isCurrentSession(creds) else { return }
        if fetchedAny {
            activeMessageWindow += Self.messageWindowStep
            rebuildActiveMessages()
            scheduleSaveSyncCache()
        } else {
            // Nothing more on the server for any room.
            rebuildActiveMessages()
        }
    }

    // MARK: Sneak Peek Handling (Phase 3)

    private func handleNewIncomingMessages(_ incoming: [(roomID: String, event: MatrixRawEvent)]) {
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        let myID = credentials?.userID ?? ""

        for (roomID, event) in incoming {
            guard let room = rooms[roomID],
                  isRoomEligible(room, myUserID: myID, nowMs: nowMs),
                  !isRoomMuted(room, myUserID: myID, nowMs: nowMs) else { continue }

            // Respect network_notifications == "mentions"
            if let network = resolveNetwork(for: room, myUserID: myID),
               accountData.networkNotifications[network.rawValue] == "mentions",
               room.highlightCount == 0 {
                continue
            }

            let message = makeMessage(from: event, in: room, myUserID: myID)
            guard !message.isFromMe, !message.isRedacted else { continue }

            let code = message.isEncrypted ? nil : cachedVerificationCode(for: message)
            let is2FA = code != nil && Defaults[.omniaShow2FABanner]
            let allowSneakPeek = Defaults[.omniaSneakPeekEnabled] && Defaults[.omniaClosedNotchMode] != .off

            guard is2FA || allowSneakPeek else { continue }

            // Find parent chat (handles merged chats)
            let chat = chats.first { $0.id == roomID || $0.memberRoomIDs.contains(roomID) }
            let chatID = chat?.id ?? roomID
            let chatName = chat?.displayName ?? resolveDisplayName(for: [room], myUserID: myID)
            let network = resolveNetwork(for: room, myUserID: myID) ?? chat?.primaryNetwork
            let avatarMXC = chat?.avatarMXC ?? resolveAvatarMXC(for: [room], myUserID: myID)
            if let avatarMXC {
                requestAvatar(for: avatarMXC)
            }

            let isGroup = !(chat?.isDirect ?? directRoomIDs.contains(roomID))
            let item = OmniaSneakPeekItem(
                id: message.id,
                roomID: chatID,
                chatName: chatName,
                senderName: isGroup ? message.senderName : nil,
                preview: message.previewText,
                network: network,
                avatarMXC: avatarMXC,
                verificationCode: code,
                timestamp: message.timestamp
            )

            presentSneakPeek(item, duration: is2FA ? 12.0 : 6.0)
        }
    }

    private func presentSneakPeek(_ item: OmniaSneakPeekItem, duration: TimeInterval) {
        sneakPeekHideTask?.cancel()
        withAnimation(.spring(response: 0.35, dampingFraction: 0.82)) {
            activeSneakPeek = item
        }
        if !isSneakPeekHovered {
            scheduleSneakPeekHide(forID: item.id, after: duration)
        }
    }

    func setSneakPeekHovered(_ hovered: Bool) {
        isSneakPeekHovered = hovered
        guard let current = activeSneakPeek else { return }
        if hovered {
            sneakPeekHideTask?.cancel()
            sneakPeekHideTask = nil
        } else {
            scheduleSneakPeekHide(forID: current.id, after: 2.2)
        }
    }

    private func scheduleSneakPeekHide(forID itemID: String, after duration: TimeInterval) {
        sneakPeekHideTask?.cancel()
        sneakPeekHideTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(duration))
            guard let self, !Task.isCancelled else { return }
            if self.activeSneakPeek?.id == itemID && !self.isSneakPeekHovered {
                self.dismissSneakPeek()
            }
        }
    }

    func dismissSneakPeek() {
        isSneakPeekHovered = false
        sneakPeekHideTask?.cancel()
        sneakPeekHideTask = nil
        if activeSneakPeek != nil {
            withAnimation(.smooth) {
                activeSneakPeek = nil
            }
        }
    }

    // MARK: Quick Reply, Reactions, Mark Read, Snooze, Files

    func draft(for chatID: String) -> String {
        drafts[chatID] ?? ""
    }

    func setDraft(_ text: String, for chatID: String) {
        if text.isEmpty {
            drafts.removeValue(forKey: chatID)
        } else {
            drafts[chatID] = text
        }
    }

    private func beginSending(in roomID: String) {
        sendingCountsByRoom[roomID, default: 0] += 1
        sendingRoomIDs.insert(roomID)
    }

    private func endSending(in roomID: String) {
        let next = (sendingCountsByRoom[roomID] ?? 1) - 1
        if next <= 0 {
            sendingCountsByRoom.removeValue(forKey: roomID)
            sendingRoomIDs.remove(roomID)
        } else {
            sendingCountsByRoom[roomID] = next
        }
    }

    // MARK: Sending: replies, edits, files and local echoes

    private static let localReactionPrefix = "local_react_"
    private static let localEchoPrefix = "local_"

    /// The room a send for `chat` goes to: the replied-to message's room, otherwise the chat's send room.
    private func sendTargetRoomID(for chat: OmniaChat) -> String {
        replyTargets[chat.id]?.roomID ?? chat.effectiveSendRoomID
    }

    /// Whether the room is end-to-end encrypted. omnia can't do Olm/Megolm here, so such rooms are read-only.
    func isRoomEncrypted(_ roomID: String) -> Bool {
        rooms[roomID]?.isEncrypted ?? false
    }

    func sendReply(to chat: OmniaChat, text: String) async {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let creds = credentials else { return }

        if let editing = editTargets[chat.id] {
            guard !isRoomEncrypted(editing.roomID), !chat.isEncryptedRoom else {
                showSendError("Encrypted rooms can only be edited in omnia")
                return
            }
            await performEdit(of: editing, newText: trimmed, chat: chat, credentials: creds)
            return
        }

        let targetRoomID = sendTargetRoomID(for: chat)
        let isEncrypted = rooms[targetRoomID]?.isEncrypted ?? chat.isEncryptedRoom
        guard !isEncrypted else {
            // Never send cleartext into an encrypted room.
            showSendError("Encrypted rooms can only be replied to in omnia")
            return
        }

        var echo = LocalEcho(
            txnID: UUID().uuidString,
            roomID: targetRoomID,
            body: trimmed,
            msgtype: "m.text",
            timestamp: Date(),
            assignedEventID: nil
        )
        if let reply = replyTargets[chat.id], !reply.isLocalEcho {
            echo.replyToEventID = reply.id
            echo.replyToBody = reply.previewText
            echo.replyToSender = reply.senderName
        }

        // Optimistic update
        drafts.removeValue(forKey: chat.id)
        replyTargets.removeValue(forKey: chat.id)
        sendError = nil
        appendEcho(echo)
        await deliverEcho(txnID: echo.txnID, roomID: targetRoomID, chat: chat, credentials: creds)
    }

    func sendFile(to chat: OmniaChat, fileURL: URL) async {
        await sendFile(to: chat, fileURL: fileURL, isTemporary: false)
    }

    private func sendFile(to chat: OmniaChat, fileURL: URL, isTemporary: Bool) async {
        guard let creds = credentials else { return }
        let targetRoomID = chat.effectiveSendRoomID
        let isEncrypted = rooms[targetRoomID]?.isEncrypted ?? chat.isEncryptedRoom
        guard !isEncrypted else {
            showSendError("Encrypted rooms can only receive files in omnia")
            if isTemporary { try? FileManager.default.removeItem(at: fileURL) }
            return
        }

        var echo = LocalEcho(
            txnID: UUID().uuidString,
            roomID: targetRoomID,
            body: fileURL.lastPathComponent,
            msgtype: OmniaMatrixService.msgtype(forMIME: OmniaMatrixService.mimeType(for: fileURL)),
            timestamp: Date(),
            assignedEventID: nil
        )
        echo.fileURL = fileURL
        echo.isTemporaryFile = isTemporary

        sendError = nil
        appendEcho(echo)
        await deliverEcho(txnID: echo.txnID, roomID: targetRoomID, chat: chat, credentials: creds)
    }

    /// Sends files or an image from the pasteboard (⌘V). Returns `false` when the pasteboard holds plain
    /// text (or nothing sendable) so the text field can paste normally.
    func handlePasteboardAttachment(for chat: OmniaChat) -> Bool {
        guard credentials != nil, !chat.isEncryptedRoom else { return false }
        let pasteboard = NSPasteboard.general

        // Files copied in Finder
        if let urls = pasteboard.readObjects(
            forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]
        ) as? [URL], !urls.isEmpty {
            for url in urls.prefix(5) {
                Task { [weak self] in
                    await self?.sendFile(to: chat, fileURL: url)
                }
            }
            return true
        }

        // Text wins over an image, so copying from a web page or document still pastes as text.
        if let text = pasteboard.string(forType: .string), !text.isEmpty {
            return false
        }

        guard let image = (pasteboard.readObjects(forClasses: [NSImage.self], options: nil) as? [NSImage])?.first,
              let tiff = image.tiffRepresentation,
              let bitmap = NSBitmapImageRep(data: tiff),
              let png = bitmap.representation(using: .png, properties: [:]) else {
            return false
        }
        let url = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("omnia-paste-\(UUID().uuidString).png", isDirectory: false)
        guard (try? png.write(to: url, options: .atomic)) != nil else { return false }
        Task { [weak self] in
            await self?.sendFile(to: chat, fileURL: url, isTemporary: true)
        }
        return true
    }

    // MARK: Local echoes

    private func appendEcho(_ echo: LocalEcho) {
        guard var room = rooms[echo.roomID] else { return }
        room.localEchoes.append(echo)
        rooms[echo.roomID] = room
        rebuildChatsAndSelection()
    }

    private func updateEcho(txnID: String, roomID: String, _ mutate: (inout LocalEcho) -> Void) {
        guard var room = rooms[roomID],
              let index = room.localEchoes.firstIndex(where: { $0.txnID == txnID }) else { return }
        mutate(&room.localEchoes[index])
        rooms[roomID] = room
    }

    private func removeEcho(txnID: String, roomID: String) {
        guard var room = rooms[roomID],
              let index = room.localEchoes.firstIndex(where: { $0.txnID == txnID }) else { return }
        let echo = room.localEchoes.remove(at: index)
        if echo.isTemporaryFile, let url = echo.fileURL {
            try? FileManager.default.removeItem(at: url)
        }
        rooms[roomID] = room
    }

    /// The server accepted the event: keep the echo only until the real event arrives through /sync.
    private func completeEcho(txnID: String, roomID: String, eventID: String) {
        guard var room = rooms[roomID],
              let index = room.localEchoes.firstIndex(where: { $0.txnID == txnID }) else { return }
        let echo = room.localEchoes[index]
        if echo.isTemporaryFile, let url = echo.fileURL {
            try? FileManager.default.removeItem(at: url)
        }
        if room.eventsByID[eventID] != nil {
            room.localEchoes.remove(at: index)
        } else {
            room.localEchoes[index].assignedEventID = eventID
            room.localEchoes[index].assignedAt = Date()
            room.localEchoes[index].fileURL = nil
            room.localEchoes[index].isTemporaryFile = false
        }
        rooms[roomID] = room
    }

    private func deliverEcho(
        txnID: String,
        roomID: String,
        chat: OmniaChat,
        credentials creds: OmniaCredentials
    ) async {
        guard let echo = rooms[roomID]?.localEchoes.first(where: { $0.txnID == txnID }),
              deliveringTxnIDs.insert(txnID).inserted else { return }
        // Never send cleartext into an encrypted room, even when retrying an old echo.
        guard rooms[roomID]?.isEncrypted != true else {
            removeEcho(txnID: txnID, roomID: roomID)
            deliveringTxnIDs.remove(txnID)
            showSendError("Encrypted rooms can only be replied to in omnia")
            rebuildChatsAndSelection()
            return
        }

        if case .failed = echo.state {
            updateEcho(txnID: txnID, roomID: roomID) { $0.state = .sending }
            rebuildActiveMessages()
        }
        beginSending(in: roomID)
        defer {
            endSending(in: roomID)
            deliveringTxnIDs.remove(txnID)
        }

        do {
            let eventID: String
            if let fileURL = echo.fileURL {
                eventID = try await uploadEcho(txnID: txnID, roomID: roomID, fileURL: fileURL, credentials: creds)
            } else {
                eventID = try await OmniaMatrixService.sendTextMessage(
                    credentials: creds,
                    roomID: roomID,
                    body: echo.body,
                    txnID: txnID,
                    replyToEventID: echo.replyToEventID
                )
            }
            guard isCurrentSession(creds) else { return }
            let wasTextMessage = echo.fileURL == nil
            completeEcho(txnID: txnID, roomID: roomID, eventID: eventID)
            if wasTextMessage, Defaults[.omniaMarkReadOnReply] {
                await markAsRead(chat)
            }
            rebuildChatsAndSelection()
        } catch is CancellationError {
            guard isCurrentSession(creds) else { return }
            removeEcho(txnID: txnID, roomID: roomID)
            rebuildChatsAndSelection()
        } catch {
            guard isCurrentSession(creds) else { return }
            let message = error.localizedDescription
            updateEcho(txnID: txnID, roomID: roomID) { $0.state = .failed(message) }
            showSendError(message)
            rebuildChatsAndSelection()
        }
    }

    private func uploadEcho(
        txnID: String,
        roomID: String,
        fileURL: URL,
        credentials creds: OmniaCredentials
    ) async throws -> String {
        let task = Task<String, Error> {
            try await OmniaMatrixService.uploadAndSendFile(
                credentials: creds,
                roomID: roomID,
                fileURL: fileURL,
                txnID: txnID,
                progress: { [weak self] fraction in
                    Task { @MainActor [weak self] in
                        self?.setUploadProgress(fraction, txnID: txnID)
                    }
                }
            )
        }
        uploadTasks[txnID] = task
        defer {
            uploadTasks.removeValue(forKey: txnID)
            uploadProgress.removeValue(forKey: txnID)
        }
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }

    private func setUploadProgress(_ fraction: Double, txnID: String) {
        guard deliveringTxnIDs.contains(txnID) else { return }
        let previous = uploadProgress[txnID] ?? -1
        if fraction >= 1 || fraction - previous >= 0.02 {
            uploadProgress[txnID] = fraction
        }
    }

    /// Cancels an in-flight upload (its echo is removed).
    func cancelUpload(_ message: OmniaMessage) {
        guard let txnID = echoTxnID(of: message) else { return }
        uploadTasks[txnID]?.cancel()
    }

    private func echoTxnID(of message: OmniaMessage) -> String? {
        guard message.isLocalEcho, message.id.hasPrefix(Self.localEchoPrefix) else { return nil }
        return String(message.id.dropFirst(Self.localEchoPrefix.count))
    }

    /// Re-sends a failed local echo (same transaction ID, so the server never duplicates it).
    func retrySend(_ message: OmniaMessage, in chat: OmniaChat) async {
        guard let creds = credentials, let txnID = echoTxnID(of: message), message.sendState.isFailed else { return }
        await deliverEcho(txnID: txnID, roomID: message.roomID, chat: chat, credentials: creds)
    }

    /// Removes a failed local echo without sending it.
    func discardFailedMessage(_ message: OmniaMessage) {
        guard let txnID = echoTxnID(of: message), message.sendState.isFailed else { return }
        removeEcho(txnID: txnID, roomID: message.roomID)
        rebuildChatsAndSelection()
    }

    private var hasAnyLocalEcho: Bool {
        rooms.values.contains { !$0.localEchoes.isEmpty }
    }

    private func scheduleEchoMaintenanceIfNeeded() {
        guard echoMaintenanceTask == nil, hasAnyLocalEcho else { return }
        echoMaintenanceTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(15))
                guard let self, !Task.isCancelled else { return }
                if self.pruneLocalEchoes() {
                    self.rebuildChatsAndSelection()
                }
                if !self.hasAnyLocalEcho {
                    self.echoMaintenanceTask = nil
                    return
                }
            }
        }
    }

    /// Expires stale echoes: accepted ones whose real event never showed up, sends that silently stalled,
    /// and failed ones nobody retried. Returns whether anything changed.
    private func pruneLocalEchoes() -> Bool {
        let now = Date()
        var changed = false
        for (roomID, room) in rooms where !room.localEchoes.isEmpty {
            var updatedRoom = room
            var kept: [LocalEcho] = []
            for var echo in room.localEchoes {
                let age = now.timeIntervalSince(echo.timestamp)
                var drop = false
                if let assignedAt = echo.assignedAt {
                    drop = now.timeIntervalSince(assignedAt) > 45
                } else if case .failed = echo.state {
                    drop = age > 6 * 3600
                } else if !deliveringTxnIDs.contains(echo.txnID), age > 30 {
                    echo.state = .failed("Sending timed out")
                    changed = true
                }
                if drop {
                    if echo.isTemporaryFile, let url = echo.fileURL {
                        try? FileManager.default.removeItem(at: url)
                    }
                    changed = true
                } else {
                    kept.append(echo)
                }
            }
            updatedRoom.localEchoes = kept
            rooms[roomID] = updatedRoom
        }
        return changed
    }

    // MARK: Reply, edit, delete and copy

    func beginReply(to message: OmniaMessage, in chat: OmniaChat) {
        guard !message.isLocalEcho, !message.isRedacted,
              !isRoomEncrypted(message.roomID), !chat.isEncryptedRoom else { return }
        if editTargets.removeValue(forKey: chat.id) != nil {
            restoreDraftAfterEdit(for: chat.id)
        }
        replyTargets[chat.id] = message
        requestComposerFocus(chatID: chat.id)
    }

    func beginEdit(_ message: OmniaMessage, in chat: OmniaChat) {
        guard message.isFromMe, !message.isLocalEcho, !message.isRedacted, !message.isEncrypted,
              message.msgtype == "m.text",
              !isRoomEncrypted(message.roomID), !chat.isEncryptedRoom else { return }
        if editTargets[chat.id] == nil {
            editReturnDrafts[chat.id] = drafts[chat.id] ?? ""
        }
        replyTargets.removeValue(forKey: chat.id)
        editTargets[chat.id] = message
        setDraft(message.body, for: chat.id)
        requestComposerFocus(chatID: chat.id)
    }

    /// Cancels a pending reply or edit (Esc in the composer).
    func cancelComposerContext(in chat: OmniaChat) {
        replyTargets.removeValue(forKey: chat.id)
        if editTargets.removeValue(forKey: chat.id) != nil {
            restoreDraftAfterEdit(for: chat.id)
        }
    }

    func hasComposerContext(for chat: OmniaChat) -> Bool {
        replyTargets[chat.id] != nil || editTargets[chat.id] != nil
    }

    private func restoreDraftAfterEdit(for chatID: String) {
        setDraft(editReturnDrafts.removeValue(forKey: chatID) ?? "", for: chatID)
    }

    private func performEdit(
        of message: OmniaMessage,
        newText: String,
        chat: OmniaChat,
        credentials creds: OmniaCredentials
    ) async {
        editTargets.removeValue(forKey: chat.id)
        restoreDraftAfterEdit(for: chat.id)
        guard newText != message.body else { return }

        let roomID = message.roomID
        let previous = rooms[roomID]?.editsByTarget[message.id]
        let optimistic = OmniaEditRecord(
            body: newText,
            ts: Int64(Date().timeIntervalSince1970 * 1000),
            sender: creds.userID
        )
        if var room = rooms[roomID] {
            room.editsByTarget[message.id] = optimistic
            rooms[roomID] = room
            rebuildChatsAndSelection()
        }

        do {
            _ = try await OmniaMatrixService.sendEdit(
                credentials: creds,
                roomID: roomID,
                targetEventID: message.id,
                newBody: newText,
                txnID: UUID().uuidString
            )
            guard isCurrentSession(creds) else { return }
            scheduleSaveSyncCache()
        } catch {
            guard isCurrentSession(creds) else { return }
            if var room = rooms[roomID], room.editsByTarget[message.id]?.body == newText {
                room.editsByTarget[message.id] = previous
                rooms[roomID] = room
                rebuildChatsAndSelection()
            }
            showSendError("Couldn't edit message: \(error.localizedDescription)")
        }
    }

    /// Redacts one of the user's own messages.
    func deleteMessage(_ message: OmniaMessage) async {
        guard let creds = credentials, message.isFromMe, !message.isLocalEcho, !message.isRedacted,
              !isRoomEncrypted(message.roomID) else { return }
        let roomID = message.roomID

        if var room = rooms[roomID] {
            room.redactedEventIDs.insert(message.id)
            rooms[roomID] = room
            rebuildChatsAndSelection()
        }
        do {
            try await OmniaMatrixService.redactEvent(
                credentials: creds,
                roomID: roomID,
                eventID: message.id,
                txnID: UUID().uuidString
            )
            guard isCurrentSession(creds) else { return }
            scheduleSaveSyncCache()
        } catch {
            guard isCurrentSession(creds) else { return }
            if var room = rooms[roomID] {
                room.redactedEventIDs.remove(message.id)
                rooms[roomID] = room
                rebuildChatsAndSelection()
            }
            showSendError("Couldn't delete message: \(error.localizedDescription)")
        }
    }

    func copyMessageText(_ message: OmniaMessage) {
        guard !message.isRedacted, !message.isEncrypted else { return }
        let text = message.body.isEmpty ? message.previewText : message.body
        guard !text.isEmpty else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    // MARK: Reactions

    func toggleReaction(on message: OmniaMessage, emoji: String) async {
        guard let creds = credentials, !message.isLocalEcho else { return }
        let roomID = message.roomID

        // Reactions are cleartext events: never send them into end-to-end encrypted rooms.
        guard !isRoomEncrypted(roomID) else {
            showSendError("Reactions in encrypted rooms are only available in omnia")
            return
        }

        if let existing = message.reactions.first(where: { $0.emoji == emoji && $0.includesMe }),
           let myEventID = existing.myEventID {
            if myEventID.hasPrefix(Self.localReactionPrefix) {
                // Still being sent: there is no server event to redact yet. Remove it locally and
                // redact the real event as soon as the send returns its ID.
                cancelledLocalReactionIDs.insert(myEventID)
                _ = removeReactionRecord(eventID: myEventID, targetID: message.id, roomID: roomID)
                return
            }

            // Snapshot for rollback if redaction fails; optimistically remove
            let previousRecord = removeReactionRecord(eventID: myEventID, targetID: message.id, roomID: roomID)
            do {
                try await OmniaMatrixService.redactEvent(
                    credentials: creds,
                    roomID: roomID,
                    eventID: myEventID,
                    txnID: UUID().uuidString
                )
            } catch {
                guard isCurrentSession(creds) else { return }
                if let previousRecord, var room = rooms[roomID] {
                    var map = room.reactionsByTarget[message.id] ?? [:]
                    map[myEventID] = previousRecord
                    room.reactionsByTarget[message.id] = map
                    room.reactionTargetByEventID[myEventID] = message.id
                    rooms[roomID] = room
                    rebuildActiveMessages()
                }
                showSendError(error.localizedDescription)
            }
        } else {
            let tempID = Self.localReactionPrefix + UUID().uuidString
            if var room = rooms[roomID] {
                var map = room.reactionsByTarget[message.id] ?? [:]
                map[tempID] = OmniaReactionRecord(sender: creds.userID, emoji: emoji)
                room.reactionsByTarget[message.id] = map
                room.reactionTargetByEventID[tempID] = message.id
                rooms[roomID] = room
                rebuildActiveMessages()
            }
            do {
                let realID = try await OmniaMatrixService.sendReaction(
                    credentials: creds,
                    roomID: roomID,
                    targetEventID: message.id,
                    emoji: emoji,
                    txnID: UUID().uuidString
                )
                guard isCurrentSession(creds) else { return }
                if cancelledLocalReactionIDs.remove(tempID) != nil {
                    // The user took the reaction back while it was in flight: redact the real event now.
                    // (The optimistic record is already gone; the server event may also have synced in.)
                    if var room = rooms[roomID] {
                        room.reactionsByTarget[message.id]?.removeValue(forKey: realID)
                        room.reactionTargetByEventID.removeValue(forKey: realID)
                        rooms[roomID] = room
                        rebuildActiveMessages()
                    }
                    do {
                        try await OmniaMatrixService.redactEvent(
                            credentials: creds,
                            roomID: roomID,
                            eventID: realID,
                            txnID: UUID().uuidString
                        )
                    } catch {
                        guard isCurrentSession(creds) else { return }
                        showSendError(error.localizedDescription)
                    }
                    return
                }
                if var room = rooms[roomID] {
                    room.reactionsByTarget[message.id]?.removeValue(forKey: tempID)
                    room.reactionTargetByEventID.removeValue(forKey: tempID)
                    var map = room.reactionsByTarget[message.id] ?? [:]
                    map[realID] = OmniaReactionRecord(sender: creds.userID, emoji: emoji)
                    room.reactionsByTarget[message.id] = map
                    room.reactionTargetByEventID[realID] = message.id
                    rooms[roomID] = room
                    rebuildActiveMessages()
                }
            } catch {
                guard isCurrentSession(creds) else { return }
                cancelledLocalReactionIDs.remove(tempID)
                _ = removeReactionRecord(eventID: tempID, targetID: message.id, roomID: roomID)
                showSendError(error.localizedDescription)
            }
        }
    }

    /// Removes one reaction record (and refreshes the timeline); returns it for rollback.
    private func removeReactionRecord(eventID: String, targetID: String, roomID: String) -> OmniaReactionRecord? {
        guard var room = rooms[roomID] else { return nil }
        let previous = room.reactionsByTarget[targetID]?[eventID]
        room.reactionsByTarget[targetID]?.removeValue(forKey: eventID)
        room.reactionTargetByEventID.removeValue(forKey: eventID)
        rooms[roomID] = room
        rebuildActiveMessages()
        return previous
    }

    // MARK: Chat actions (mute, pin, archive, unread)

    /// Mutes or unmutes every room of `chat` via omnia's `muted_until` account data.
    func setMuted(_ chat: OmniaChat, muted: Bool) async {
        guard let creds = credentials else { return }
        let roomIDs = chat.memberRoomIDs
        let previous = accountData.mutedUntil
        // Far in the future: muted until switched back on, and still muted for clients that only compare timestamps.
        let mutedForeverMs: Int64 = 4_102_444_800_000

        for roomID in roomIDs {
            if muted {
                accountData.mutedUntil[roomID] = mutedForeverMs
            } else {
                accountData.mutedUntil.removeValue(forKey: roomID)
            }
        }
        rebuildChatsAndSelection()

        do {
            try await updateAccountData(type: "au.dominicrichards.omnia.muted_until", credentials: creds) { root in
                var entries = root["rooms"]?.objectValue ?? [:]
                for roomID in roomIDs {
                    if muted {
                        entries[roomID] = .int(mutedForeverMs)
                    } else {
                        entries.removeValue(forKey: roomID)
                    }
                }
                root["rooms"] = .object(entries)
                return true
            }
            guard isCurrentSession(creds) else { return }
            scheduleSaveSyncCache()
        } catch {
            guard isCurrentSession(creds) else { return }
            for roomID in roomIDs {
                if let old = previous[roomID] {
                    accountData.mutedUntil[roomID] = old
                } else {
                    accountData.mutedUntil.removeValue(forKey: roomID)
                }
            }
            rebuildChatsAndSelection()
            showSendError("Couldn't update mute: \(error.localizedDescription)")
        }
    }

    /// Pins (`m.favourite` tag) or unpins `chat`.
    func setPinned(_ chat: OmniaChat, pinned: Bool) async {
        guard let creds = credentials else { return }
        let targetRoomIDs = pinned
            ? [chat.id]
            : chat.memberRoomIDs.filter { rooms[$0]?.isPinned == true }
        guard !targetRoomIDs.isEmpty else { return }
        let previous = targetRoomIDs.map { (roomID: $0, wasPinned: rooms[$0]?.isPinned ?? false) }

        for roomID in targetRoomIDs {
            if var room = rooms[roomID] {
                room.isPinned = pinned
                rooms[roomID] = room
            }
        }
        rebuildChatsAndSelection()

        do {
            for roomID in targetRoomIDs {
                try await OmniaMatrixService.setRoomTag(
                    credentials: creds,
                    roomID: roomID,
                    tag: "m.favourite",
                    enabled: pinned
                )
            }
            guard isCurrentSession(creds) else { return }
            scheduleSaveSyncCache()
        } catch {
            guard isCurrentSession(creds) else { return }
            for entry in previous {
                if var room = rooms[entry.roomID] {
                    room.isPinned = entry.wasPinned
                    rooms[entry.roomID] = room
                }
            }
            rebuildChatsAndSelection()
            showSendError("Couldn't update pin: \(error.localizedDescription)")
        }
    }

    /// Archives `chat` (omnia's `archived` account data). It returns by itself when a new message arrives.
    func archiveChat(_ chat: OmniaChat) async {
        guard let creds = credentials else { return }
        if chat.isUnread {
            await markAsRead(chat)
        }
        let roomIDs = chat.memberRoomIDs
        let previous = accountData.archivedRooms
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)

        for roomID in roomIDs {
            accountData.archivedRooms[roomID] = nowMs
        }
        rebuildChatsAndSelection()

        do {
            try await updateAccountData(type: "au.dominicrichards.omnia.archived", credentials: creds) { root in
                var entries = root["rooms"]?.objectValue ?? [:]
                for roomID in roomIDs {
                    entries[roomID] = .int(nowMs)
                }
                root["rooms"] = .object(entries)
                return true
            }
            guard isCurrentSession(creds) else { return }
            scheduleSaveSyncCache()
        } catch {
            guard isCurrentSession(creds) else { return }
            for roomID in roomIDs {
                if let old = previous[roomID] {
                    accountData.archivedRooms[roomID] = old
                } else {
                    accountData.archivedRooms.removeValue(forKey: roomID)
                }
            }
            rebuildChatsAndSelection()
            showSendError("Couldn't archive chat: \(error.localizedDescription)")
        }
    }

    /// Flags `chat` as unread (`m.marked_unread`).
    func markAsUnread(_ chat: OmniaChat) async {
        guard let creds = credentials, var room = rooms[chat.id] else { return }
        let wasMarked = room.isMarkedUnread
        room.isMarkedUnread = true
        rooms[chat.id] = room
        rebuildChatsAndSelection()

        do {
            try await OmniaMatrixService.setMarkedUnread(credentials: creds, roomID: chat.id, unread: true)
            guard isCurrentSession(creds) else { return }
            scheduleSaveSyncCache()
        } catch {
            guard isCurrentSession(creds) else { return }
            if var current = rooms[chat.id] {
                current.isMarkedUnread = wasMarked
                rooms[chat.id] = current
                rebuildChatsAndSelection()
            }
            showSendError("Couldn't mark as unread: \(error.localizedDescription)")
        }
    }

    /// Reads an account data event, lets `mutate` change it and writes it back. A missing event (M_NOT_FOUND)
    /// starts empty; any other failure throws, so a transient error never overwrites existing data.
    private func updateAccountData(
        type: String,
        credentials creds: OmniaCredentials,
        mutate: (inout [String: SendableJSONValue]) -> Bool
    ) async throws {
        var root = try await OmniaMatrixService.fetchAccountData(credentials: creds, type: type) ?? [:]
        guard mutate(&root) else { return }
        try await OmniaMatrixService.putAccountData(credentials: creds, type: type, content: root)
    }

    // MARK: Network switcher (merged chats)

    /// The rooms (one per network) a merged chat can send to; empty for single-room chats.
    func sendTargets(for chat: OmniaChat) -> [OmniaSendTarget] {
        guard chat.memberRoomIDs.count > 1 else { return [] }
        let myID = credentials?.userID ?? ""
        return chat.memberRoomIDs.compactMap { roomID in
            guard let room = rooms[roomID] else { return nil }
            let network = resolveNetwork(for: room, myUserID: myID)
            let fallbackTitle = nonBlank(room.name) ?? "Room"
            return OmniaSendTarget(
                roomID: roomID,
                network: network,
                title: network?.displayName ?? fallbackTitle,
                isSelected: roomID == chat.effectiveSendRoomID,
                isEncrypted: room.isEncrypted
            )
        }
    }

    func setSendRoom(_ roomID: String, for chat: OmniaChat) {
        guard chat.memberRoomIDs.contains(roomID) else { return }
        sendRoomOverrides[chat.id] = roomID
        rebuildChatsAndSelection()
    }

    // MARK: Invitations

    private func applyInvites(_ incoming: [MatrixInviteSync], resolvedRoomIDs: Set<String>) -> Bool {
        var updated = pendingInvites.filter { !resolvedRoomIDs.contains($0.roomID) }
        for invite in incoming where !resolvedRoomIDs.contains(invite.roomID) {
            let item = makeInvite(from: invite)
            if let index = updated.firstIndex(where: { $0.roomID == item.roomID }) {
                updated[index] = item
            } else {
                updated.append(item)
            }
        }
        guard updated != pendingInvites else { return false }
        pendingInvites = updated
        return true
    }

    private func makeInvite(from sync: MatrixInviteSync) -> OmniaInvite {
        let inviterName = sync.inviterID.map { localpart(of: $0) }
        let title = sync.name ?? (sync.isDirect ? inviterName : nil) ?? "Room invite"
        if let avatar = sync.avatarMXC {
            requestAvatar(for: avatar)
        }
        return OmniaInvite(
            roomID: sync.roomID,
            name: title,
            inviterName: inviterName,
            avatarMXC: sync.avatarMXC,
            isDirect: sync.isDirect
        )
    }

    private func localpart(of userID: String) -> String {
        var local = Substring(userID)
        if local.hasPrefix("@") { local = local.dropFirst() }
        if let colon = local.firstIndex(of: ":") { local = local[..<colon] }
        return String(local)
    }

    func acceptInvite(_ invite: OmniaInvite) async {
        guard let creds = credentials, processingInviteIDs.insert(invite.roomID).inserted else { return }
        defer { processingInviteIDs.remove(invite.roomID) }
        do {
            try await OmniaMatrixService.joinRoom(credentials: creds, roomID: invite.roomID)
            guard isCurrentSession(creds) else { return }
            pendingInvites.removeAll { $0.roomID == invite.roomID }
            scheduleSaveSyncCache()
        } catch {
            guard isCurrentSession(creds) else { return }
            showInviteError("Couldn't join: \(error.localizedDescription)")
        }
    }

    func declineInvite(_ invite: OmniaInvite) async {
        guard let creds = credentials, processingInviteIDs.insert(invite.roomID).inserted else { return }
        defer { processingInviteIDs.remove(invite.roomID) }
        do {
            try await OmniaMatrixService.leaveRoom(credentials: creds, roomID: invite.roomID)
            guard isCurrentSession(creds) else { return }
            pendingInvites.removeAll { $0.roomID == invite.roomID }
            scheduleSaveSyncCache()
        } catch {
            guard isCurrentSession(creds) else { return }
            showInviteError("Couldn't decline: \(error.localizedDescription)")
        }
    }

    private func showInviteError(_ message: String) {
        inviteErrorClearTask?.cancel()
        inviteError = message
        inviteErrorClearTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(5.0))
            guard let self, !Task.isCancelled else { return }
            self.inviteError = nil
        }
    }

    // MARK: Opening a chat from the closed notch

    /// Selects `roomID`'s chat and switches the notch to the omnia tab, optionally focusing the composer.
    /// Also posts `.omniaOpenNotchToChat` (userInfo: `roomID`, `focusComposer`) so the notch itself can be opened.
    func openChatInNotch(roomID: String, focusComposer: Bool = true) {
        dismissSneakPeek()
        let chatID = chats.first { $0.id == roomID || $0.memberRoomIDs.contains(roomID) }?.id ?? roomID
        selectChat(chatID)
        if focusComposer {
            requestComposerFocus(chatID: chatID)
        }
        BoringViewCoordinator.shared.currentView = .omnia
        NotificationCenter.default.post(
            name: .omniaOpenNotchToChat,
            object: nil,
            userInfo: ["roomID": chatID, "focusComposer": focusComposer]
        )
    }

    func requestComposerFocus(chatID: String) {
        composerFocusRequest = OmniaComposerFocusRequest(chatID: chatID)
    }

    func clearComposerFocusRequest(_ request: OmniaComposerFocusRequest) {
        if composerFocusRequest == request {
            composerFocusRequest = nil
        }
    }

    private func maxActivityTs(for chat: OmniaChat) -> Int64 {
        var best: Int64 = 0
        for roomID in chat.memberRoomIDs {
            if let room = rooms[roomID] {
                best = max(best, room.lastActivityTs)
            }
            if let mappedTs = accountData.roomMap[roomID]?.lastMessageAt {
                best = max(best, mappedTs)
            }
        }
        return best
    }

    func markAsRead(_ chat: OmniaChat) async {
        guard let creds = credentials else { return }
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        let chatLatestTs = maxActivityTs(for: chat)

        var targets: [(roomID: String, eventID: String?, clearLegacy: Bool)] = []
        for roomID in chat.memberRoomIDs {
            guard var room = rooms[roomID] else { continue }
            let lastEventID = room.timelineOrder.last
            targets.append((roomID, lastEventID, room.isMarkedUnreadLegacy))
            // Optimistic local clear
            room.notificationCount = 0
            room.highlightCount = 0
            room.isMarkedUnread = false
            room.isMarkedUnreadLegacy = false
            if let lastEventID {
                room.fullyReadEventID = lastEventID
                room.lastReadReceiptEventID = lastEventID
            }
            room.lastReadReceiptTs = nowMs
            rooms[roomID] = room
        }

        // Clear any returned, expired, or resurfaced reminders both locally and on the server
        var clearedReminderRoomIDs: [String] = []
        for roomID in chat.memberRoomIDs {
            guard let reminder = accountData.reminders[roomID] else { continue }
            let isResurfacedByMessage = reminder.snoozedAt.map { chatLatestTs > $0 } ?? false
            let isExpired = reminder.at <= nowMs
            if reminder.returned || isExpired || isResurfacedByMessage {
                accountData.reminders.removeValue(forKey: roomID)
                clearedReminderRoomIDs.append(roomID)
            }
        }

        rebuildChatsAndSelection()
        if !clearedReminderRoomIDs.isEmpty {
            scheduleNextSnoozeWake()
        }
        scheduleSaveSyncCache()

        for (roomID, eventID, clearLegacy) in targets {
            try? await OmniaMatrixService.markAsRead(
                credentials: creds,
                roomID: roomID,
                eventID: eventID,
                clearLegacyMarkedUnread: clearLegacy
            )
        }

        if !clearedReminderRoomIDs.isEmpty {
            // A failed read must never turn into a write: only a successful read (or M_NOT_FOUND) may be modified.
            try? await updateAccountData(type: "au.dominicrichards.omnia.reminders", credentials: creds) { root in
                guard var remindersObj = root["reminders"]?.objectValue else { return false }
                var didRemove = false
                for roomID in clearedReminderRoomIDs {
                    if remindersObj.removeValue(forKey: roomID) != nil {
                        didRemove = true
                    }
                }
                guard didRemove else { return false }
                root["reminders"] = .object(remindersObj)
                return true
            }
        }
    }

    /// Snoozes `chat` until `until`, preserving all unknown keys in `au.dominicrichards.omnia.reminders`.
    func snoozeChat(_ chat: OmniaChat, until: Date) async {
        guard let creds = credentials else { return }
        let atMs = Int64(until.timeIntervalSince1970 * 1000)
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        // Guard against slight server clock skew so existing messages never immediately unsnooze the chat.
        let snoozedAtMs = max(nowMs, maxActivityTs(for: chat))

        let previousReminder = accountData.reminders[chat.id]
        let optimistic = OmniaReminder(
            roomID: chat.id,
            at: atMs,
            name: chat.displayName,
            snoozedAt: snoozedAtMs,
            returned: false
        )

        // Optimistic update
        accountData.reminders[chat.id] = optimistic
        rebuildChatsAndSelection()
        scheduleNextSnoozeWake()

        do {
            // Only M_NOT_FOUND starts from an empty value; any other read failure aborts before writing,
            // so a transient network/server error can never wipe the user's other reminders.
            try await updateAccountData(type: "au.dominicrichards.omnia.reminders", credentials: creds) { root in
                var remindersObj = root["reminders"]?.objectValue ?? [:]
                var entry = remindersObj[chat.id]?.objectValue ?? [:]
                entry["at"] = .int(atMs)
                entry["name"] = .string(chat.displayName)
                entry["snoozed_at"] = .int(snoozedAtMs)
                entry["returned"] = .bool(false)
                remindersObj[chat.id] = .object(entry)
                root["reminders"] = .object(remindersObj)
                return true
            }
            guard isCurrentSession(creds) else { return }
            scheduleSaveSyncCache()
        } catch {
            guard isCurrentSession(creds) else { return }
            // Rollback optimistic reminder if nothing else overwrote it
            if accountData.reminders[chat.id] == optimistic {
                if let previousReminder {
                    accountData.reminders[chat.id] = previousReminder
                } else {
                    accountData.reminders.removeValue(forKey: chat.id)
                }
                rebuildChatsAndSelection()
                scheduleNextSnoozeWake()
            }
            showSendError("Couldn't save snooze: \(error.localizedDescription)")
        }
    }

    func unsnoozeChat(_ chat: OmniaChat) async {
        guard let creds = credentials else { return }
        var previousReminders: [String: OmniaReminder] = [:]
        for roomID in chat.memberRoomIDs {
            if let existing = accountData.reminders.removeValue(forKey: roomID) {
                previousReminders[roomID] = existing
            }
        }
        rebuildChatsAndSelection()
        scheduleNextSnoozeWake()

        do {
            let roomIDs = chat.memberRoomIDs
            try await updateAccountData(type: "au.dominicrichards.omnia.reminders", credentials: creds) { root in
                var remindersObj = root["reminders"]?.objectValue ?? [:]
                for roomID in roomIDs {
                    remindersObj.removeValue(forKey: roomID)
                }
                root["reminders"] = .object(remindersObj)
                return true
            }
            guard isCurrentSession(creds) else { return }
            scheduleSaveSyncCache()
        } catch {
            guard isCurrentSession(creds) else { return }
            // Rollback optimistic removal
            for (roomID, reminder) in previousReminders where accountData.reminders[roomID] == nil {
                accountData.reminders[roomID] = reminder
            }
            rebuildChatsAndSelection()
            scheduleNextSnoozeWake()
            showSendError("Couldn't clear snooze: \(error.localizedDescription)")
        }
    }

    private func scheduleNextSnoozeWake() {
        snoozeWakeTask?.cancel()
        snoozeWakeTask = nil

        let now = Date()
        let nextWake = accountData.reminders.values
            .filter { !$0.returned }
            .map { Date(timeIntervalSince1970: Double($0.at) / 1000.0) }
            .filter { $0 > now }
            .min()

        guard let nextWake else { return }
        let delay = max(1.0, nextWake.timeIntervalSince(now) + 0.5)
        // Cap single timer sleep to 6 hours; re-evaluates when it fires
        let sleepSeconds = min(delay, 6 * 3600)

        snoozeWakeTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(sleepSeconds))
            guard let self, !Task.isCancelled else { return }
            self.rebuildChatsAndSelection()
            self.scheduleNextSnoozeWake()
        }
    }

    // MARK: 2FA Verification Codes

    func copyVerificationCode(_ code: String, for chat: OmniaChat?) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(code, forType: .string)

        copiedFeedbackTask?.cancel()
        withAnimation(.smooth) {
            copiedCodeFeedback = code
        }
        copiedFeedbackTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2.0))
            guard let self, !Task.isCancelled else { return }
            withAnimation(.smooth) {
                self.copiedCodeFeedback = nil
            }
        }

        if activeSneakPeek?.verificationCode == code {
            let copiedID = activeSneakPeek?.id
            sneakPeekHideTask?.cancel()
            sneakPeekHideTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(1.0))
                guard let self, !Task.isCancelled else { return }
                if self.activeSneakPeek?.id == copiedID {
                    self.dismissSneakPeek()
                }
            }
        }

        if Defaults[.omniaMarkReadOnCopyCode], let chat {
            Task { [weak self] in
                await self?.markAsRead(chat)
            }
        }
    }

    func copyVerificationCode(_ code: String, roomID: String) {
        let chat = chats.first { $0.id == roomID || $0.memberRoomIDs.contains(roomID) }
        copyVerificationCode(code, for: chat)
    }

    // MARK: Deep-Linking to omnia Desktop App

    func openOmniaApp(roomID: String? = nil, eventID: String? = nil) {
        let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: omniaBundleID)

        if let roomID, !roomID.isEmpty {
            let idWithoutBang = roomID.hasPrefix("!") ? String(roomID.dropFirst()) : roomID
            var uri = "matrix:roomid/\(idWithoutBang)"
            if let eventID, !eventID.isEmpty {
                let evWithoutDollar = eventID.hasPrefix("$") ? String(eventID.dropFirst()) : eventID
                uri += "/e/\(evWithoutDollar)"
            }
            if let deepLink = URL(string: uri) {
                if let appURL {
                    let config = NSWorkspace.OpenConfiguration()
                    config.activates = true
                    NSWorkspace.shared.open(
                        [deepLink],
                        withApplicationAt: appURL,
                        configuration: config,
                        completionHandler: nil
                    )
                } else {
                    NSWorkspace.shared.open(deepLink)
                }
                return
            }
        }

        if let appURL {
            let config = NSWorkspace.OpenConfiguration()
            config.activates = true
            NSWorkspace.shared.openApplication(
                at: appURL,
                configuration: config,
                completionHandler: nil
            )
        }
    }

    // MARK: Composing & Key Window Management (Phase 2)

    func beginComposing() {
        guard !isComposing else {
            NotificationCenter.default.post(
                name: .omniaKeyInputChanged,
                object: nil,
                userInfo: ["enabled": true, "makeKey": true]
            )
            return
        }
        isComposing = true
        NotificationCenter.default.post(
            name: .omniaKeyInputChanged,
            object: nil,
            userInfo: ["enabled": true, "makeKey": true]
        )
        installClickOutsideMonitor()
    }

    /// An omnia text field (composer, chat search) took focus. Fields can hand focus to each other
    /// without the notch ever seeing a gap in `isComposing`.
    func textFieldDidFocus(_ owner: String) {
        focusedFieldOwners.insert(owner)
        beginComposing()
    }

    func textFieldDidBlur(_ owner: String) {
        focusedFieldOwners.remove(owner)
        if focusedFieldOwners.isEmpty {
            endComposing()
        }
    }

    func endComposing() {
        focusedFieldOwners.removeAll()
        removeClickOutsideMonitor()
        if isComposing {
            isComposing = false
        }
        NotificationCenter.default.post(
            name: .omniaKeyInputChanged,
            object: nil,
            userInfo: ["enabled": false, "resignKey": true]
        )
    }

    func notifyTyping(in chat: OmniaChat, typing: Bool) {
        guard let creds = credentials, !chat.isEncryptedRoom else { return }
        let roomID = chat.effectiveSendRoomID

        if typing {
            let now = Date()
            let shouldSend = lastTypingSentAt[roomID].map { now.timeIntervalSince($0) >= 10.0 } ?? true
            if shouldSend {
                lastTypingSentAt[roomID] = now
                Task {
                    await OmniaMatrixService.setTyping(credentials: creds, roomID: roomID, typing: true, timeoutMs: 15000)
                }
            }
            typingStopTasks[roomID]?.cancel()
            typingStopTasks[roomID] = Task { [weak self] in
                try? await Task.sleep(for: .seconds(5.0))
                guard let self, !Task.isCancelled else { return }
                self.stopTypingIfNeeded(inRoomID: roomID)
            }
        } else {
            stopTypingIfNeeded(inRoomID: roomID)
        }
    }

    func stopTypingIfNeeded(inRoomID roomID: String) {
        typingStopTasks.removeValue(forKey: roomID)?.cancel()
        guard lastTypingSentAt.removeValue(forKey: roomID) != nil,
              let creds = credentials else { return }
        Task {
            await OmniaMatrixService.setTyping(credentials: creds, roomID: roomID, typing: false)
        }
    }

    private func installClickOutsideMonitor() {
        removeClickOutsideMonitor()
        globalClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isComposing else { return }
                let mouseLocation = NSEvent.mouseLocation
                let isInsideNotchWindow = NSApp.windows.contains { window in
                    (window is BoringNotchSkyLightWindow || window is BoringNotchWindow)
                        && window.isVisible
                        && window.frame.contains(mouseLocation)
                }
                if !isInsideNotchWindow {
                    self.endComposing()
                    NotificationCenter.default.post(name: .omniaDidClickOutside, object: nil)
                }
            }
        }
    }

    private func removeClickOutsideMonitor() {
        if let monitor = globalClickMonitor {
            NSEvent.removeMonitor(monitor)
            globalClickMonitor = nil
        }
    }

    // MARK: Avatar & Media Thumbnail Cache (off-main-thread disk I/O and image decoding)

    /// Called when a chat row appears: loads its avatar (every chat, not just the first screenful).
    func loadAvatarIfNeeded(for chat: OmniaChat) {
        requestAvatar(for: chat.avatarMXC)
    }

    func loadAvatarIfNeeded(for invite: OmniaInvite) {
        requestAvatar(for: invite.avatarMXC)
    }

    private func isNegativelyCached(_ mxcURL: String) -> Bool {
        guard let until = failedMXCUntil[mxcURL] else { return false }
        if until > Date() { return true }
        failedMXCUntil.removeValue(forKey: mxcURL)
        return false
    }

    private func markLoadFailed(_ mxcURL: String) {
        if failedMXCUntil.count > 500 {
            let now = Date()
            failedMXCUntil = failedMXCUntil.filter { $0.value > now }
        }
        failedMXCUntil[mxcURL] = Date().addingTimeInterval(failedMXCTTL)
    }

    func requestAvatar(for mxcURL: String?) {
        guard let mxcURL, mxcURL.hasPrefix("mxc://"), let creds = credentials else { return }
        if avatarImages[mxcURL] != nil {
            avatarLRU.touch(mxcURL)
            return
        }
        guard !inFlightAvatars.contains(mxcURL), !isNegativelyCached(mxcURL) else { return }

        inFlightAvatars.insert(mxcURL)

        Task { [weak self] in
            guard let self else { return }
            defer { self.inFlightAvatars.remove(mxcURL) }

            // Disk read and image decode both happen off the main actor.
            let cached = await Task.detached(priority: .utility) { () -> OmniaDecodedImage? in
                guard let data = Self.loadCachedThumbnailDataFromDisk(
                    mxcURL: mxcURL,
                    subfolder: Self.avatarCacheFolder
                ) else { return nil }
                return Self.decodeImage(data, maxPixelSize: 128).map { OmniaDecodedImage(image: $0) }
            }.value

            guard self.isCurrentSession(creds) else { return }
            if let cached {
                self.storeAvatarInMemory(cached.image, for: mxcURL)
                return
            }

            guard let data = await OmniaMatrixService.fetchThumbnailData(
                credentials: creds,
                mxcURL: mxcURL,
                width: 64,
                height: 64,
                method: "crop"
            ) else {
                if self.isCurrentSession(creds) { self.markLoadFailed(mxcURL) }
                return
            }

            let decoded = await Task.detached(priority: .utility) { () -> OmniaDecodedImage? in
                Self.decodeImage(data, maxPixelSize: 128).map { OmniaDecodedImage(image: $0) }
            }.value

            guard self.isCurrentSession(creds) else { return }
            guard let decoded else {
                self.markLoadFailed(mxcURL)
                return
            }

            Task.detached(priority: .utility) {
                Self.saveThumbnailDataToDisk(data: data, mxcURL: mxcURL, subfolder: Self.avatarCacheFolder)
            }
            self.noteDiskWrite()
            self.storeAvatarInMemory(decoded.image, for: mxcURL)
        }
    }

    func requestMediaThumbnail(for mxcURL: String?) {
        guard let mxcURL, mxcURL.hasPrefix("mxc://"), let creds = credentials else { return }
        if mediaImages[mxcURL] != nil {
            mediaLRU.touch(mxcURL)
            return
        }
        guard !inFlightMedia.contains(mxcURL), !isNegativelyCached(mxcURL) else { return }

        inFlightMedia.insert(mxcURL)

        Task { [weak self] in
            guard let self else { return }
            defer { self.inFlightMedia.remove(mxcURL) }

            let cached = await Task.detached(priority: .utility) { () -> OmniaDecodedImage? in
                guard let data = Self.loadCachedThumbnailDataFromDisk(
                    mxcURL: mxcURL,
                    subfolder: Self.mediaCacheFolder
                ) else { return nil }
                return Self.decodeImage(data, maxPixelSize: 560).map { OmniaDecodedImage(image: $0) }
            }.value

            guard self.isCurrentSession(creds) else { return }
            if let cached {
                self.storeMediaInMemory(cached.image, for: mxcURL)
                return
            }

            guard let data = await OmniaMatrixService.fetchThumbnailData(
                credentials: creds,
                mxcURL: mxcURL,
                width: 260,
                height: 160,
                method: "scale"
            ) else {
                if self.isCurrentSession(creds) { self.markLoadFailed(mxcURL) }
                return
            }

            let decoded = await Task.detached(priority: .utility) { () -> OmniaDecodedImage? in
                Self.decodeImage(data, maxPixelSize: 560).map { OmniaDecodedImage(image: $0) }
            }.value

            guard self.isCurrentSession(creds) else { return }
            guard let decoded else {
                self.markLoadFailed(mxcURL)
                return
            }

            Task.detached(priority: .utility) {
                Self.saveThumbnailDataToDisk(data: data, mxcURL: mxcURL, subfolder: Self.mediaCacheFolder)
            }
            self.noteDiskWrite()
            self.storeMediaInMemory(decoded.image, for: mxcURL)
        }
    }

    /// Evicts the least recently used images once the cap is reached.
    private func storeAvatarInMemory(_ image: NSImage, for mxcURL: String) {
        while avatarImages.count >= maxCachedAvatars, let victim = avatarLRU.leastRecentlyUsed() {
            avatarImages.removeValue(forKey: victim)
            avatarLRU.remove(victim)
        }
        avatarLRU.touch(mxcURL)
        avatarImages[mxcURL] = image
    }

    private func storeMediaInMemory(_ image: NSImage, for mxcURL: String) {
        while mediaImages.count >= maxCachedMedia, let victim = mediaLRU.leastRecentlyUsed() {
            mediaImages.removeValue(forKey: victim)
            mediaLRU.remove(victim)
        }
        mediaLRU.touch(mxcURL)
        mediaImages[mxcURL] = image
    }

    // MARK: Full media (lightbox, playback, open)

    /// Downloads the full media file (once; later calls reuse the cached copy) and returns its local URL.
    func downloadMediaFile(mxc: String, fileName: String?) async -> URL? {
        guard mxc.hasPrefix("mxc://"), let creds = credentials,
              let destination = Self.mediaFileDiskURL(for: mxc, fileName: fileName) else { return nil }
        if let running = inFlightDownloads[mxc] {
            return await running.value
        }

        let task = Task<URL?, Never> { [weak self] in
            let exists = await Task.detached(priority: .utility) { () -> Bool in
                guard FileManager.default.fileExists(atPath: destination.path) else { return false }
                // Refresh the modification date so pruning evicts the least recently used files first.
                try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: destination.path)
                return true
            }.value
            if exists { return destination }

            let downloaded = await OmniaMatrixService.downloadMediaFile(
                credentials: creds,
                mxcURL: mxc,
                destination: destination
            )
            guard downloaded, let self, self.isCurrentSession(creds) else { return nil }
            self.noteDiskWrite()
            return destination
        }
        inFlightDownloads[mxc] = task
        let result = await task.value
        inFlightDownloads.removeValue(forKey: mxc)
        return result
    }

    /// The full-size image for the lightbox (downloaded, then decoded off the main actor).
    func loadFullImage(mxc: String, fileName: String?) async -> NSImage? {
        guard let url = await downloadMediaFile(mxc: mxc, fileName: fileName) else { return nil }
        let decoded = await Task.detached(priority: .userInitiated) { () -> OmniaDecodedImage? in
            guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
            return Self.decodeImage(data, maxPixelSize: 2400).map { OmniaDecodedImage(image: $0) }
        }.value
        return decoded?.image
    }

    /// Downloads a media file and opens it in the default app (video, audio, documents...).
    func openMediaExternally(mxc: String, fileName: String?) async {
        guard let url = await downloadMediaFile(mxc: mxc, fileName: fileName) else {
            showSendError("Couldn't download the file")
            return
        }
        NSWorkspace.shared.open(url)
    }

    // MARK: Disk cache helpers

    private func noteDiskWrite() {
        diskWritesSincePrune += 1
        guard diskWritesSincePrune >= 40 else { return }
        diskWritesSincePrune = 0
        Task.detached(priority: .background) {
            Self.pruneDiskCaches()
        }
    }

    /// Decodes (and downsamples) image data. Pixel decoding happens here, not lazily on the main thread at draw time.
    private nonisolated static func decodeImage(_ data: Data, maxPixelSize: Int) -> NSImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return nil
        }
        return NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
    }

    private nonisolated static func cacheRootURL() -> URL? {
        _ = legacyCacheMigration
        return FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("com.orvoss.orvios", isDirectory: true)
    }

    /// Moves a cache left by an older build (`Caches/com.theboredteam.boringNotch`) to the new
    /// location once per launch, only when the new folder doesn't exist yet. The cache is
    /// rebuildable, so a failed move is harmless.
    private nonisolated static let legacyCacheMigration: Void = {
        let fm = FileManager.default
        guard let caches = fm.urls(for: .cachesDirectory, in: .userDomainMask).first else { return }
        let legacy = caches.appendingPathComponent("com.theboredteam.boringNotch", isDirectory: true)
        let current = caches.appendingPathComponent("com.orvoss.orvios", isDirectory: true)
        guard fm.fileExists(atPath: legacy.path), !fm.fileExists(atPath: current.path) else { return }
        do {
            try fm.moveItem(at: legacy, to: current)
            OrviosLog.persistence.info("Migrated omnia cache to Caches/com.orvoss.orvios")
        } catch {
            OrviosLog.persistence.error("omnia cache migration failed: \(error.localizedDescription, privacy: .public)")
        }
    }()

    private nonisolated static func stableHash(_ string: String) -> String {
        // Stable FNV-1a 64-bit filename hash
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in string.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x100000001b3
        }
        return String(format: "%016llx", hash)
    }

    private nonisolated static func thumbnailDiskURL(for mxcURL: String, subfolder: String, createDir: Bool) -> URL? {
        guard let root = cacheRootURL() else { return nil }
        let dir = root.appendingPathComponent(subfolder, isDirectory: true)
        if createDir {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir.appendingPathComponent(stableHash(mxcURL) + ".img")
    }

    /// `omnia-files/<hash>.<ext>`: the extension (from the file name) lets the default app open it.
    private nonisolated static func mediaFileDiskURL(for mxcURL: String, fileName: String?) -> URL? {
        guard let root = cacheRootURL() else { return nil }
        let dir = root.appendingPathComponent(filesCacheFolder, isDirectory: true)
        var ext = "bin"
        if let fileName {
            let candidate = (fileName as NSString).pathExtension.lowercased()
            if !candidate.isEmpty, candidate.count <= 8, candidate.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) {
                ext = candidate
            }
        }
        return dir.appendingPathComponent(stableHash(mxcURL) + "." + ext)
    }

    private nonisolated static func loadCachedThumbnailDataFromDisk(mxcURL: String, subfolder: String) -> Data? {
        guard let url = thumbnailDiskURL(for: mxcURL, subfolder: subfolder, createDir: false) else { return nil }
        return try? Data(contentsOf: url)
    }

    private nonisolated static func saveThumbnailDataToDisk(data: Data, mxcURL: String, subfolder: String) {
        guard let url = thumbnailDiskURL(for: mxcURL, subfolder: subfolder, createDir: true) else { return }
        try? data.write(to: url, options: .atomic)
    }

    /// Deletes the oldest cached files until each cache folder is within its size budget.
    private nonisolated static func pruneDiskCaches() {
        guard let root = cacheRootURL() else { return }
        for budget in diskCacheBudgets {
            pruneDirectory(root.appendingPathComponent(budget.folder, isDirectory: true), maxBytes: budget.maxBytes)
        }
    }

    private nonisolated static func pruneDirectory(_ directory: URL, maxBytes: Int64) {
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else { return }

        var entries: [(url: URL, date: Date, size: Int64)] = []
        var total: Int64 = 0
        for url in urls {
            let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
            let size = Int64(values?.fileSize ?? 0)
            entries.append((url, values?.contentModificationDate ?? Date.distantPast, size))
            total += size
        }
        guard total > maxBytes else { return }

        entries.sort { $0.date < $1.date }
        for entry in entries {
            if total <= maxBytes { break }
            if (try? fm.removeItem(at: entry.url)) != nil {
                total -= entry.size
            }
        }
    }

    /// Removes every cached avatar, thumbnail, downloaded file and pasted-image temp file (sign-out).
    private nonisolated static func purgeDiskCaches() {
        let fm = FileManager.default
        if let root = cacheRootURL() {
            for folder in [avatarCacheFolder, mediaCacheFolder, filesCacheFolder] {
                try? fm.removeItem(at: root.appendingPathComponent(folder, isDirectory: true))
            }
        }
        let tempDir = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        if let files = try? fm.contentsOfDirectory(at: tempDir, includingPropertiesForKeys: nil) {
            for file in files where file.lastPathComponent.hasPrefix("omnia-paste-") {
                try? fm.removeItem(at: file)
            }
        }
    }

    // MARK: Error Feedback

    private func showSendError(_ message: String) {
        sendErrorClearTask?.cancel()
        sendError = message
        sendErrorClearTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(4.0))
            guard let self, !Task.isCancelled else { return }
            self.sendError = nil
        }
    }

    private func nonBlank(_ value: String?) -> String? {
        guard let value, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return value
    }
}
