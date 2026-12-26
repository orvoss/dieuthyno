//
//  OmniaManager.swift
//  boringNotch
//
//  Core of the omnia integration: published state, nested types, init and the
//  sign-in/sign-out lifecycle. Behaviour is split across `Omnia/OmniaManager+*.swift`:
//  SyncEngine, DiskCache, Mutations, Projection and NotchIntegration.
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
import DieuthynoCore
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

// MARK: - Manager

@MainActor
final class OmniaManager: ObservableObject {
    static let shared = OmniaManager()

    // MARK: Published State

    /// A tiny `ObservableObject` for `ContentView`'s closed-notch decisions, so it need not observe the whole manager.
    let closedNotchState = OmniaClosedNotchState()

    @Published var isSignedIn: Bool = false { didSet { syncClosedNotchState() } }
    @Published private(set) var signedInUserID: String? = nil
    @Published var homeserverURL: String = Defaults[.omniaHomeserverURL]
    @Published var isSyncing: Bool = false
    @Published var hasCompletedInitialSync: Bool = false { didSet { syncClosedNotchState() } }
    @Published var connectionError: String? = nil { didSet { syncClosedNotchState() } }

    @Published var chats: [OmniaChat] = []
    @Published var selectedChatID: String? = nil
    @Published var activeMessages: [OmniaMessage] = []
    /// Rooms whose history is being fetched right now (per room, so one slow room never blocks another).
    @Published var loadingMessageRoomIDs: Set<String> = []
    @Published var isLoadingEarlierMessages: Bool = false
    /// Whether the selected chat has older messages to show (cached or on the server).
    @Published var canLoadEarlierMessages: Bool = false

    @Published var totalUnreadCount: Int = 0 { didSet { syncClosedNotchState() } }
    @Published var unreadChatCount: Int = 0
    @Published var accountData: OmniaAccountDataState = OmniaAccountDataState() {
        didSet { syncClosedNotchState() }
    }

    @Published var activeCallAlert: OmniaCallAlert? = nil { didSet { syncClosedNotchState() } }
    @Published var activeSneakPeek: OmniaSneakPeekItem? = nil { didSet { syncClosedNotchState() } }
    @Published var avatarImages: [String: NSImage] = [:] { didSet { syncClosedNotchState() } }
    @Published var mediaImages: [String: NSImage] = [:]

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
    @Published var sendingRoomIDs: Set<String> = []
    @Published var sendError: String? = nil
    @Published var copiedCodeFeedback: String? = nil { didSet { syncClosedNotchState() } }

    /// Pending room invitations (`rooms.invite`).
    @Published var pendingInvites: [OmniaInvite] = []
    @Published var processingInviteIDs: Set<String> = []
    @Published var inviteError: String? = nil
    /// Per chat ID: the message being replied to / edited (shown above the composer).
    @Published var replyTargets: [String: OmniaMessage] = [:]
    @Published var editTargets: [String: OmniaMessage] = [:]
    /// Upload progress (0...1) by local echo transaction ID (`"local_<txnID>"` is the message ID).
    @Published var uploadProgress: [String: Double] = [:]
    @Published var composerFocusRequest: OmniaComposerFocusRequest? = nil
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

    enum LocalEchoState: Equatable {
        case sending
        case failed(String)
    }

    struct LocalEcho {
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

        /// Whether `event`, which carries none of our IDs, can be the server's copy of this unconfirmed echo.
        /// An older message with the same text is a different message; a minute allows for clock differences.
        func mayBeConfirmed(by event: MatrixRawEvent) -> Bool {
            guard assignedEventID == nil, body == event.content["body"]?.stringValue ?? "" else { return false }
            return Double(event.originServerTs ?? 0) / 1000 >= timestamp.timeIntervalSince1970 - 60
        }
    }

    struct RoomState {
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

        /// Events kept in memory. Grows while the user pages back, so loaded history isn't dropped again.
        var timelineLimit: Int = OmniaManager.maxCachedEventsPerRoom

        /// Sorts `timelineOrder` and drops the oldest events over `timelineLimit`.
        mutating func sortAndTrimTimeline() {
            timelineOrder = timelineOrder.sorted {
                (eventsByID[$0]?.originServerTs ?? 0) < (eventsByID[$1]?.originServerTs ?? 0)
            }
            let overflow = timelineOrder.count - timelineLimit
            guard overflow > 0 else { return }
            for droppedID in timelineOrder.prefix(overflow) {
                eventsByID.removeValue(forKey: droppedID)
            }
            timelineOrder.removeFirst(overflow)
            // The token points before the events just dropped, so paging back from it would skip them.
            // Restart from the newest page instead. During a gap fill the token belongs to the gap.
            if !needsBackfill {
                prevBatch = nil
                hasReachedStart = false
            }
        }

