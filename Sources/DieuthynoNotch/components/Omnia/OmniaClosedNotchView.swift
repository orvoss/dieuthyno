//
//  OmniaClosedNotchView.swift
//  boringNotch
//
//  Closed-notch (Dynamic Island style) views for the omnia integration: the live call banner,
//  the transient message / verification code sneak peek, and the idle unread wings.
//
//  Geometry matches AIUsageClosedNotchView: the top row lines up with the physical camera notch
//  (closedNotchSize.width - 20 so NotchShape's vertical walls sit flush with the notch edges),
//  and banner content sits in a slim strip directly below it.
//
//  Security: never log message content or verification codes.
//

import AppKit
import Defaults
import SwiftUI

// MARK: - Live Call Banner

struct OmniaClosedCallView: View {
    let alert: OmniaCallAlert

    @EnvironmentObject var vm: BoringViewModel
    /// Actions only: `alert` is passed in, so there is nothing to observe on the manager.
    private let manager = OmniaManager.shared

    @State private var pulse = false

    private let wingWidth: CGFloat = 26
    private let callGreen = Color(red: 0.19, green: 0.82, blue: 0.35)

    var body: some View {
        VStack(spacing: 0) {
            topRow
            strip
        }
        .onAppear { updatePulse(alert.isRinging) }
        .onChange(of: alert.isRinging) { _, ringing in
            updatePulse(ringing)
        }
    }

    // MARK: Top row (aligned with the physical notch)

    private var topRow: some View {
        HStack(spacing: 0) {
            leftWing
                .frame(width: wingWidth, height: vm.effectiveClosedNotchHeight, alignment: .center)

            Rectangle()
                .fill(.black)
                .frame(width: max(0, vm.closedNotchSize.width))

            rightWing
                .frame(width: wingWidth, height: vm.effectiveClosedNotchHeight, alignment: .center)
        }
        .frame(height: vm.effectiveClosedNotchHeight, alignment: .center)
    }

    private var leftWing: some View {
        Image(systemName: alert.isRinging ? "phone.fill.arrow.down.left" : "phone.fill")
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(callGreen)
            .scaleEffect(alert.isRinging && pulse ? 1.14 : 1.0)
            .opacity(alert.isRinging && pulse ? 0.7 : 1.0)
            .accessibilityLabel(alert.isRinging ? "Incoming call" : "On call")
    }

    @ViewBuilder
    private var rightWing: some View {
        if alert.isRinging {
            ZStack {
                Circle()
                    .stroke(callGreen.opacity(pulse ? 0 : 0.55), lineWidth: 1.5)
                    .frame(width: 14, height: 14)
                    .scaleEffect(pulse ? 1.5 : 0.8)
                Circle()
                    .fill(callGreen)
                    .frame(width: 6, height: 6)
            }
        } else {
            HStack(spacing: 2) {
                ForEach(0..<3, id: \.self) { index in
                    Capsule()
                        .fill(callGreen)
                        .frame(width: 2.5, height: pulse ? barHeights[index].0 : barHeights[index].1)
                        .animation(
                            .easeInOut(duration: 0.55)
                                .repeatForever(autoreverses: true)
                                .delay(Double(index) * 0.15),
                            value: pulse
                        )
                }
            }
        }
    }

    /// (expanded, collapsed) heights for the three on-call bars.
    private let barHeights: [(CGFloat, CGFloat)] = [(10, 4), (13, 5), (8, 4)]

    // MARK: Strip (below the notch)

    private var strip: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text(alert.callerName)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)

                // The phone number, unless the caller name already is the number.
                if let number = displayNumber {
                    Text(number)
                        .font(.system(size: 10, weight: .medium, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.7))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .accessibilityLabel("Number \(number)")
                }

                Text(subtitle)
                    .font(.system(size: 10))
                    .foregroundStyle(callGreen.opacity(0.9))
                    .lineLimit(1)
            }

            Spacer(minLength: 4)

            Button {
                manager.dismissCallAlert()
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 14))
                    .foregroundStyle(.white.opacity(0.45))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Dismiss call")
        }
        .padding(.horizontal, 10)
        .padding(.top, 2)
        .padding(.bottom, 7)
        .frame(width: max(0, vm.closedNotchSize.width) + wingWidth * 2)
    }

    private var subtitle: String {
        alert.app ?? alert.deviceName ?? (alert.isRinging ? "Incoming call" : "On call")
    }

    private var displayNumber: String? {
        guard let number = alert.number?.trimmingCharacters(in: .whitespacesAndNewlines),
              !number.isEmpty,
              number != alert.callerName else { return nil }
        return number
    }

    // MARK: Animation

    private func updatePulse(_ ringing: Bool) {
        pulse = false
        // Restart the repeating animation on the next runloop turn so a state change re-triggers it.
        DispatchQueue.main.async {
            withAnimation(
                .easeInOut(duration: ringing ? 0.8 : 0.55).repeatForever(autoreverses: true)
            ) {
                pulse = true
            }
        }
    }
}

