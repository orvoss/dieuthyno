//
//  OmniaManager+SyncEngine.swift
//  boringNotch
//
//  Matrix /sync loop, network path monitoring, reconnect/backoff, sync response and
//  to-device handling, and history backfill/pagination.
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

extension OmniaManager {
    func startNetworkMonitor() {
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

    func stopNetworkMonitor() {
        pathMonitor?.cancel()
        pathMonitor = nil
        lastNetworkPathSignature = nil
    }

    func scheduleReconnectAfterSystemEvent(delaySeconds: Double) {
        guard Defaults[.enableOmnia], credentials != nil else { return }
        reconnectDebounceTask?.cancel()
        reconnectDebounceTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delaySeconds))
            guard let self, !Task.isCancelled else { return }
            guard Defaults[.enableOmnia], self.credentials != nil else { return }
            self.reconnect()
        }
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

    func startSyncLoop() {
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

    func stopSyncLoop() {
        syncGeneration &+= 1
        syncTask?.cancel()
        syncTask = nil
        isSyncing = false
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
    func effectiveUnreadCounts(for room: RoomState, myUserID: String) -> (unread: Int, highlight: Int) {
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
        room.sortAndTrimTimeline()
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
                } else if !alreadyKnown,
                          let idx = room.localEchoes.firstIndex(where: { $0.mayBeConfirmed(by: event) }) {
                    room.localEchoes.remove(at: idx)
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

    // MARK: Chat Selection & History Backfill

    func selectChat(_ chatID: String?) {
        if selectedChatID != chatID {
            // The composer of the previous chat goes away with its view: never leave `isComposing` stuck.
            if isComposing { endComposing() }
            activeMessageWindow = Self.defaultMessageWindow
            // History loaded for the previous chat can be dropped again.
            for roomID in selectedChat?.memberRoomIDs ?? [] {
                rooms[roomID]?.timelineLimit = Self.maxCachedEventsPerRoom
            }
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
            // If another limited sync opened a newer gap meanwhile, keep its token and flag and fill that next.
            if room.prevBatch == token {
                room.prevBatch = page.end
                if page.end == nil { room.hasReachedStart = true }
                if reachedKnownEvent || page.end == nil || page.events.isEmpty {
                    room.needsBackfill = false
                }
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
            // Without a token (restored from the cache, or trimmed) the first page is the newest one, so pages
            // can hold only events we already have. Keep going until something new turns up.
            for pageIndex in 0..<Self.maxEarlierPagesPerLoad {
                guard let room = rooms[roomID], !room.hasReachedStart,
                      room.prevBatch != nil || !room.timelineOrder.isEmpty else { break }
                let token = room.prevBatch
                guard let page = try? await OmniaMatrixService.fetchMessagesPage(
                    credentials: creds,
                    roomID: roomID,
                    from: token,
                    limit: token == nil || pageIndex > 0 ? 100 : Self.messageWindowStep
                ) else {
                    showSendError("Couldn't load earlier messages")
                    break
                }
                guard isCurrentSession(creds), var updated = rooms[roomID] else { return }
                // A limited sync may have set a newer token meanwhile; that one must survive.
                if updated.prevBatch == token {
                    updated.prevBatch = page.end
                    if page.end == nil { updated.hasReachedStart = true }
                }
                let knownCount = updated.timelineOrder.count
                // Leave room for new messages too, so they don't push the loaded ones out.
                updated.timelineLimit = max(updated.timelineLimit, knownCount + page.events.count + 100)
                applyHistoryPage(page, to: &updated, myUserID: creds.userID)
                rooms[roomID] = updated
                fetchedAny = true
                if updated.timelineOrder.count > knownCount { break }
            }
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
}
