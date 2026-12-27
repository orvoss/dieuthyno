//
//  OmniaManager+Mutations.swift
//  boringNotch
//
//  Sending, editing and deleting messages, reactions, chat actions (mute, pin, archive,
//  unread), invitations, local echoes and their reconciliation, and send error feedback.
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

    func scheduleEchoMaintenanceIfNeeded() {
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
    /// Updates of the same type run one at a time: overlapping ones would overwrite each other's changes.
    func updateAccountData(
        type: String,
        credentials creds: OmniaCredentials,
        mutate: (inout [String: SendableJSONValue]) -> Bool
    ) async throws {
        while let running = accountDataUpdates[type] {
            await running.value
        }
        let (finished, signal) = AsyncStream<Void>.makeStream()
        accountDataUpdates[type] = Task { for await _ in finished {} }
        defer {
            accountDataUpdates[type] = nil
            signal.finish()
        }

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

    func applyInvites(_ incoming: [MatrixInviteSync], resolvedRoomIDs: Set<String>) -> Bool {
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

    // MARK: Error Feedback

    func showSendError(_ message: String) {
        sendErrorClearTask?.cancel()
        sendError = message
        sendErrorClearTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(4.0))
            guard let self, !Task.isCancelled else { return }
            self.sendError = nil
        }
    }

    func nonBlank(_ value: String?) -> String? {
        guard let value, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return value
    }
}
