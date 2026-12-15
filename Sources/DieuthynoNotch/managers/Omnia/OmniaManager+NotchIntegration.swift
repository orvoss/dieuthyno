//
//  OmniaManager+NotchIntegration.swift
//  boringNotch
//
//  Closed-notch integration: sneak peeks, opening chats from the notch, read/snooze,
//  2FA code copying, omnia app deep-links, composing and key-window management.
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
    // MARK: Sneak Peek Handling (Phase 3)

    func handleNewIncomingMessages(_ incoming: [(roomID: String, event: MatrixRawEvent)]) {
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

    func scheduleNextSnoozeWake() {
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
}
