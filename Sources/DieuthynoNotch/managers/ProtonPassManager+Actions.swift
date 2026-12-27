//
//  ProtonPassManager+Actions.swift
//  boringNotch
//
//  Copy, concealed clipboard, keep-open timer, fallback TOTP and write actions (create / edit / pin / trash).
//

import AppKit
import Combine
import Defaults
import Foundation
import DieuthynoCore
import SwiftUI

extension ProtonPassManager {
    // MARK: - Copy, Concealed Clipboard & Keep-Open

    func copyField(_ field: ProtonPassCopyField, for item: ProtonPassItem, viaShortcut: Bool = false) {
        if field.isConcealed {
            gateSecretAccess(reason: "Copy a secret from Proton Pass") { [weak self] in
                self?.copyFieldUnchecked(field, for: item, viaShortcut: viaShortcut)
            }
        } else {
            copyFieldUnchecked(field, for: item, viaShortcut: viaShortcut)
        }
    }

    func copyFieldUnchecked(_ field: ProtonPassCopyField, for item: ProtonPassItem, viaShortcut: Bool) {
        let valueToCopy: String
        switch field.kind {
        case .totp:
            if let params = field.totpParameters {
                valueToCopy = TOTPGenerator.generate(parameters: params).code
            } else if let generated = TOTPGenerator.generate(uriOrSecret: field.value) {
                valueToCopy = generated.code
            } else if let fallback = fallbackTOTP(for: item.id, fieldId: field.id) {
                valueToCopy = fallback.code
            } else {
                // Fetch the code from the CLI and copy once it arrives.
                copyTOTPViaCLI(field: field, item: item, viaShortcut: viaShortcut)
                return
            }
        case .cardNumber:
            valueToCopy = field.value.filter { !$0.isWhitespace }
        default:
            valueToCopy = field.value
        }

        performCopy(value: valueToCopy, fieldId: field.id, concealed: field.isConcealed, item: item, viaShortcut: viaShortcut)
    }

    func copyShortcutIndex(_ index: Int) {
        guard let item = selectedItem, let detail = selectedDetail else { return }
        if let field = detail.copyableFields.first(where: { $0.shortcutIndex == index }) {
            copyField(field, for: item, viaShortcut: true)
        }
    }

    func copyPrimaryAction() {
        guard let item = selectedItem, let detail = selectedDetail else { return }
        // Prefer password for logins, card number for cards, otherwise first copyable field
        if let preferred = detail.copyableFields.first(where: { $0.id == "password" || $0.id == "cardNumber" || $0.id == "aliasAddress" || $0.id == "wifiPassword" })
            ?? detail.copyableFields.first
        {
            copyField(preferred, for: item)
        }
    }

