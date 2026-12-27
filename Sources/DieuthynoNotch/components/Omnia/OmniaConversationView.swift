//
//  OmniaConversationView.swift
//  boringNotch
//
//  In-notch conversation for a single omnia chat: header actions (verification code, network switcher,
//  mark as read, snooze, open in omnia), a timeline with history pagination, replies, edits, reactions,
//  media (lightbox and playback) and a multiline composer with file / clipboard-image sending.
//
//  Encrypted rooms are read-only here: omnia can't do Olm/Megolm, so nothing is ever sent in cleartext
//  into them (no messages, edits, files or reactions); they offer "Open in omnia" instead.
//

import AppKit
import AVKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Snooze presets

enum OmniaSnooze {
    /// 9:00 AM tomorrow in the current calendar.
    static func tomorrowAtNine() -> Date {
        let calendar = Calendar.current
        let now = Date()
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: now) ?? now.addingTimeInterval(24 * 60 * 60)
        return calendar.date(bySettingHour: 9, minute: 0, second: 0, of: tomorrow)
            ?? tomorrow
    }
}

// MARK: - Lightbox item

private struct OmniaLightboxItem: Identifiable, Equatable {
    enum Kind: Equatable {
        case image
        case video
        case audio
    }

    let id: String
    let kind: Kind
    let mxc: String
    let fileName: String?
    /// The already-loaded thumbnail, shown while the full image downloads.
    let placeholder: NSImage?
}

// MARK: - Conversation View

struct OmniaConversationView: View {
    let chat: OmniaChat

    @EnvironmentObject var vm: BoringViewModel
    @ObservedObject var manager = OmniaManager.shared

    @State private var showSnoozePopover: Bool = false
    @State private var showNetworkPopover: Bool = false
    @State private var hoveredMessageID: String?
    @State private var isDropTargeted: Bool = false
    @State private var composerFocusToken: Int = 0
    @State private var lightboxItem: OmniaLightboxItem?

