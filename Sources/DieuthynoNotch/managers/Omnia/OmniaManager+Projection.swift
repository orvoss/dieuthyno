//
//  OmniaManager+Projection.swift
//  boringNotch
//
//  View-model projection: computed helpers, chat list filtering, building chats and
//  messages from room state, unread/mention calculations and active message windows.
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

    // MARK: Building Chats & Messages

    func rebuildChatsAndSelection() {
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
    func patchChats(forRoomIDs roomIDs: Set<String>) {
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

    func isRoomEligible(_ room: RoomState, myUserID: String, nowMs: Int64) -> Bool {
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

    func resolveNetwork(for room: RoomState, myUserID: String) -> OmniaNetwork? {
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

    func resolveDisplayName(for states: [RoomState], myUserID: String) -> String {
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

    func resolveAvatarMXC(for states: [RoomState], myUserID: String) -> String? {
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

    func isRoomMuted(_ room: RoomState, myUserID: String, nowMs: Int64) -> Bool {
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
    func cachedVerificationCode(for message: OmniaMessage) -> String? {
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

    func makeMessage(from event: MatrixRawEvent, in room: RoomState, myUserID: String) -> OmniaMessage {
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
        let replyEventID = Self.repliedEventID(of: event)
        // Only a reply carries the quoted fallback; in any other message a leading "> " was typed.
        let stripped = replyEventID == nil
            ? (body: rawBody, quotedFallback: nil)
            : Self.stripMatrixReplyFallback(rawBody)
        let cleanBody = stripped.body

        // Reply-to resolution
        var replyBody: String? = stripped.quotedFallback
        var replySender: String? = nil
        if let replyID = replyEventID,
           let target = room.eventsByID[replyID] {
            let targetBody = verifiedEditBody(for: target, eventID: replyID, in: room)
                ?? (target.content["body"]?.stringValue ?? "")
            replyBody = Self.repliedEventID(of: target) == nil
                ? targetBody
                : Self.stripMatrixReplyFallback(targetBody).body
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

    func makeMessage(from echo: LocalEcho, myUserID: String) -> OmniaMessage {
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
        var myEvents: [String: String] = [:]

        for (reactionEventID, record) in map {
            counts[record.emoji, default: 0] += 1
            if record.sender == myUserID {
                myEvents[record.emoji] = reactionEventID
            }
        }

        // Sorted so the chips keep their places; dictionary order changes between launches.
        return counts.keys.sorted().map { emoji in
            OmniaReactionSummary(
                emoji: emoji,
                count: counts[emoji] ?? 1,
                includesMe: myEvents[emoji] != nil,
                myEventID: myEvents[emoji]
            )
        }
    }

    private static func repliedEventID(of event: MatrixRawEvent) -> String? {
        event.content["m.relates_to"]?["m.in_reply_to"]?["event_id"]?.stringValue
    }

    /// Strips legacy Matrix rich-reply `> <@user> quote\n\nactual body` fallback lines.
    private static func stripMatrixReplyFallback(_ body: String) -> (body: String, quotedFallback: String?) {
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

    func rebuildActiveMessages() {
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
}