// MARK: - Sneak Peek Banner

struct OmniaClosedSneakPeekView: View {
    let item: OmniaSneakPeekItem

    @EnvironmentObject var vm: BoringViewModel
    /// Actions only; state comes from the small closed-notch slice.
    private let manager = OmniaManager.shared
    @ObservedObject private var state = OmniaManager.shared.closedNotchState
    @Default(.omniaHidePreviewText) var hidePreviewText
    @Default(.omniaShow2FABanner) var show2FABanner

    @State private var isHoveringReply = false
    @State private var isHoveringCopy = false
    @State private var isHoveringDismiss = false

    private let wingWidth: CGFloat = 76
    private let minCardWidth: CGFloat = 344
    private let copiedGreen = Color(red: 0.19, green: 0.78, blue: 0.35)

    private var isShowing2FA: Bool {
        item.verificationCode != nil && show2FABanner
    }

    private var notchWidth: CGFloat {
        max(0, vm.closedNotchSize.width)
    }

    private var contentWidth: CGFloat {
        max(notchWidth + wingWidth * 2, minCardWidth)
    }

    private var effectiveWingWidth: CGFloat {
        max(wingWidth, (contentWidth - notchWidth) / 2)
    }

    var body: some View {
        VStack(spacing: 0) {
            topRow
            card
        }
        .onHover { hovering in
            manager.setSneakPeekHovered(hovering)
        }
    }

    // MARK: Top row

    @ViewBuilder
    private var topRow: some View {
        if vm.hasPhysicalNotch {
            HStack(spacing: 0) {
                leftBadge
                    .padding(.leading, 2)
                    .frame(width: effectiveWingWidth, height: vm.effectiveClosedNotchHeight, alignment: .leading)

                Rectangle()
                    .fill(.black)
                    .frame(width: notchWidth)

                rightMeta
                    .padding(.trailing, 2)
                    .frame(width: effectiveWingWidth, height: vm.effectiveClosedNotchHeight, alignment: .trailing)
            }
            .frame(height: vm.effectiveClosedNotchHeight, alignment: .center)
        } else {
            HStack(spacing: 6) {
                leftBadge
                Spacer(minLength: 8)
                rightMeta
            }
            .padding(.horizontal, 4)
            .frame(width: contentWidth, height: 22, alignment: .center)
        }
    }