    private static let bottomAnchorID = "omnia-timeline-bottom"

    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "HH:mm"
        return formatter
    }()

    // MARK: Derived state

    /// The snooze end date, only while it is still in the future.
    private var activeSnooze: Date? {
        if let until = chat.snoozedUntil, until > Date() { return until }
        return nil
    }

    private var draftBinding: Binding<String> {
        Binding(
            get: { manager.draft(for: chat.id) },
            set: { manager.setDraft($0, for: chat.id) }
        )
    }

    private var isDraftBlank: Bool {
        manager.draft(for: chat.id).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var replyTarget: OmniaMessage? { manager.replyTargets[chat.id] }
    private var editTarget: OmniaMessage? { manager.editTargets[chat.id] }

    // MARK: Body

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            thinDivider
            if chat.isEncryptedRoom {
                encryptedBanner
                thinDivider
            }
            timeline
            if let err = manager.sendError {
                sendErrorBar(err)
            }
            thinDivider
            composerBar
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay { dropOverlay }
        .overlay { lightboxOverlay }
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            handleDrop(providers)
        }
        .onAppear {
            if manager.selectedChatID != chat.id {
                manager.selectChat(chat.id)
            }
            handleFocusRequest(manager.composerFocusRequest)
        }
        .onChange(of: manager.composerFocusRequest) { _, request in
            handleFocusRequest(request)
        }
        .onChange(of: chat.effectiveSendRoomID) { oldRoomID, _ in
            manager.stopTypingIfNeeded(inRoomID: oldRoomID)
        }
        .onChange(of: lightboxItem) { _, item in
            vm.setOmniaPopover("lightbox", active: item != nil)
        }
        .onDisappear {
            manager.stopTypingIfNeeded(inRoomID: chat.effectiveSendRoomID)
            if manager.isComposing {
                manager.endComposing()
            }
            if showSnoozePopover {
                showSnoozePopover = false
                vm.setOmniaPopover("snooze", active: false)
            }
            if showNetworkPopover {
                showNetworkPopover = false
                vm.setOmniaPopover("network", active: false)
            }
            if lightboxItem != nil {
                lightboxItem = nil
                vm.setOmniaPopover("lightbox", active: false)
            }
        }
    }

    private var thinDivider: some View {
        Rectangle()
            .fill(Color.white.opacity(0.08))
            .frame(height: 1)
    }

    /// The closed-notch "Reply" pill (and reply / edit actions) ask for the composer to take focus.
    private func handleFocusRequest(_ request: OmniaComposerFocusRequest?) {
        guard let request, request.chatID == chat.id else { return }
        manager.clearComposerFocusRequest(request)
        guard !chat.isEncryptedRoom else { return }
        composerFocusToken += 1
    }

    // MARK: Header

    private var headerBar: some View {
        HStack(spacing: 8) {
            OmniaAvatarView(
                name: chat.displayName,
                image: chat.avatarMXC.flatMap { manager.avatarImages[$0] },
                networks: chat.networks,
                size: 22
            )

            VStack(alignment: .leading, spacing: 0) {
                Text(chat.displayName)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                subtitle
            }

            Spacer(minLength: 4)

            networkSwitcher

            if let code = chat.verificationCode {
                Button {
                    manager.copyVerificationCode(code, for: chat)
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "key.fill")
                            .font(.system(size: 8, weight: .semibold))
                        Text(code)
                            .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                    }
                    .foregroundStyle(manager.accentColor)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(manager.accentColor.opacity(0.2)))
                    .overlay(Capsule().strokeBorder(manager.accentColor.opacity(0.4), lineWidth: 0.5))
                }
                .buttonStyle(.plain)
                .help("Copy verification code")
                .accessibilityLabel("Copy verification code \(code)")
            }

            if chat.isUnread {
                OmniaHeaderIconButton(systemName: "checkmark.circle", help: "Mark as read") {
                    Task { await manager.markAsRead(chat) }
                }
            }

            OmniaHeaderIconButton(
                systemName: activeSnooze != nil ? "moon.zzz.fill" : "clock",
                tint: activeSnooze != nil ? manager.accentColor : nil,
                help: activeSnooze != nil ? "Snoozed — change or remove" : "Snooze"
            ) {
                showSnoozePopover.toggle()
            }
            .popover(isPresented: $showSnoozePopover, arrowEdge: .bottom) {
                snoozePopoverContent
            }
            .onChange(of: showSnoozePopover) { _, isShown in
                vm.setOmniaPopover("snooze", active: isShown)
            }

            OmniaHeaderIconButton(systemName: "arrow.up.forward.square", help: "Open in omnia") {
                manager.openOmniaApp(roomID: chat.effectiveSendRoomID)
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 34)
    }

    @ViewBuilder
    private var subtitle: some View {
        if let until = activeSnooze {
            Text("Snoozed until \(Self.snoozeLabel(for: until))")
                .font(.system(size: 9.5))
                .foregroundStyle(Color.white.opacity(0.5))
                .lineLimit(1)
        } else if !chat.networks.isEmpty {
            HStack(spacing: 3) {
                if chat.isEncryptedRoom {
                    Image(systemName: "lock.fill")
                        .font(.system(size: 7.5))
                }
                Text(chat.networks.map(\.displayName).joined(separator: " · "))
                    .lineLimit(1)
            }
            .font(.system(size: 9.5))
            .foregroundStyle(Color.white.opacity(0.5))
        } else if chat.isEncryptedRoom {
            HStack(spacing: 3) {
                Image(systemName: "lock.fill")
                    .font(.system(size: 7.5))
                Text("Encrypted")
            }
            .font(.system(size: 9.5))
            .foregroundStyle(Color.white.opacity(0.5))
        }
    }

    private static func snoozeLabel(for date: Date) -> String {
        if Calendar.current.isDateInToday(date) {
            return date.formatted(date: .omitted, time: .shortened)
        }
        return date.formatted(.dateTime.weekday(.abbreviated).hour().minute())
    }

    // MARK: Network switcher (merged chats)

    @ViewBuilder
    private var networkSwitcher: some View {
        let targets = manager.sendTargets(for: chat)
        if targets.count > 1, let current = targets.first(where: { $0.isSelected }) {
            Button {
                showNetworkPopover.toggle()
            } label: {
                HStack(spacing: 3) {
                    if let network = current.network {
                        OmniaNetworkBadgeView(network: network, size: 12, outlined: false)
                    } else {
                        Image(systemName: "bubble.left")
                            .font(.system(size: 9))
                    }
                    Image(systemName: "chevron.down")
                        .font(.system(size: 7, weight: .bold))
                }
                .foregroundStyle(Color.white.opacity(0.8))
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(Capsule().fill(Color.white.opacity(0.1)))
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .help("Sending via \(current.title)")
            .accessibilityLabel("Sending via \(current.title). Change network")
            .popover(isPresented: $showNetworkPopover, arrowEdge: .bottom) {
                networkPopoverContent(targets)
            }
            .onChange(of: showNetworkPopover) { _, isShown in
                vm.setOmniaPopover("network", active: isShown)
            }
        }
    }

    private func networkPopoverContent(_ targets: [OmniaSendTarget]) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Send Via")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 8)
                .padding(.top, 2)

            ForEach(targets) { target in
                Button {
                    manager.setSendRoom(target.roomID, for: chat)
                    showNetworkPopover = false
                } label: {
                    HStack(spacing: 8) {
                        if let network = target.network {
                            OmniaNetworkBadgeView(network: network, size: 14, outlined: false)
                        } else {
                            Image(systemName: "bubble.left")
                                .font(.system(size: 11))
                                .frame(width: 14)
                        }
                        Text(target.title)
                            .font(.system(size: 12))
                        Spacer(minLength: 0)
                        if target.isEncrypted {
                            Image(systemName: "lock.fill")
                                .font(.system(size: 9))
                                .foregroundStyle(.secondary)
                        }
                        if target.isSelected {
                            Image(systemName: "checkmark")
                                .font(.system(size: 10, weight: .semibold))
                        }
                    }
                    .foregroundStyle(Color.primary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Send via \(target.title)")
                .accessibilityAddTraits(target.isSelected ? .isSelected : [])
            }
        }
        .padding(6)
        .frame(width: 190)
    }

    // MARK: Snooze popover

    private var snoozePopoverContent: some View {
        VStack(alignment: .leading, spacing: 2) {
            OmniaSnoozeOptionRow(title: "In 30 minutes", systemName: "clock") {
                snooze(until: Date().addingTimeInterval(30 * 60))
            }
            OmniaSnoozeOptionRow(title: "In 1 hour", systemName: "clock") {
                snooze(until: Date().addingTimeInterval(60 * 60))
            }
            OmniaSnoozeOptionRow(title: "In 3 hours", systemName: "clock") {
                snooze(until: Date().addingTimeInterval(3 * 60 * 60))
            }
            OmniaSnoozeOptionRow(title: "Tomorrow at 9:00 AM", systemName: "sunrise") {
                snooze(until: OmniaSnooze.tomorrowAtNine())
            }
            if activeSnooze != nil {
                Divider().padding(.vertical, 2)
                OmniaSnoozeOptionRow(title: "Remove snooze", systemName: "bell", isDestructive: true) {
                    showSnoozePopover = false
                    Task { await manager.unsnoozeChat(chat) }
                }
            }
        }
        .padding(6)
        .frame(width: 180)
    }

    private func snooze(until date: Date) {
        showSnoozePopover = false
        Task { await manager.snoozeChat(chat, until: date) }
    }

    // MARK: Encrypted banner

    private var encryptedBanner: some View {
        HStack(spacing: 6) {
            Image(systemName: "lock.fill")
                .font(.system(size: 9))
            Text("End-to-end encrypted. Read and reply in omnia.")
                .font(.system(size: 10))
                .lineLimit(1)
            Spacer(minLength: 4)
            Button {
                manager.openOmniaApp(roomID: chat.effectiveSendRoomID)
            } label: {
                Text("Open in omnia")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(manager.accentColor)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Open this encrypted chat in omnia")
        }
        .foregroundStyle(Color.white.opacity(0.6))
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.white.opacity(0.05))
        .accessibilityElement(children: .contain)
    }

    // MARK: Timeline

    private var timeline: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: false) {
                LazyVStack(alignment: .leading, spacing: 5) {
                    if manager.canLoadEarlierMessages {
                        loadEarlierButton(proxy: proxy)
                    }

                    let messages = manager.activeMessages
                    ForEach(Array(messages.enumerated()), id: \.element.id) { index, msg in
                        messageRow(msg, previous: index > 0 ? messages[index - 1] : nil)
                    }

                    if !chat.typingUsers.isEmpty {
                        typingRow
                    }

                    Color.clear
                        .frame(height: 1)
                        .id(Self.bottomAnchorID)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
            }
            .overlay {
                if manager.isLoadingMessages && manager.activeMessages.isEmpty {
                    ProgressView()
                        .controlSize(.small)
                } else if manager.activeMessages.isEmpty {
                    Text("No recent messages")
                        .font(.system(size: 11))
                        .foregroundStyle(Color.white.opacity(0.5))
                }
            }
            .onAppear { scrollToBottom(proxy, animated: false) }
            .onChange(of: chat.id) { scrollToBottom(proxy, animated: false) }
            .onChange(of: manager.activeMessages.last?.id) { scrollToBottom(proxy, animated: true) }
            .onChange(of: chat.typingUsers) { scrollToBottom(proxy, animated: true) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func loadEarlierButton(proxy: ScrollViewProxy) -> some View {
        HStack {
            Spacer(minLength: 0)
            Button {
                // Keep the reader where they were: afterwards, jump back to what was the oldest message.
                let anchorID = manager.activeMessages.first?.id
                Task {
                    await manager.loadEarlierMessages()
                    if let anchorID {
                        proxy.scrollTo(anchorID, anchor: .top)
                    }
                }
            } label: {
                HStack(spacing: 5) {
                    if manager.isLoadingEarlierMessages {
                        ProgressView()
                            .controlSize(.small)
                            .scaleEffect(0.6)
                            .frame(width: 10, height: 10)
                    } else {
                        Image(systemName: "arrow.up")
                            .font(.system(size: 8, weight: .bold))
                    }
                    Text("Load earlier messages")
                        .font(.system(size: 10, weight: .semibold))
                }
                .foregroundStyle(Color.white.opacity(0.75))
                .padding(.horizontal, 10)
                .padding(.vertical, 3)
                .background(Capsule().fill(Color.white.opacity(0.1)))
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .disabled(manager.isLoadingEarlierMessages)
            .accessibilityLabel("Load earlier messages")
            Spacer(minLength: 0)
        }
        .padding(.bottom, 2)
    }

    private func scrollToBottom(_ proxy: ScrollViewProxy, animated: Bool) {
        DispatchQueue.main.async {
            if animated {
                withAnimation(.easeOut(duration: 0.15)) {
                    proxy.scrollTo(Self.bottomAnchorID, anchor: .bottom)
                }
            } else {
                proxy.scrollTo(Self.bottomAnchorID, anchor: .bottom)
            }
        }
    }

    private var typingRow: some View {
        let names = chat.typingUsers.joined(separator: ", ")
        let verb = chat.typingUsers.count == 1 ? "is" : "are"
        return Text("\(names) \(verb) typing…")
            .font(.system(size: 10))
            .italic()
            .foregroundStyle(Color.white.opacity(0.5))
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: Message row

    @ViewBuilder
    private func messageRow(_ msg: OmniaMessage, previous: OmniaMessage?) -> some View {
        let showSender = !chat.isDirect && !msg.isFromMe && previous?.senderID != msg.senderID
        let roomIsEncrypted = manager.isRoomEncrypted(msg.roomID)
        // Reactions are cleartext events, so they are never offered for encrypted rooms.
        let canReact = !msg.isRedacted && !msg.isLocalEcho && !msg.isEncrypted && !roomIsEncrypted

        VStack(alignment: msg.isFromMe ? .trailing : .leading, spacing: 2) {
            if showSender {
                Text(msg.senderName)
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(0.55))
                    .lineLimit(1)
                    .padding(.horizontal, 4)
            }

            bubble(for: msg)

            if !msg.reactions.isEmpty {
                reactionsStrip(for: msg, canToggle: canReact)
            }

            statusLine(for: msg)
        }
        .padding(msg.isFromMe ? .leading : .trailing, 36)
        .frame(maxWidth: .infinity, alignment: msg.isFromMe ? .trailing : .leading)
        .contentShape(Rectangle())
        .overlay(alignment: msg.isFromMe ? .topLeading : .topTrailing) {
            if canReact && hoveredMessageID == msg.id {
                quickReactBar(for: msg)
                    .transition(.opacity)
            }
        }
        .onHover { hovering in
            if hovering {
                hoveredMessageID = msg.id
            } else if hoveredMessageID == msg.id {
                hoveredMessageID = nil
            }
        }
        .contextMenu {
            messageContextMenu(msg, roomIsEncrypted: roomIsEncrypted)
        }
    }

    @ViewBuilder
    private func messageContextMenu(_ msg: OmniaMessage, roomIsEncrypted: Bool) -> some View {
        if msg.sendState.isFailed {
            Button("Retry sending") {
                Task { await manager.retrySend(msg, in: chat) }
            }
            Button("Discard") {
                manager.discardFailedMessage(msg)
            }
        } else if msg.isLocalEcho && msg.isMedia && msg.sendState == .sending {
            Button("Cancel upload") {
                manager.cancelUpload(msg)
            }
        }

        if !msg.isRedacted {
            if !msg.isLocalEcho && !msg.isEncrypted && !roomIsEncrypted {
                Button("Reply") {
                    manager.beginReply(to: msg, in: chat)
                }
            }
            if !msg.isEncrypted && !(msg.body.isEmpty && msg.previewText.isEmpty) {
                Button("Copy text") {
                    manager.copyMessageText(msg)
                }
            }
            if msg.isFromMe && !msg.isLocalEcho && !msg.isEncrypted && !roomIsEncrypted && msg.msgtype == "m.text" {
                Button("Edit") {
                    manager.beginEdit(msg, in: chat)
                }
            }
            if let mxc = msg.mediaMXC, !msg.isLocalEcho {
                Button("Open file") {
                    Task { await manager.openMediaExternally(mxc: mxc, fileName: msg.mediaFileName) }
                }
            }
            if msg.isFromMe && !msg.isLocalEcho && !roomIsEncrypted {
                Divider()
                Button("Delete message", role: .destructive) {
                    Task { await manager.deleteMessage(msg) }
                }
            }
        }

        if roomIsEncrypted || msg.isEncrypted {
            Button("Open in omnia") {
                manager.openOmniaApp(roomID: msg.roomID, eventID: msg.isLocalEcho ? nil : msg.id)
            }
        }
    }

    // MARK: Bubble

    private func bubble(for msg: OmniaMessage) -> some View {
        let isMuted = msg.isRedacted || msg.isEncrypted
        let isFailed = msg.sendState.isFailed
        let fill: Color = msg.isFromMe
            ? manager.myBubbleColor.opacity(msg.isLocalEcho ? 0.65 : 0.92)
            : manager.otherBubbleColor
        let text = Self.visibleText(for: msg)

        return VStack(alignment: .leading, spacing: 4) {
            if let replyBody = msg.replyToBody {
                replyQuote(sender: msg.replyToSender, body: replyBody)
            }

            if !isMuted && msg.isMedia {
                mediaContent(for: msg)
            }

            if isMuted {
                Text(msg.previewText)
                    .font(.system(size: 11.5))
                    .italic()
                    .foregroundStyle(Color.white.opacity(0.55))
                    .fixedSize(horizontal: false, vertical: true)
            } else if let text, !text.isEmpty {
                Text(text)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.leading)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(isFailed ? Color.red.opacity(0.28) : fill)
        )
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Self.accessibilityDescription(for: msg))
    }

    /// The text to render in the bubble: for media, only a real caption (not the generic label or file name).
    private static func visibleText(for msg: OmniaMessage) -> String? {
        if msg.isMedia {
            let preview = msg.previewText
            let generic: Set<String> = ["Photo", "Video", "Voice message", "File", "Sticker"]
            if generic.contains(preview) { return nil }
            // `previewText` is a single line; a caption keeps its line breaks here.
            return msg.isRedacted || msg.isEncrypted
                ? preview
                : msg.body.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return msg.body.isEmpty ? msg.previewText : msg.body
    }

    private static func accessibilityDescription(for msg: OmniaMessage) -> String {
        let who = msg.isFromMe ? "You" : msg.senderName
        let what = (msg.isRedacted || msg.isEncrypted) ? msg.previewText : (msg.body.isEmpty ? msg.previewText : msg.body)
        var description = "\(who): \(what)"
        if msg.isEdited { description += ", edited" }
        switch msg.sendState {
        case .failed: description += ", not sent"
        case .sending: description += ", sending"
        case .sent: break
        }
        return description
    }

    private func replyQuote(sender: String?, body: String) -> some View {
        HStack(spacing: 5) {
            RoundedRectangle(cornerRadius: 1, style: .continuous)
                .fill(manager.accentColor)
                .frame(width: 2)
            VStack(alignment: .leading, spacing: 0) {
                if let sender, !sender.isEmpty {
                    Text(sender)
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(Color.white.opacity(0.8))
                        .lineLimit(1)
                }
                Text(body)
                    .font(.system(size: 10))
                    .foregroundStyle(Color.white.opacity(0.65))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 5)
        .padding(.vertical, 3)
        .background(
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .fill(Color.black.opacity(0.2))
        )
        .accessibilityLabel("In reply to \(sender ?? "message"): \(body)")
    }

    // MARK: Media

    @ViewBuilder
    private func mediaContent(for msg: OmniaMessage) -> some View {
        if let mxc = msg.mediaThumbnailMXC, let thumb = manager.mediaImages[mxc] {
            ZStack {
                Image(nsImage: thumb)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: 130, maxHeight: 80)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                if msg.msgtype == "m.video" {
                    Image(systemName: "play.circle.fill")
                        .font(.system(size: 22))
                        .foregroundStyle(.white.opacity(0.9))
                        .shadow(radius: 2)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture { openMedia(msg) }
            .accessibilityAddTraits(.isButton)
            .accessibilityLabel(msg.msgtype == "m.video" ? "Play video" : "View photo")
            .help(msg.msgtype == "m.video" ? "Play video" : "View photo")
        } else {
            mediaChip(for: msg)
        }
    }

    private func mediaChip(for msg: OmniaMessage) -> some View {
        let fraction = Self.uploadFraction(for: msg, in: manager.uploadProgress)
        return VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Image(systemName: Self.iconName(for: msg.msgtype))
                    .font(.system(size: 14))
                    .foregroundStyle(Color.white.opacity(0.85))
                VStack(alignment: .leading, spacing: 0) {
                    Text(msg.mediaFileName ?? msg.previewText)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if let size = msg.mediaSizeBytes, size > 0 {
                        Text(ByteCountFormatter.string(fromByteCount: size, countStyle: .file))
                            .font(.system(size: 9))
                            .foregroundStyle(Color.white.opacity(0.55))
                    }
                }
                if !msg.isLocalEcho {
                    Image(systemName: Self.isPlayable(msg.msgtype) ? "play.fill" : "arrow.up.right.square")
                        .font(.system(size: 9))
                        .foregroundStyle(Color.white.opacity(0.6))
                }
            }
            if let fraction {
                ProgressView(value: fraction)
                    .progressViewStyle(.linear)
                    .tint(manager.accentColor)
                    .frame(width: 120)
                    .accessibilityLabel("Upload progress")
                    .accessibilityValue("\(Int(fraction * 100)) percent")
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(Color.black.opacity(0.2))
        )
        .contentShape(Rectangle())
        .onTapGesture {
            if !msg.isLocalEcho { openMedia(msg) }
        }
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(msg.mediaFileName ?? msg.previewText)
    }

    private static func iconName(for msgtype: String) -> String {
        switch msgtype {
        case "m.image", "m.sticker": return "photo"
        case "m.video": return "film"
        case "m.audio": return "waveform"
        default: return "doc"
        }
    }

    private static func isPlayable(_ msgtype: String) -> Bool {
        msgtype == "m.video" || msgtype == "m.audio"
    }

    /// Upload progress of a local echo (`local_<txnID>`), while it is uploading.
    private static func uploadFraction(for msg: OmniaMessage, in progress: [String: Double]) -> Double? {
        guard msg.isLocalEcho, msg.isMedia, msg.id.hasPrefix("local_") else { return nil }
        return progress[String(msg.id.dropFirst("local_".count))]
    }

    private func openMedia(_ msg: OmniaMessage) {
        guard let mxc = msg.mediaMXC ?? msg.mediaThumbnailMXC, !msg.isLocalEcho else { return }
        switch msg.msgtype {
        case "m.image", "m.sticker":
            lightboxItem = OmniaLightboxItem(
                id: msg.id,
                kind: .image,
                mxc: mxc,
                fileName: msg.mediaFileName,
                placeholder: msg.mediaThumbnailMXC.flatMap { manager.mediaImages[$0] }
            )
        case "m.video":
            lightboxItem = OmniaLightboxItem(
                id: msg.id, kind: .video, mxc: mxc, fileName: msg.mediaFileName, placeholder: nil
            )
        case "m.audio":
            lightboxItem = OmniaLightboxItem(
                id: msg.id, kind: .audio, mxc: mxc, fileName: msg.mediaFileName, placeholder: nil
            )
        default:
            Task { await manager.openMediaExternally(mxc: mxc, fileName: msg.mediaFileName) }
        }
    }

    @ViewBuilder
    private var lightboxOverlay: some View {
        if let item = lightboxItem {
            OmniaLightboxView(item: item, manager: manager) {
                lightboxItem = nil
            }
            .transition(.opacity)
        }
    }

    // MARK: Message status

    @ViewBuilder
    private func statusLine(for msg: OmniaMessage) -> some View {
        switch msg.sendState {
        case .failed(let reason):
            HStack(spacing: 5) {
                Image(systemName: "exclamationmark.circle.fill")
                    .font(.system(size: 9))
                    .foregroundStyle(Color(red: 1.0, green: 0.45, blue: 0.45))
                Text("Not sent")
                    .font(.system(size: 9.5))
                    .foregroundStyle(Color(red: 1.0, green: 0.45, blue: 0.45))
                    .help(reason)
                Button("Retry") {
                    Task { await manager.retrySend(msg, in: chat) }
                }
                .buttonStyle(.plain)
                .font(.system(size: 9.5, weight: .semibold))
                .foregroundStyle(manager.accentColor)
                .accessibilityLabel("Retry sending message")
                Button("Discard") {
                    manager.discardFailedMessage(msg)
                }
                .buttonStyle(.plain)
                .font(.system(size: 9.5))
                .foregroundStyle(Color.white.opacity(0.5))
                .accessibilityLabel("Discard unsent message")
            }
            .padding(.horizontal, 4)

        case .sending:
            HStack(spacing: 5) {
                ProgressView()
                    .controlSize(.small)
                    .scaleEffect(0.5)
                    .frame(width: 10, height: 10)
                Text(Self.uploadFraction(for: msg, in: manager.uploadProgress) != nil ? "Uploading…" : "Sending…")
                    .font(.system(size: 9.5))
                    .foregroundStyle(Color.white.opacity(0.45))
                if msg.isMedia {
                    Button("Cancel") {
                        manager.cancelUpload(msg)
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 9.5))
                    .foregroundStyle(Color.white.opacity(0.6))
                    .accessibilityLabel("Cancel upload")
                }
            }
            .padding(.horizontal, 4)

        case .sent:
            let showTime = manager.accountData.appearanceShowMessageTimes
            if showTime || msg.isEdited {
                HStack(spacing: 4) {
                    if showTime {
                        Text(Self.timeFormatter.string(from: msg.timestamp))
                    }
                    if msg.isEdited {
                        Text("Edited")
                    }
                }
                .font(.system(size: 8.5))
                .foregroundStyle(Color.white.opacity(0.35))
                .padding(.horizontal, 4)
            }
        }
    }

    // MARK: Reactions

    private func quickReactBar(for msg: OmniaMessage) -> some View {
        HStack(spacing: 0) {
            ForEach(Array(manager.favouriteReactions.prefix(6).enumerated()), id: \.offset) { _, emoji in
                Button {
                    Task { await manager.toggleReaction(on: msg, emoji: emoji) }
                } label: {
                    Text(emoji)
                        .font(.system(size: 12))
                        .frame(width: 20, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("React with \(emoji)")
            }
        }
        .padding(.horizontal, 3)
        .background(Capsule().fill(Color.black.opacity(0.85)))
        .overlay(Capsule().strokeBorder(Color.white.opacity(0.14), lineWidth: 0.5))
    }

    private func reactionsStrip(for msg: OmniaMessage, canToggle: Bool) -> some View {
        HStack(spacing: 4) {
            ForEach(msg.reactions) { r in
                Button {
                    Task { await manager.toggleReaction(on: msg, emoji: r.emoji) }
                } label: {
                    Text(Self.reactionLabel(r))
                        .font(.system(size: 10))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(
                            Capsule().fill(r.includesMe ? manager.accentColor.opacity(0.28) : Color.white.opacity(0.1))
                        )
                        .overlay(
                            Capsule().strokeBorder(
                                r.includesMe ? manager.accentColor.opacity(0.7) : Color.white.opacity(0.08),
                                lineWidth: 0.5
                            )
                        )
                }
                .buttonStyle(.plain)
                .disabled(!canToggle)
                .accessibilityLabel("\(r.emoji) reaction, \(r.count)\(r.includesMe ? ", including you" : "")")
            }
        }
    }

    private static func reactionLabel(_ r: OmniaReactionSummary) -> String {
        r.count > 1 ? "\(r.emoji) \(r.count)" : r.emoji
    }

    // MARK: Error bar

    private func sendErrorBar(_ message: String) -> some View {
        HStack(spacing: 5) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 9))
            Text(message)
                .font(.system(size: 10))
                .lineLimit(2)
            Spacer(minLength: 0)
        }
        .foregroundStyle(Color(red: 1.0, green: 0.45, blue: 0.45))
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.red.opacity(0.14))
        .accessibilityLabel("Error: \(message)")
    }

    // MARK: Composer

    @ViewBuilder
    private var composerBar: some View {
        if chat.isEncryptedRoom {
            // Nothing is ever sent in cleartext into an encrypted room: no composer, just a way out.
            HStack(spacing: 6) {
                Image(systemName: "lock.fill")
                    .font(.system(size: 9))
                Text("Encrypted chat — reply in omnia")
                    .font(.system(size: 10.5))
                    .lineLimit(1)
                Spacer(minLength: 4)
                Button {
                    manager.openOmniaApp(roomID: chat.effectiveSendRoomID)
                } label: {
                    Text("Open in omnia")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(manager.accentColor)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Open this encrypted chat in omnia")
            }
            .foregroundStyle(Color.white.opacity(0.55))
            .padding(.horizontal, 10)
            .frame(height: 34)
        } else {
            VStack(spacing: 0) {
                if let editing = editTarget {
                    composerContextBanner(
                        icon: "pencil",
                        title: "Editing message",
                        detail: editing.body
                    )
                } else if let replying = replyTarget {
                    composerContextBanner(
                        icon: "arrowshape.turn.up.left",
                        title: "Replying to \(replying.senderName)",
                        detail: replying.previewText
                    )
                }

                HStack(alignment: .bottom, spacing: 6) {
                    attachButton

                    OmniaInputField(
                        text: draftBinding,
                        placeholder: editTarget != nil ? "Edit message…" : "Reply…",
                        isComposing: manager.isComposing,
                        accentColor: NSColor(manager.accentColor),
                        allowsMultiline: true,
                        focusToken: composerFocusToken,
                        onTextChange: { newText in
                            let hasContent = !newText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            manager.notifyTyping(in: chat, typing: hasContent)
                        },
                        onSubmit: { submitReply() },
                        onEscape: {
                            if manager.hasComposerContext(for: chat) {
                                manager.cancelComposerContext(in: chat)
                            } else {
                                manager.notifyTyping(in: chat, typing: false)
                                manager.endComposing()
                            }
                        },
                        keepsFocusOnEscape: { manager.hasComposerContext(for: chat) },
                        onFocusChange: { focused in
                            if focused {
                                manager.textFieldDidFocus("composer")
                            } else {
                                manager.textFieldDidBlur("composer")
                                manager.notifyTyping(in: chat, typing: false)
                            }
                        },
                        onPasteAttachment: { manager.handlePasteboardAttachment(for: chat) }
                    )
                    .frame(height: composerFieldHeight)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(
                        RoundedRectangle(cornerRadius: composerFieldHeight > 20 ? 12 : 14, style: .continuous)
                            .fill(Color.white.opacity(0.08))
                    )

                    Button {
                        submitReply()
                    } label: {
                        Image(systemName: editTarget != nil ? "checkmark.circle.fill" : "arrow.up.circle.fill")
                            .font(.system(size: 20))
                            .foregroundStyle(manager.accentColor)
                    }
                    .buttonStyle(.plain)
                    .disabled(isDraftBlank)
                    .opacity(isDraftBlank ? 0.4 : 1)
                    .help(editTarget != nil ? "Save edit" : "Send reply (Return). Shift-Return adds a new line")
                    .accessibilityLabel(editTarget != nil ? "Save edit" : "Send reply")
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .frame(minHeight: 34)
            }
        }
    }

    /// One line per paragraph, plus an estimate for wrapped long lines; 1...4 lines are shown.
    private var composerFieldHeight: CGFloat {
        let draft = manager.draft(for: chat.id)
        var lines = 0
        for paragraph in draft.split(separator: "\n", omittingEmptySubsequences: false) {
            lines += max(1, Int((Double(paragraph.count) / 46.0).rounded(.up)))
        }
        lines = min(max(lines, 1), 4)
        return CGFloat(lines) * 15 + 3
    }

    private var attachButton: some View {
        Button {
            pickFiles()
        } label: {
            Image(systemName: "paperclip")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Color.white.opacity(0.65))
                .frame(width: 22, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Attach a file")
        .accessibilityLabel("Attach a file")
    }

    private func composerContextBanner(icon: String, title: String, detail: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(manager.accentColor)
            RoundedRectangle(cornerRadius: 1, style: .continuous)
                .fill(manager.accentColor)
                .frame(width: 2, height: 22)
            VStack(alignment: .leading, spacing: 0) {
                Text(title)
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(0.8))
                    .lineLimit(1)
                Text(detail)
                    .font(.system(size: 10))
                    .foregroundStyle(Color.white.opacity(0.55))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            Spacer(minLength: 4)
            Button {
                manager.cancelComposerContext(in: chat)
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(Color.white.opacity(0.45))
            }
            .buttonStyle(.plain)
            .help("Cancel (Esc)")
            .accessibilityLabel("Cancel \(title.lowercased())")
        }
        .padding(.horizontal, 10)
        .padding(.top, 4)
        .padding(.bottom, 1)
    }

    private func submitReply() {
        let text = manager.draft(for: chat.id)
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        manager.notifyTyping(in: chat, typing: false)
        // Clear the draft right away so a second Return can never send the same text twice.
        manager.setDraft("", for: chat.id)
        Task { await manager.sendReply(to: chat, text: text) }
    }

    // MARK: File picker

    private func pickFiles() {
        let chat = chat
        let manager = manager
        let vm = vm

        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.message = "Choose files to send"
        panel.prompt = "Send"
        panel.level = .modalPanel

        // Keep the notch open while the panel is up, and bring the (accessory) app forward so the panel is usable.
        vm.setOmniaPopover("filePicker", active: true)
        NSApp.activate(ignoringOtherApps: true)
        panel.begin { response in
            let urls = panel.urls
            Task { @MainActor in
                vm.setOmniaPopover("filePicker", active: false)
                guard response == .OK else { return }
                for url in urls {
                    await manager.sendFile(to: chat, fileURL: url)
                }
            }
        }
    }

    // MARK: Drag and drop

    @ViewBuilder
    private var dropOverlay: some View {
        if isDropTargeted {
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.black.opacity(0.55))
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(
                        manager.accentColor.opacity(0.85),
                        style: StrokeStyle(lineWidth: 1.5, dash: [5, 4])
                    )
                Text("Drop file to send")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white)
            }
            .padding(2)
            .allowsHitTesting(false)
            .transition(.opacity)
        }
    }

    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        let fileProviders = providers.filter {
            $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier)
        }
        guard !fileProviders.isEmpty else { return false }

        // Keep the notch open while the drop is processed.
        vm.dropEvent = true

        let chat = chat
        let manager = manager
        for provider in fileProviders {
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                let url: URL?
                if let data = item as? Data {
                    url = URL(dataRepresentation: data, relativeTo: nil)
                } else if let direct = item as? URL {
                    url = direct
                } else if let nsurl = item as? NSURL {
                    url = nsurl as URL
                } else {
                    url = nil
                }
                guard let url else { return }
                Task { @MainActor in
                    await manager.sendFile(to: chat, fileURL: url)
                }
            }
        }
        return true
    }
}