        /// Members that are currently in the room. Left, kicked and banned users stay in `members`
        /// only so older messages keep their sender's display name.
        var activeMemberIDs: [String] {
            members.compactMap { $0.value.membership == "join" ? $0.key : nil }.sorted()
        }
    }

    // MARK: Private Properties

    var credentials: OmniaCredentials?
    var syncTask: Task<Void, Never>?
    /// Bumped whenever a sync loop starts or is stopped, so an exiting loop never clears its successor's task.
    var syncGeneration: UInt64 = 0
    var nextBatch: String?
    var syncFilterID: String?
    var hasSyncedWithServerSinceLaunch: Bool = false

    var rooms: [String: RoomState] = [:]
    /// The running read-modify-write per account data type; see `updateAccountData`.
    var accountDataUpdates: [String: Task<Void, Never>] = [:]
    var directRoomIDs: Set<String> = []
    var inFlightAvatars: Set<String> = []
    var inFlightMedia: Set<String> = []
    var inFlightDownloads: [String: Task<URL?, Never>] = [:]
    let maxCachedAvatars = 150
    let maxCachedMedia = 60
    var avatarLRU = OmniaLRUTracker()
    var mediaLRU = OmniaLRUTracker()
    /// MXC URLs that failed to load, retried only after `failedMXCTTL` (stops retry storms).
    var failedMXCUntil: [String: Date] = [:]
    let failedMXCTTL: TimeInterval = 300
    var diskWritesSincePrune = 0

    static let defaultMessageWindow = 30
    static let messageWindowStep = 30
    /// Pages fetched per "Load earlier messages" while they only contain events we already have.
    static let maxEarlierPagesPerLoad = 10
    /// How many messages of the selected chat are shown (grows with "Load earlier messages").
    var activeMessageWindow = OmniaManager.defaultMessageWindow
    var hasMoreLocalMessages = false
    var gapBackfillRoomIDs: Set<String> = []
    var deliveringTxnIDs: Set<String> = []
    var uploadTasks: [String: Task<String, Error>] = [:]
    var cancelledLocalReactionIDs: Set<String> = []
    var sendRoomOverrides: [String: String] = [:]
    var editReturnDrafts: [String: String] = [:]
    var verificationCodeCache: [String: (body: String, code: String?)] = [:]
    var echoMaintenanceTask: Task<Void, Never>?
    var inviteErrorClearTask: Task<Void, Never>?
    private var resignKeyCheckTask: Task<Void, Never>?
    var focusedFieldOwners: Set<String> = []

    var sendingCountsByRoom: [String: Int] = [:]
    var lastTypingSentAt: [String: Date] = [:]
    var typingStopTasks: [String: Task<Void, Never>] = [:]

    var sneakPeekHideTask: Task<Void, Never>?
    var isSneakPeekHovered: Bool = false
    var callAlertExpireTask: Task<Void, Never>?
    var copiedFeedbackTask: Task<Void, Never>?
    var sendErrorClearTask: Task<Void, Never>?
    var snoozeWakeTask: Task<Void, Never>?
    var saveCacheTask: Task<Void, Never>?
    var reconnectDebounceTask: Task<Void, Never>?

    var pathMonitor: NWPathMonitor?
    let pathMonitorQueue = DispatchQueue(label: "com.orvoss.dieuthyno.omnia.network")
    var lastNetworkPathSignature: String?

    var globalClickMonitor: Any?
    private var cancellables: Set<AnyCancellable> = []

    let omniaBundleID = "au.dominicrichards.omnia"
    /// Kept in memory per room (older ones are dropped; "Load earlier messages" can fetch them again).
    nonisolated static let maxCachedEventsPerRoom = 400
    static let maxPersistedEventsPerRoom = 10
    static let maxMembersPerRoom = 300
    static let maxTrackedReactionTargets = 400
    static let maxRedactedIDsPerRoom = 800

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

    func isCurrentSession(_ creds: OmniaCredentials) -> Bool {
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
        saveCacheTask = nil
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
}