    @ViewBuilder
    private var leftBadge: some View {
        if isShowing2FA {
            HStack(spacing: 4) {
                Image(systemName: "key.fill")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(state.accentColor)
                Text("2FA Code")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.88))
                    .lineLimit(1)
            }
        } else if let network = item.network {
            HStack(spacing: 4) {
                OmniaNetworkBadgeView(network: network, size: 13, outlined: false)
                Text(network.displayName)
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.82))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        } else {
            HStack(spacing: 4) {
                OmniaLogoIcon(size: 12, color: state.accentColor)
                Text("omnia")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.82))
                    .lineLimit(1)
            }
        }
    }

    private var rightMeta: some View {
        HStack(spacing: 6) {
            Text("now")
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.white.opacity(0.45))
                .lineLimit(1)

            Button {
                manager.dismissSneakPeek()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 8.5, weight: .bold))
                    .foregroundStyle(.white.opacity(isHoveringDismiss ? 0.9 : 0.58))
                    .frame(width: 17, height: 17)
                    .background(
                        Circle().fill(Color.white.opacity(isHoveringDismiss ? 0.18 : 0.10))
                    )
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .onHover { isHoveringDismiss = $0 }
            .accessibilityLabel("Dismiss notification")
            .help("Dismiss")
        }
    }

    // MARK: Card

    private var avatar: some View {
        OmniaAvatarView(
            name: item.chatName,
            image: state.sneakPeekAvatar,
            networks: item.network.map { [$0] } ?? [],
            size: 32,
            badgeOutlineColor: Color(white: 0.08)
        )
    }

    private var card: some View {
        Group {
            if let code = item.verificationCode, show2FABanner {
                codeCard(code: code)
            } else {
                messageCard
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 9)
        .frame(width: contentWidth)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.white.opacity(0.065))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.white.opacity(0.09), lineWidth: 0.5)
        )
        .padding(.top, 2)
        .padding(.bottom, 10)
        .contentShape(Rectangle())
    }

    // MARK: Verification code

    private func codeCard(code: String) -> some View {
        let copied = state.copiedCode == code

        return HStack(alignment: .center, spacing: 10) {
            avatar

            VStack(alignment: .leading, spacing: 2) {
                Text(item.chatName)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .truncationMode(.tail)

                Text("Verification code")
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.62))
                    .lineLimit(1)
            }

            Spacer(minLength: 4)

            Button {
                manager.copyVerificationCode(code, roomID: item.roomID)
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: copied ? "checkmark" : "key.fill")
                        .font(.system(size: 10, weight: .bold))

                    Text(code)
                        .font(.system(size: 13, weight: .bold, design: .monospaced))
                        .tracking(0.6)
                        .lineLimit(1)

                    Text(copied ? "Copied" : "Copy")
                        .font(.system(size: 10.5, weight: .semibold))
                        .opacity(0.88)
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 11)
                .padding(.vertical, 6)
                .background(
                    Capsule()
                        .fill(copied ? copiedGreen : state.accentColor)
                        .overlay(
                            Capsule().fill(Color.white.opacity(isHoveringCopy ? 0.14 : 0))
                        )
                )
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .onHover { isHoveringCopy = $0 }
            .accessibilityLabel(copied ? "Copied verification code" : "Copy verification code \(code)")
            .help("Copy verification code")
        }
    }

    // MARK: Regular message

    private var messageCard: some View {
        HStack(alignment: .center, spacing: 10) {
            avatar

            VStack(alignment: .leading, spacing: 2.5) {
                HStack(spacing: 4) {
                    Text(item.chatName)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .truncationMode(.tail)

                    if let sender = item.senderName, !sender.isEmpty {
                        Text("· \(sender)")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.white.opacity(0.55))
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .layoutPriority(-1)
                    }
                }

                if hidePreviewText {
                    HStack(spacing: 4) {
                        Image(systemName: "lock.fill")
                            .font(.system(size: 9.5, weight: .medium))
                            .foregroundStyle(.white.opacity(0.55))
                        Text("New message")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.white.opacity(0.68))
                            .lineLimit(1)
                    }
                } else {
                    Text(item.preview)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.white.opacity(0.84))
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Spacer(minLength: 4)

            Button {
                openChatToReply()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "arrowshape.turn.up.left.fill")
                        .font(.system(size: 9.5, weight: .semibold))
                    Text("Reply")
                        .font(.system(size: 11, weight: .semibold))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 10)
                .padding(.vertical, 5.5)
                .background(
                    Capsule()
                        .fill(state.accentColor)
                        .overlay(
                            Capsule().fill(Color.white.opacity(isHoveringReply ? 0.14 : 0))
                        )
                )
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .onHover { isHoveringReply = $0 }
            .accessibilityLabel("Reply to \(item.chatName)")
            .help("Open this chat and reply")
        }
    }

    /// Opens the notch straight into this chat with the composer focused.
    private func openChatToReply() {
        manager.openChatInNotch(roomID: item.roomID, focusComposer: true)
        withAnimation(.spring(response: 0.38, dampingFraction: 0.8)) {
            vm.open()
        }
    }
}

// MARK: - Idle Unread Wings

struct OmniaClosedUnreadWingsView: View {
    @EnvironmentObject var vm: BoringViewModel
    /// Observes only the small closed-notch slice, so sync traffic never re-renders the idle notch.
    @ObservedObject private var state = OmniaManager.shared.closedNotchState

    var body: some View {
        let wingWidth: CGFloat = 24
        let sideHeight = max(20, vm.effectiveClosedNotchHeight - 4)
        // closedNotchSize.width is the hardware aux-area gap + 4pt, giving ~2pt inner buffer
        // per side beside the physical notch while keeping the overall width compact.
        let centerSpacerWidth = max(0, vm.closedNotchSize.width)
        let accent = state.accentColor
        let count = state.unreadCount
        let countText = count > 99 ? "99+" : "\(count)"

        HStack(spacing: 0) {
            OmniaLogoIcon(size: 11, color: accent)
                .frame(width: wingWidth, height: sideHeight, alignment: .center)

            Rectangle()
                .fill(.black)
                .frame(width: centerSpacerWidth)

            Text(countText)
                .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                .foregroundStyle(accent)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .padding(.horizontal, 3)
                .frame(minWidth: 14, maxWidth: wingWidth - 2, minHeight: 14)
                .background(Capsule().fill(accent.opacity(0.22)))
                .overlay(Capsule().strokeBorder(accent.opacity(0.35), lineWidth: 0.5))
                .frame(width: wingWidth, height: sideHeight, alignment: .center)
                .accessibilityLabel("\(count) unread")
        }
        .frame(height: vm.effectiveClosedNotchHeight, alignment: .center)
    }
}