// MARK: - Lightbox

/// Full-size image, or inline video / audio playback, over the conversation.
private struct OmniaLightboxView: View {
    let item: OmniaLightboxItem
    let manager: OmniaManager
    let onClose: () -> Void

    @State private var image: NSImage?
    @State private var player: AVPlayer?
    @State private var didFail = false

    var body: some View {
        ZStack {
            Color.black.opacity(0.88)
                .contentShape(Rectangle())
                .onTapGesture { onClose() }

            content
                .padding(18)

            VStack {
                HStack(spacing: 8) {
                    Spacer()
                    Button {
                        Task { await manager.openMediaExternally(mxc: item.mxc, fileName: item.fileName) }
                    } label: {
                        Image(systemName: "arrow.up.forward.app")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.85))
                            .frame(width: 24, height: 24)
                            .background(Circle().fill(Color.white.opacity(0.14)))
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .help("Open in the default app")
                    .accessibilityLabel("Open in the default app")

                    Button(action: onClose) {
                        Image(systemName: "xmark")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(.white.opacity(0.9))
                            .frame(width: 24, height: 24)
                            .background(Circle().fill(Color.white.opacity(0.14)))
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .keyboardShortcut(.cancelAction)
                    .help("Close (Esc)")
                    .accessibilityLabel("Close preview")
                }
                .padding(8)
                Spacer()
            }
        }
        .task(id: item.id) {
            await load()
        }
        .onDisappear {
            player?.pause()
            player = nil
        }
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder
    private var content: some View {
        if didFail {
            VStack(spacing: 6) {
                Image(systemName: "exclamationmark.triangle")
                    .font(.system(size: 18))
                Text("Couldn't load this file")
                    .font(.system(size: 11, weight: .medium))
            }
            .foregroundStyle(.white.opacity(0.7))
        } else {
            switch item.kind {
            case .image:
                if let shown = image ?? item.placeholder {
                    Image(nsImage: shown)
                        .resizable()
                        .scaledToFit()
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .overlay {
                            if image == nil {
                                ProgressView().controlSize(.small)
                            }
                        }
                        .accessibilityLabel(item.fileName ?? "Photo")
                } else {
                    ProgressView().controlSize(.small)
                }
            case .video, .audio:
                if let player {
                    let maxPlayerHeight: CGFloat = item.kind == .audio ? 60 : CGFloat.infinity
                    VideoPlayer(player: player)
                        .frame(maxHeight: maxPlayerHeight)
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .accessibilityLabel(item.fileName ?? (item.kind == .audio ? "Voice message" : "Video"))
                } else {
                    ProgressView().controlSize(.small)
                }
            }
        }
    }

    private func load() async {
        switch item.kind {
        case .image:
            if let loaded = await manager.loadFullImage(mxc: item.mxc, fileName: item.fileName) {
                image = loaded
            } else if item.placeholder == nil {
                didFail = true
            }
        case .video, .audio:
            let url = await manager.downloadMediaFile(mxc: item.mxc, fileName: item.fileName)
            // The download outlives this view: don't start playing once the lightbox has been closed.
            guard !Task.isCancelled else { return }
            if let url {
                let newPlayer = AVPlayer(url: url)
                player = newPlayer
                newPlayer.play()
            } else {
                didFail = true
            }
        }
    }
}

// MARK: - Header icon button

private struct OmniaHeaderIconButton: View {
    let systemName: String
    var tint: Color? = nil
    let help: String
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(tint ?? Color.white.opacity(isHovering ? 0.95 : 0.7))
                .frame(width: 22, height: 22)
                .background(
                    Circle().fill(Color.white.opacity(isHovering ? 0.12 : 0))
                )
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        .help(help)
        .accessibilityLabel(help)
    }
}