    /// Copies a freshly generated password / passphrase (concealed, this Mac only, auto-cleared).
    func copyGeneratedSecret(_ value: String) {
        guard !value.isEmpty else { return }
        let changeCount = writeToPasteboard(value, concealed: true)
        lastCopiedChangeCount = changeCount
        scheduleClipboardClear(changeCount: changeCount)
        if Defaults[.enableHaptics] {
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .default)
        }
    }

    func copyTOTPViaCLI(field: ProtonPassCopyField, item: ProtonPassItem, viaShortcut: Bool) {
        guard let cliPath = detectedCLIPath else { return }

        totpCopyTask?.cancel()
        totpCopyGeneration &+= 1
        let generation = totpCopyGeneration
        let epoch = sessionEpoch

        totpCopyTask = Task { [weak self] in
            guard let self else { return }
            let result: Result<[String: String], Error>
            do {
                result = .success(
                    try await self.cli.fetchTOTPCodes(cliPath: cliPath, shareId: item.shareId, itemId: item.itemId)
                )
            } catch {
                result = .failure(error)
            }
            // Only write to the clipboard if nothing changed while the CLI was working.
            guard !Task.isCancelled,
                  generation == self.totpCopyGeneration,
                  epoch == self.sessionEpoch,
                  self.currentSelectionID == item.id else { return }
            self.totpCopyTask = nil
            switch result {
            case .success(let codes):
                self.storeFallbackTOTPCodes(codes, item: item, extraField: field)
                if let cached = self.fallbackTOTP(for: item.id, fieldId: field.id) {
                    self.performCopy(value: cached.code, fieldId: field.id, concealed: true, item: item, viaShortcut: viaShortcut)
                } else {
                    self.setActionStatus(.failure, "Code not copied: pass-cli returned no code for this field.")
                }
            case .failure(let error):
                if let cliError = error as? ProtonPassCLIError, self.handleAuthError(cliError) { return }
                self.setActionStatus(.failure, "Code not copied: \(error.localizedDescription)")
            }
        }
    }

    // MARK: - Fallback TOTP (CLI-generated)

    func fallbackTOTPKey(itemId: String, fieldId: String) -> String {
        "\(itemId)::\(fieldId)"
    }

    func fallbackTOTP(for itemId: String, fieldId: String) -> CachedFallbackTOTP? {
        guard let cached = fallbackTOTPCodes[fallbackTOTPKey(itemId: itemId, fieldId: fieldId)],
              cached.isValid() else {
            return nil
        }
        return cached
    }

    /// Expiry of the current 30-second TOTP window.
    static func fallbackTOTPExpiration(from now: Date = Date()) -> Date {
        let epoch = Int(now.timeIntervalSince1970)
        let remaining = max(1, 30 - (epoch % 30))
        return now.addingTimeInterval(TimeInterval(remaining))
    }

    static func isTOTPField(_ field: ProtonPassCopyField) -> Bool {
        if case .totp = field.kind { return true }
        return false
    }

    /// Maps CLI-returned codes onto the item's TOTP fields and caches them with their window expiry.
    func storeFallbackTOTPCodes(
        _ codes: [String: String],
        item: ProtonPassItem,
        extraField: ProtonPassCopyField? = nil
    ) {
        var totpFields = detailsCache[item.id]?.copyableFields.filter(Self.isTOTPField) ?? []
        if let extraField, Self.isTOTPField(extraField), !totpFields.contains(where: { $0.id == extraField.id }) {
            totpFields.append(extraField)
        }
        guard !totpFields.isEmpty else { return }

        let expiresAt = Self.fallbackTOTPExpiration()
        for field in totpFields {
            var code: String?
            if field.id == "totp" {
                code = codes["totp"]
            }
            if code == nil, let key = field.totpLookupKey {
                code = codes[key]
                    ?? codes.first(where: { $0.key.caseInsensitiveCompare(key) == .orderedSame })?.value
            }
            if code == nil, totpFields.count == 1 {
                code = codes["totp"] ?? codes.values.first
            }
            if let code {
                fallbackTOTPCodes[fallbackTOTPKey(itemId: item.id, fieldId: field.id)] =
                    CachedFallbackTOTP(code: code, expiresAt: expiresAt)
            }
        }
    }

    func detailNeedsFallbackTOTP(_ detail: ProtonPassItemDetail, item: ProtonPassItem) -> Bool {
        detail.copyableFields.contains { field in
            Self.isTOTPField(field)
                && field.totpParameters == nil
                && fallbackTOTP(for: item.id, fieldId: field.id) == nil
        }
    }

    // MARK: - Pasteboard

    /// Writes `value` to the general pasteboard and returns the resulting change count. Concealed values are
    /// kept on this Mac (`.currentHostOnly`, so they never sync through Universal Clipboard / Handoff) and
    /// carry the community markers that make clipboard managers skip them.
    func writeToPasteboard(_ value: String, concealed: Bool) -> Int {
        let pasteboard = NSPasteboard.general
        if concealed {
            _ = pasteboard.prepareForNewContents(with: .currentHostOnly)
        } else {
            pasteboard.clearContents()
        }

        let pbItem = NSPasteboardItem()
        pbItem.setString(value, forType: .string)
        if concealed {
            pbItem.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
            pbItem.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.TransientType"))
            pbItem.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.AutoGeneratedType"))
        }
        pasteboard.writeObjects([pbItem])
        return pasteboard.changeCount
    }

    func scheduleClipboardClear(changeCount: Int) {
        clipboardClearTask?.cancel()
        let clearSeconds = Defaults[.protonPassClipboardClearSeconds]
        guard clearSeconds > 0 else { return }
        clipboardClearTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(clearSeconds))
            guard let self, !Task.isCancelled else { return }
            if NSPasteboard.general.changeCount == changeCount {
                NSPasteboard.general.clearContents()
                if self.lastCopiedChangeCount == changeCount {
                    self.lastCopiedChangeCount = nil
                }
            }
        }
    }

    func performCopy(value: String, fieldId: String, concealed: Bool, item: ProtonPassItem, viaShortcut: Bool) {
        let changeCount = writeToPasteboard(value, concealed: concealed)
        lastCopiedChangeCount = concealed ? changeCount : nil

        if Defaults[.enableHaptics] {
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .default)
        }

        // Track opaque recent item ID only (never secrets)
        recordRecentItem(id: item.id)

        // Visual feedback pill on the clicked box
        withAnimation(.spring(response: 0.25, dampingFraction: 0.78)) {
            copiedFieldId = fieldId
        }
        copiedFeedbackTask?.cancel()
        copiedFeedbackTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(1400))
            guard let self, !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.2)) {
                if self.copiedFieldId == fieldId {
                    self.copiedFieldId = nil
                }
            }
        }

        // Schedule concealed clipboard auto-clear
        if concealed {
            scheduleClipboardClear(changeCount: changeCount)
        } else {
            clipboardClearTask?.cancel()
        }

        // Keep notch open for configured duration (default 60s) so user can copy email -> password -> TOTP
        let keepOpenSeconds = Defaults[.protonPassKeepOpenSeconds]
        if keepOpenSeconds > 0 {
            startKeepOpenTimer(seconds: keepOpenSeconds)
        }

        // Tell the view a copy happened (it decides whether to keep or hand back keyboard focus).
        NotificationCenter.default.post(
            name: .protonPassDidCopy,
            object: nil,
            userInfo: ["viaShortcut": viaShortcut]
        )
    }

    func startKeepOpenTimer(seconds: Int) {
        keepOpenTask?.cancel()
        guard seconds > 0 else {
            keepOpenDeadline = nil
            return
        }

        keepOpenDeadline = Date().addingTimeInterval(TimeInterval(seconds))
        keepOpenTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard let self, !Task.isCancelled else { return }
            self.keepOpenDeadline = nil
        }
    }

    func cancelKeepOpen(andCloseNotch: Bool = false) {
        keepOpenTask?.cancel()
        keepOpenTask = nil
        keepOpenDeadline = nil
        if andCloseNotch {
            NotificationCenter.default.post(name: .protonPassRequestClose, object: nil)
        }
    }

    func recordRecentItem(id: String) {
        var recents = recentItemIDs
        recents.removeAll(where: { $0 == id })
        recents.insert(id, at: 0)
        if recents.count > 15 {
            recents = Array(recents.prefix(15))
        }
        recentItemIDs = recents
        Defaults[.protonPassRecentItemIDs] = recents
        recomputeDerivedLists()
    }

    // MARK: - Write Actions (create / edit / pin / favorite / trash / delete / alias)

    /// Vaults an item can be created in (the "Shared with Me" pseudo vault is read-only).
    var writableVaults: [ProtonPassVault] {
        vaults.filter { $0.shareId != ProtonPassSearchEngine.sharedWithMeVaultID }
    }

    /// The vault new items go into by default: the filtered vault, else the first one.
    var defaultWriteShareId: String? {
        if let shareId = selectedVaultShareId, writableVaults.contains(where: { $0.shareId == shareId }) {
            return shareId
        }
        return writableVaults.first?.shareId
    }

    func dismissActionStatus() {
        actionStatusClearTask?.cancel()
        actionStatus = nil
    }

    func setActionStatus(_ kind: ProtonPassActionStatus.Kind, _ message: String) {
        actionStatusClearTask?.cancel()
        actionStatus = ProtonPassActionStatus(kind: kind, message: message)
        guard kind != .progress else { return }
        actionStatusClearTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(kind == .failure ? 6 : 3))
            guard let self, !Task.isCancelled else { return }
            self.actionStatus = nil
        }
    }

    /// Runs one mutating CLI call, reports the outcome (unsupported subcommands get a friendly message),
    /// then refreshes the vault list. `operation` may return text (an alias address) shown in the toast.
    ///
    /// Actions never cancel each other: they queue in the CLI layer and all of them run. The banner follows
    /// the newest one, except that a failure is always shown. `onFinish` is called once with the outcome.
    func performMutation(
        progress: String,
        success: String,
        invalidateItemID: String? = nil,
        copyResultToClipboard: Bool = false,
        onFinish: ((Bool) -> Void)? = nil,
        operation: @escaping @Sendable (ProtonPassCLIService, String) async throws -> String?
    ) {
        guard let cliPath = detectedCLIPath else {
            setActionStatus(.failure, "pass-cli was not found.")
            onFinish?(false)
            return
        }

        mutationGeneration &+= 1
        let generation = mutationGeneration
        let epoch = sessionEpoch
        setActionStatus(.progress, progress)

        let service = cli
        mutationTasks[generation] = Task { [weak self] in
            var succeeded = false
            defer {
                self?.mutationTasks[generation] = nil
                onFinish?(succeeded)
            }
            do {
                let detail = try await operation(service, cliPath)
                guard let self, !Task.isCancelled, epoch == self.sessionEpoch else { return }
                succeeded = true
                if let invalidateItemID {
                    self.detailsCache.removeValue(forKey: invalidateItemID)
                }
                var message = success
                if let detail {
                    if copyResultToClipboard {
                        _ = self.writeToPasteboard(detail, concealed: false)
                        message += " and copied"
                    }
                    message += ": \(detail)"
                }
                // A failure shown now came from an earlier action that this one was queued behind; keep it.
                if generation == self.mutationGeneration, self.actionStatus?.kind != .failure {
                    self.setActionStatus(.success, message)
                }
                self.refresh(force: false)
            } catch is CancellationError {
                guard let self, generation == self.mutationGeneration, self.actionStatus?.kind == .progress else { return }
                self.actionStatus = nil
            } catch {
                guard let self, !Task.isCancelled, epoch == self.sessionEpoch else { return }
                if let cliError = error as? ProtonPassCLIError, self.handleAuthError(cliError) {
                    return
                }
                self.setActionStatus(.failure, error.localizedDescription)
            }
        }
    }

    func createLogin(
        shareId: String,
        title: String,
        username: String,
        email: String,
        password: String,
        url: String,
        onFinish: ((Bool) -> Void)? = nil
    ) {
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanTitle.isEmpty else {
            setActionStatus(.failure, "Enter a title.")
            onFinish?(false)
            return
        }
        performMutation(progress: "Creating login...", success: "Login created", onFinish: onFinish) { service, cliPath in
            try await service.createLogin(
                cliPath: cliPath,
                shareId: shareId,
                title: cleanTitle,
                username: username.trimmingCharacters(in: .whitespacesAndNewlines),
                email: email.trimmingCharacters(in: .whitespacesAndNewlines),
                password: password,
                url: url.trimmingCharacters(in: .whitespacesAndNewlines)
            )
            return nil
        }
    }

    func createNote(shareId: String, title: String, note: String, onFinish: ((Bool) -> Void)? = nil) {
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanTitle.isEmpty else {
            setActionStatus(.failure, "Enter a title.")
            onFinish?(false)
            return
        }
        performMutation(progress: "Creating note...", success: "Note created", onFinish: onFinish) { service, cliPath in
            try await service.createNote(cliPath: cliPath, shareId: shareId, title: cleanTitle, note: note)
            return nil
        }
    }

    /// Creates a Hide-My-Email alias; the address is copied to the clipboard when pass-cli reports it.
    func createAlias(shareId: String, prefix: String, title: String, onFinish: ((Bool) -> Void)? = nil) {
        let cleanPrefix = prefix.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789._-")
        guard !cleanPrefix.isEmpty, cleanPrefix.count <= 40,
              cleanPrefix.unicodeScalars.allSatisfy({ allowed.contains($0) }) else {
            setActionStatus(.failure, "Use letters, digits, dots, dashes or underscores (max 40).")
            onFinish?(false)
            return
        }
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        performMutation(
            progress: "Creating alias...",
            success: "Alias created",
            copyResultToClipboard: true,
            onFinish: onFinish
        ) { service, cliPath in
            try await service.createAlias(
                cliPath: cliPath,
                shareId: shareId,
                prefix: cleanPrefix,
                title: cleanTitle.isEmpty ? nil : cleanTitle
            )
        }
    }

    /// Edits non-secret fields (title, and username / email for logins).
    func updateItem(
        _ item: ProtonPassItem,
        title: String,
        username: String,
        email: String,
        onFinish: ((Bool) -> Void)? = nil
    ) {
        var fields: [String: String] = [:]
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanTitle.isEmpty else {
            setActionStatus(.failure, "Enter a title.")
            onFinish?(false)
            return
        }
        if cleanTitle != item.title { fields["title"] = cleanTitle }
        if item.type == .login {
            let cleanUser = username.trimmingCharacters(in: .whitespacesAndNewlines)
            let cleanEmail = email.trimmingCharacters(in: .whitespacesAndNewlines)
            if cleanUser != (item.username ?? "") { fields["username"] = cleanUser }
            if cleanEmail != (item.email ?? "") { fields["email"] = cleanEmail }
        }
        guard !fields.isEmpty else {
            setActionStatus(.success, "Nothing to change")
            onFinish?(true)
            return
        }
        let shareId = item.shareId
        let itemId = item.itemId
        let updates = fields
        performMutation(progress: "Saving...", success: "Saved", invalidateItemID: item.id, onFinish: onFinish) { service, cliPath in
            try await service.updateItemFields(cliPath: cliPath, shareId: shareId, itemId: itemId, fields: updates)
            return nil
        }
    }

    func setPinned(_ item: ProtonPassItem, pinned: Bool) {
        let shareId = item.shareId
        let itemId = item.itemId
        performMutation(
            progress: pinned ? "Pinning..." : "Unpinning...",
            success: pinned ? "Pinned" : "Unpinned"
        ) { service, cliPath in
            try await service.setPinned(cliPath: cliPath, shareId: shareId, itemId: itemId, pinned: pinned)
            return nil
        }
    }

    func setFavorite(_ item: ProtonPassItem, favorite: Bool) {
        let shareId = item.shareId
        let itemId = item.itemId
        performMutation(
            progress: favorite ? "Adding to favorites..." : "Removing from favorites...",
            success: favorite ? "Added to favorites" : "Removed from favorites"
        ) { service, cliPath in
            try await service.setFavorite(cliPath: cliPath, shareId: shareId, itemId: itemId, favorite: favorite)
            return nil
        }
    }

    func trashItem(_ item: ProtonPassItem) {
        let shareId = item.shareId
        let itemId = item.itemId
        performMutation(progress: "Moving to trash...", success: "Moved to trash", invalidateItemID: item.id) { service, cliPath in
            try await service.trashItem(cliPath: cliPath, shareId: shareId, itemId: itemId)
            return nil
        }
    }

    func deleteItem(_ item: ProtonPassItem) {
        let shareId = item.shareId
        let itemId = item.itemId
        performMutation(progress: "Deleting...", success: "Deleted", invalidateItemID: item.id) { service, cliPath in
            try await service.deleteItem(cliPath: cliPath, shareId: shareId, itemId: itemId)
            return nil
        }
    }
}