// MARK: - Snooze option row

private struct OmniaSnoozeOptionRow: View {
    let title: String
    let systemName: String
    var isDestructive: Bool = false
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: systemName)
                    .font(.system(size: 11))
                    .frame(width: 14)
                Text(title)
                    .font(.system(size: 12))
                Spacer(minLength: 0)
            }
            .foregroundStyle(isDestructive ? Color.red : Color.primary)
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(Color.primary.opacity(isHovering ? 0.1 : 0))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
    }
}

// MARK: - AppKit Input Field for the Non-Activating Notch Panel

/// A text field that works inside the notch's non-activating panel (it makes the panel key on click).
/// Single-line by default (chat search); `allowsMultiline` gives the composer Shift-Return for a new line
/// and Return to submit. `onPasteAttachment` lets ⌘V send an image or files from the pasteboard.
struct OmniaInputField: NSViewRepresentable {
    @Binding var text: String
    let placeholder: String
    let isComposing: Bool
    let accentColor: NSColor
    var allowsMultiline: Bool = false
    var fontSize: CGFloat = 11.5
    /// Change this value to ask the field to take keyboard focus.
    var focusToken: Int = 0
    /// Takes keyboard focus as soon as the field is shown.
    var focusesOnAppear: Bool = false
    var onTextChange: (String) -> Void = { _ in }
    var onSubmit: () -> Void = {}
    var onEscape: () -> Void = {}
    /// When `true` Esc is handled by `onEscape` without the field giving up focus (e.g. cancelling a reply).
    var keepsFocusOnEscape: () -> Bool = { false }
    var onFocusChange: (Bool) -> Void = { _ in }
    /// Returns `true` when it consumed ⌘V (it sent an attachment); `false` pastes normally.
    var onPasteAttachment: (() -> Bool)? = nil

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeNSView(context: Context) -> FocusableOmniaReplyField {
        let field = FocusableOmniaReplyField()
        field.delegate = context.coordinator
        field.isBordered = false
        field.isBezeled = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = NSFont.systemFont(ofSize: fontSize, weight: .regular)
        field.textColor = NSColor.white.withAlphaComponent(0.95)
        field.placeholderAttributedString = NSAttributedString(
            string: placeholder,
            attributes: [
                .foregroundColor: NSColor.white.withAlphaComponent(0.4),
                .font: NSFont.systemFont(ofSize: fontSize, weight: .regular),
            ]
        )
        if allowsMultiline {
            field.cell?.usesSingleLineMode = false
            field.cell?.wraps = true
            field.cell?.isScrollable = false
            field.lineBreakMode = .byWordWrapping
            field.maximumNumberOfLines = 0
        } else {
            field.cell?.usesSingleLineMode = true
            field.cell?.wraps = false
            field.cell?.isScrollable = true
        }
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.stringValue = text
        field.caretColor = accentColor
        field.onPasteAttachment = onPasteAttachment
        field.onFocusChange = { focused in
            context.coordinator.parent.onFocusChange(focused)
        }
        context.coordinator.lastFocusToken = focusToken
        if focusesOnAppear { focusSoon(field) }
        return field
    }

    /// The panel may still be opening: give it a moment before taking key status.
    private func focusSoon(_ field: FocusableOmniaReplyField) {
        Task { @MainActor [weak field] in
            try? await Task.sleep(for: .milliseconds(220))
            field?.focusInsideNotchPanel()
        }
    }

    func updateNSView(_ nsView: FocusableOmniaReplyField, context: Context) {
        context.coordinator.parent = self
        nsView.caretColor = accentColor
        nsView.onPasteAttachment = onPasteAttachment
        if nsView.stringValue != text {
            nsView.stringValue = text
        }
        if context.coordinator.lastIsComposing && !isComposing && nsView.currentEditor() != nil {
            nsView.blurInsideNotchPanel()
        }
        context.coordinator.lastIsComposing = isComposing

        if focusToken != context.coordinator.lastFocusToken {
            context.coordinator.lastFocusToken = focusToken
            focusSoon(nsView)
        }
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: OmniaInputField
        var lastIsComposing: Bool = false
        var lastFocusToken: Int = 0

        init(_ parent: OmniaInputField) {
            self.parent = parent
        }

        func controlTextDidChange(_ obj: Notification) {
            guard let field = obj.object as? NSTextField else { return }
            let newValue = field.stringValue
            if parent.text != newValue {
                parent.text = newValue
            }
            parent.onTextChange(newValue)
        }

        func controlTextDidBeginEditing(_ obj: Notification) {
            if let field = obj.object as? FocusableOmniaReplyField,
               let editor = field.currentEditor() as? NSTextView {
                editor.insertionPointColor = field.caretColor
            }
            parent.onFocusChange(true)
        }

        func controlTextDidEndEditing(_ obj: Notification) {
            parent.onFocusChange(false)
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            switch commandSelector {
            case #selector(NSResponder.insertNewline(_:)):
                // Shift-Return (multiline only) inserts a line break; plain Return submits.
                if parent.allowsMultiline, NSEvent.modifierFlags.contains(.shift) {
                    textView.insertNewlineIgnoringFieldEditor(nil)
                    return true
                }
                parent.onSubmit()
                return true
            case #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)),
                 #selector(NSResponder.insertLineBreak(_:)):
                // Option-Return / Control-Return / line break: also a new line in the multiline composer.
                if parent.allowsMultiline {
                    textView.insertNewlineIgnoringFieldEditor(nil)
                    return true
                }
                return false
            case #selector(NSResponder.cancelOperation(_:)):
                if !parent.keepsFocusOnEscape(), let field = control as? FocusableOmniaReplyField {
                    field.blurInsideNotchPanel()
                }
                parent.onEscape()
                return true
            default:
                return false
            }
        }
    }
}

final class FocusableOmniaReplyField: NSTextField {
    var onFocusChange: ((Bool) -> Void)?
    var onPasteAttachment: (() -> Bool)?
    var caretColor: NSColor = NSColor(red: 0.569, green: 0.443, blue: 0.976, alpha: 1.0)

    override func mouseDown(with event: NSEvent) {
        focusInsideNotchPanel()
        super.mouseDown(with: event)
    }

    /// ⌘V with an image or files on the pasteboard sends them instead of pasting text.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.type == .keyDown,
           event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
           event.charactersIgnoringModifiers?.lowercased() == "v",
           currentEditor() != nil,
           let onPasteAttachment,
           onPasteAttachment() {
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    @MainActor
    func focusInsideNotchPanel() {
        guard let window = self.window else { return }
        if let sky = window as? BoringNotchSkyLightWindow {
            sky.allowsKeyInput = true
        } else if let notch = window as? BoringNotchWindow {
            notch.allowsKeyInput = true
        }
        onFocusChange?(true)
        window.makeKey()
        window.makeFirstResponder(self)
        if let editor = currentEditor() as? NSTextView {
            editor.insertionPointColor = caretColor
        }
    }

    @MainActor
    func blurInsideNotchPanel() {
        guard let window = self.window else { return }
        if currentEditor() != nil {
            window.makeFirstResponder(nil)
        }
    }
}
