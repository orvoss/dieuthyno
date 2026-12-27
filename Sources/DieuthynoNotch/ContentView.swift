//
//  ContentView.swift
//  boringNotchApp
//
//  Created by Harsh Vardhan Goswami  on 02/08/24
//  Modified by Richard Kunkli on 24/08/2024.
//

import AVFoundation
import Combine
import Defaults
import KeyboardShortcuts
import SwiftUI
import SwiftUIIntrospect

@MainActor
struct ContentView: View {
    @EnvironmentObject var vm: BoringViewModel

    @ObservedObject var coordinator = BoringViewCoordinator.shared
    @ObservedObject var musicManager = MusicManager.shared
    @ObservedObject var aiUsageState = AIUsageManager.shared.closedNotchState
    @ObservedObject var omniaState = OmniaManager.shared.closedNotchState
    @ObservedObject var protonPassState = ProtonPassManager.shared.notchState
    @ObservedObject var maccyState = MaccyManager.shared.notchState
    @ObservedObject var dieuthynoState = DieuthynoManager.shared.notchState
    @ObservedObject var calendarManager = CalendarManager.shared
    @State private var hoverTask: Task<Void, Never>?
    @State private var isHovering: Bool = false
    @State private var anyDropDebounceTask: Task<Void, Never>?

    @State private var gestureProgress: CGFloat = .zero

    @State private var haptics: Bool = false

    @Namespace var albumArtNamespace

    @Default(.useMusicVisualizer) var useMusicVisualizer

    @Default(.showNotHumanFace) var showNotHumanFace
    @Default(.idleNotchAnimation) var idleNotchAnimation
    @Default(.enableAIUsage) var enableAIUsage
    @Default(.showAIUsageOnClosedNotch) var showAIUsageOnClosedNotch
    @Default(.aiUsageClosedNotchStyle) var aiUsageClosedNotchStyle
    @Default(.enableOmnia) var enableOmnia
    @Default(.omniaClosedNotchMode) var omniaClosedNotchMode
    @Default(.closedNotchDefaultView) var closedNotchDefaultView
    @Default(.closedNotchAllowMusicOverride) var closedNotchAllowMusicOverride

    // Shared interactive spring for movement/resizing to avoid conflicting animations
    private let animationSpring = Animation.interactiveSpring(response: 0.38, dampingFraction: 0.8, blendDuration: 0)

    private let extendedHoverPadding: CGFloat = 30
    private let zeroHeightHoverPadding: CGFloat = 10
    @Default(.extendHoverArea) var extendHoverArea

    /// Space below the notch that still counts as hovering it.
    private var hoverBottomPadding: CGFloat {
        if extendHoverArea && vm.notchState == .closed {
            return extendedHoverPadding
        }
        return vm.effectiveClosedNotchHeight == 0 ? zeroHeightHoverPadding : 0
    }

    private var topCornerRadius: CGFloat {
       ((vm.notchState == .open) && Defaults[.cornerRadiusScaling])
                ? cornerRadiusInsets.opened.top
                : cornerRadiusInsets.closed.top
    }

    private var currentNotchShape: NotchShape {
        let bottomRadius: CGFloat
        if vm.notchState == .open && Defaults[.cornerRadiusScaling] {
            bottomRadius = cornerRadiusInsets.opened.bottom
        } else if vm.notchState == .closed && isShowingClosedOmniaSneakPeek {
            bottomRadius = 18
        } else {
            bottomRadius = cornerRadiusInsets.closed.bottom
        }
        return NotchShape(
            topCornerRadius: topCornerRadius,
            bottomCornerRadius: bottomRadius
        )
    }

    private var effectiveIdleAnimation: IdleNotchAnimation {
        idleNotchAnimation ?? (showNotHumanFace ? .face : .none)
    }

    private var resolvedClosedNotchView: ClosedNotchResolvedView {
        ClosedNotchResolvedView.resolve(
            notchState: vm.notchState,
            hideOnClosed: vm.hideOnClosed,
            defaultView: closedNotchDefaultView,
            allowMusicOverride: closedNotchAllowMusicOverride,
            expandingView: coordinator.expandingView,
            showPowerStatusNotifications: Defaults[.showPowerStatusNotifications],
            sneakPeekState: coordinator.sneakPeek,
            inlineHUD: Defaults[.inlineHUD],
            dieuthynoHasActiveHUDToast: Defaults[.enableDieuthynoIntegration] && Defaults[.showDieuthynoHUDToasts] && dieuthynoState.activeHUDToast != nil,
            omniaShouldShowCall: omniaState.shouldShowCall,
            omniaHasActiveCall: omniaState.activeCallAlert != nil,
            omniaShouldShowSneakPeek: omniaState.shouldShowSneakPeek,
            omniaHasActiveSneakPeek: omniaState.activeSneakPeek != nil,
            isMusicActive: musicManager.isPlaying || !musicManager.isPlayerIdle,
            musicLiveActivityEnabled: coordinator.musicLiveActivityEnabled,
            enableAIUsage: enableAIUsage,
            showAIUsageOnClosedNotch: showAIUsageOnClosedNotch,
            aiUsageHasContent: aiUsageState.hasClosedNotchContent,
            enableOmnia: enableOmnia,
            omniaIsSignedIn: omniaState.isSignedIn,
            omniaClosedNotchMode: omniaClosedNotchMode,
            omniaUnreadCount: omniaState.unreadCount,
            idleAnimation: effectiveIdleAnimation
        )
    }

    private var isShowingClosedDieuthynoToast: Bool {
        resolvedClosedNotchView == .dieuthynoToast
    }

    private var isShowingClosedOmniaCall: Bool {
        resolvedClosedNotchView == .omniaCall
    }

    private var isShowingClosedOmniaSneakPeek: Bool {
        resolvedClosedNotchView == .omniaSneakPeek
    }

    private var isShowingClosedAIUsage: Bool {
        resolvedClosedNotchView == .aiUsage
    }

    private var isShowingClosedAIUsageWings: Bool {
        isShowingClosedAIUsage && aiUsageClosedNotchStyle == .wings
    }

    private var isShowingClosedOmniaUnread: Bool {
        resolvedClosedNotchView == .omniaUnread
    }

    private var isShowingClosedCatWings: Bool {
        resolvedClosedNotchView == .cat && vm.hasPhysicalNotch
    }

    private var currentOpenNotchWidth: CGFloat {
        switch coordinator.currentView {
        case .calendar:
            return calendarOpenNotchSize.width
        default:
            return openNotchSize.width
        }
    }

    private var currentOpenNotchHeight: CGFloat {
        switch coordinator.currentView {
        case .calendar:
            return calendarOpenNotchSize.height
        case .omnia:
            return maxOpenNotchHeight
        case .protonPass, .clipboard:
            return min(maxOpenNotchHeight, 288)
        case .aiUsage:
            let providers = aiUsageState.visibleProviders
            let count = max(1, providers.count)
            let extraRows = providers.filter { $0.tertiary != nil }.count
            let desired = 86 + CGFloat(count) * 62 + CGFloat(extraRows) * 17
            return min(maxOpenNotchHeight, max(vm.notchSize.height, desired))
        default:
            return vm.notchSize.height
        }
    }

    private var shouldPreventAutoClose: Bool {
        vm.isBatteryPopoverActive
            || vm.isUpdatePopoverActive
            || vm.isDieuthynoPopoverActive
            || vm.isOmniaPopoverActive
            || vm.isSearchFieldActive
            || SharingStateManager.shared.preventNotchClose
            || omniaState.isKeepingNotchOpen
            || protonPassState.isKeepingNotchOpen
            || maccyState.isKeepingNotchOpen
            || calendarManager.isKeepingNotchOpen
    }

    private var computedChinWidth: CGFloat {
        var chinWidth: CGFloat = vm.closedNotchSize.width

        switch resolvedClosedNotchView {
        case .batteryNotification:
            chinWidth = 640
        case .dieuthynoToast:
            chinWidth = max(chinWidth, 340)
        case .omniaCall:
            chinWidth += 68
        case .omniaSneakPeek:
            chinWidth = max(chinWidth + 152, 344)
        case .music:
            chinWidth += (2 * max(0, vm.effectiveClosedNotchHeight - 12) + 20)
        case .aiUsage:
            if aiUsageClosedNotchStyle == .wings {
                chinWidth += 56
            }
        case .omniaUnread:
            chinWidth += 60
        case .face:
            chinWidth += (2 * max(0, vm.effectiveClosedNotchHeight - 12) + 20)
        case .cat:
            if vm.hasPhysicalNotch {
                chinWidth += 68
            }
        case .inlineHUD, .none:
            break
        }

        return chinWidth
    }

    var body: some View {
        // Calculate scale based on gesture progress only
        let gestureScale: CGFloat = {
            guard gestureProgress != 0 else { return 1.0 }
            let scaleFactor = 1.0 + gestureProgress * 0.01
            return max(0.6, scaleFactor)
        }()
        
        ZStack(alignment: .top) {
            VStack(spacing: 0) {
                let mainLayout = NotchLayout()
                    .frame(alignment: .top)
                    .padding(
                        .horizontal,
                        vm.notchState == .open
                        ? Defaults[.cornerRadiusScaling]
                        ? (cornerRadiusInsets.opened.top) : (cornerRadiusInsets.opened.bottom)
                        : ((isShowingClosedAIUsageWings || isShowingClosedOmniaUnread || isShowingClosedOmniaCall || isShowingClosedOmniaSneakPeek || isShowingClosedCatWings) ? 13 : cornerRadiusInsets.closed.bottom)
                    )
                    .padding([.horizontal, .bottom], vm.notchState == .open ? 12 : 0)
                    .background(.black)
                    .clipShape(currentNotchShape)
                    .overlay(alignment: .top) {
                        Rectangle()
                            .fill(.black)
                            .frame(height: 1)
                            .padding(.horizontal, topCornerRadius)
                    }
                    .shadow(
                        color: ((vm.notchState == .open || isHovering) && Defaults[.enableShadow])
                            ? .black.opacity(0.7) : .clear, radius: Defaults[.cornerRadiusScaling] ? 6 : 4
                    )
                    .padding(.bottom, hoverBottomPadding)
                
                let interactiveLayout = mainLayout
                    .frame(
                        width: vm.notchState == .open ? currentOpenNotchWidth : nil,
                        height: vm.notchState == .open ? currentOpenNotchHeight : nil
                    )
                    .conditionalModifier(true) { view in
                        let openAnimation = Animation.spring(response: 0.42, dampingFraction: 0.8, blendDuration: 0)
                        let closeAnimation = Animation.spring(response: 0.45, dampingFraction: 1.0, blendDuration: 0)
                        
                        return view
                            .animation(vm.notchState == .open ? openAnimation : closeAnimation, value: vm.notchState)
                            .animation(.spring(response: 0.35, dampingFraction: 0.85), value: currentOpenNotchWidth)
                            .animation(.spring(response: 0.35, dampingFraction: 0.85), value: currentOpenNotchHeight)
                            .animation(.smooth, value: gestureProgress)
                    }
                    .contentShape(Rectangle())
                    .onHover { hovering in
                        handleHover(hovering)
                    }
                    .onTapGesture {
                        if isShowingClosedDieuthynoToast {
                            DieuthynoManager.shared.dismissHUDToast()
                            return
                        }
                        if isShowingClosedOmniaSneakPeek, let peek = omniaState.activeSneakPeek {
                            openOmniaChat(peek.roomID)
                            return
                        }
                        if isShowingClosedOmniaCall {
                            return
                        }
                        if isShowingClosedOmniaUnread {
                            coordinator.currentView = .omnia
                        } else if isShowingClosedAIUsage {
                            coordinator.currentView = .aiUsage
                        }
                        doOpen()
                    }
                    .conditionalModifier(Defaults[.enableGestures]) { view in
                        view
                            .panGesture(direction: .down) { translation, phase in
                                handleDownGesture(translation: translation, phase: phase)
                            }
                    }
                    .conditionalModifier(Defaults[.closeGestureEnabled] && Defaults[.enableGestures]) { view in
                        view
                            .panGesture(direction: .up) { translation, phase in
                                handleUpGesture(translation: translation, phase: phase)
                            }
                    }

                let notifiedLayout = interactiveLayout
                    .onReceive(NotificationCenter.default.publisher(for: .sharingDidFinish)) { _ in
                        scheduleAutoCloseIfNeeded(afterMs: 100)
                    }
                    .onReceive(NotificationCenter.default.publisher(for: .omniaDidClickOutside)) { _ in
                        if vm.notchState == .open && !isHovering && !shouldPreventAutoClose {
                            vm.close()
                        }
                    }
                    .onReceive(NotificationCenter.default.publisher(for: .protonPassRequestClose)) { _ in
                        if vm.notchState == .open {
                            withAnimation(animationSpring) {
                                isHovering = false
                            }
                            vm.close()
                        }
                    }
                    .onReceive(NotificationCenter.default.publisher(for: .omniaOpenNotchToChat)) { _ in
                        if vm.notchState == .closed {
                            doOpen()
                        }
                    }
                    .onChange(of: shouldPreventAutoClose) { _, preventing in
                        if !preventing {
                            scheduleAutoCloseIfNeeded(afterMs: 120)
                        }
                    }
                    .onChange(of: vm.notchState) { _, newState in
                        handleNotchStateChange(newState)
                    }
                    .onChange(of: coordinator.currentView) { _, newView in
                        handleCurrentViewChange(newView)
                    }

                notifiedLayout
                    .sensoryFeedback(.alignment, trigger: haptics)
                    .contextMenu {
                        Picker("Minimised View", selection: $closedNotchDefaultView) {
                            ForEach(ClosedNotchDefaultView.allCases) { option in
                                Text(option.displayName).tag(option)
                            }
                        }
                        Divider()
                        Button("Settings") {
                            DispatchQueue.main.async {
                                SettingsWindowController.shared.showWindow()
                            }
                        }
                        .keyboardShortcut(KeyEquivalent(","), modifiers: .command)
                    }
                    .onChange(of: closedNotchDefaultView) { _, newValue in
                        if newValue == .music && !coordinator.musicLiveActivityEnabled {
                            coordinator.musicLiveActivityEnabled = true
                        }
                    }
                if vm.chinHeight > 0 {
                    Rectangle()
                        .fill(Color.black.opacity(0.01))
                        .frame(width: computedChinWidth, height: vm.chinHeight)
                }
            }
        }
        .padding(.bottom, 8)
        .frame(maxWidth: windowSize.width, maxHeight: windowSize.height, alignment: .top)
        .compositingGroup()
        .scaleEffect(
            x: gestureScale,
            y: gestureScale,
            anchor: .top
        )
        .animation(.smooth, value: gestureProgress)
        .background(dragDetector)
        .preferredColorScheme(.dark)
        .environmentObject(vm)
        .onChange(of: vm.anyDropZoneTargeting) { _, isTargeted in
            anyDropDebounceTask?.cancel()

            if isTargeted {
                if vm.notchState == .closed {
                    coordinator.currentView = .shelf
                    doOpen()
                }
                return
            }

            anyDropDebounceTask = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(500))
                guard !Task.isCancelled else { return }

                if vm.dropEvent {
                    vm.dropEvent = false
                    return
                }

                vm.dropEvent = false
                if !SharingStateManager.shared.preventNotchClose && !omniaState.isKeepingNotchOpen && !calendarManager.isKeepingNotchOpen {
                    vm.close()
                }
            }
        }
    }

    @ViewBuilder
    func NotchLayout() -> some View {
        VStack(alignment: .leading) {
            VStack(alignment: .leading) {
                if coordinator.helloAnimationRunning {
                    Spacer()
                    HelloAnimation(onFinish: {
                        vm.closeHello()
                    }).frame(
                        width: getClosedNotchSize().width,
                        height: 80
                    )
                    .padding(.top, 40)
                    Spacer()
                } else {
                    if vm.notchState == .open {
                        BoringHeader()
                            .frame(height: max(24, vm.effectiveClosedNotchHeight))
                            .opacity(gestureProgress != 0 ? 1.0 - min(abs(gestureProgress) * 0.1, 0.3) : 1.0)
                    } else {
                        switch resolvedClosedNotchView {
                        case .batteryNotification:
                            BatteryNotificationClosedNotchView(
                                closedNotchWidth: vm.closedNotchSize.width,
                                closedNotchHeight: vm.effectiveClosedNotchHeight
                            )
                        case .inlineHUD:
                            InlineHUD(type: $coordinator.sneakPeek.type, value: $coordinator.sneakPeek.value, icon: $coordinator.sneakPeek.icon, hoverAnimation: $isHovering, gestureProgress: $gestureProgress)
                                .transition(.opacity)
                        case .dieuthynoToast:
                            if let toast = dieuthynoState.activeHUDToast {
                                DieuthynoClosedNotchHUDView(
                                    event: toast,
                                    closedNotchWidth: vm.closedNotchSize.width,
                                    closedNotchHeight: vm.effectiveClosedNotchHeight
                                )
                                .transition(.opacity)
                            } else {
                                Rectangle().fill(.clear).frame(width: vm.closedNotchSize.width - 20, height: vm.effectiveClosedNotchHeight)
                            }
                        case .omniaCall:
                            if let callAlert = omniaState.activeCallAlert {
                                OmniaClosedCallView(alert: callAlert)
                                    .frame(alignment: .center)
                                    .transition(.opacity)
                            } else {
                                Rectangle().fill(.clear).frame(width: vm.closedNotchSize.width - 20, height: vm.effectiveClosedNotchHeight)
                            }
                        case .omniaSneakPeek:
                            if let peekItem = omniaState.activeSneakPeek {
                                OmniaClosedSneakPeekView(item: peekItem)
                                    .frame(alignment: .center)
                                    .transition(.opacity)
                            } else {
                                Rectangle().fill(.clear).frame(width: vm.closedNotchSize.width - 20, height: vm.effectiveClosedNotchHeight)
                            }
                        case .music:
                            MusicLiveActivity()
                                .frame(alignment: .center)
                        case .aiUsage:
                            AIUsageClosedNotchView()
                                .frame(alignment: .center)
                        case .omniaUnread:
                            OmniaClosedUnreadWingsView()
                                .frame(alignment: .center)
                        case .face:
                            BoringFaceAnimation()
                        case .cat:
                            NotchCatClosedView()
                        case .none:
                            Rectangle().fill(.clear).frame(width: vm.closedNotchSize.width - 20, height: vm.effectiveClosedNotchHeight)
                        }
                    }

                      if coordinator.sneakPeek.show {
                          if (coordinator.sneakPeek.type != .music) && (coordinator.sneakPeek.type != .battery) && !Defaults[.inlineHUD] && vm.notchState == .closed {
                              SystemEventIndicatorModifier(
                                  eventType: $coordinator.sneakPeek.type,
                                  value: $coordinator.sneakPeek.value,
                                  icon: $coordinator.sneakPeek.icon,
                                  sendEventBack: { newVal in
                                      switch coordinator.sneakPeek.type {
                                      case .volume:
                                          VolumeManager.shared.setAbsolute(Float32(newVal))
                                      case .brightness:
                                          BrightnessManager.shared.setAbsolute(value: Float32(newVal))
                                      case .backlight:
                                          KeyboardBacklightManager.shared.setAbsolute(value: Float32(newVal))
                                      default:
                                          break
                                      }
                                  }
                              )
                              .padding(.bottom, 10)
                              .padding(.leading, 4)
                              .padding(.trailing, 8)
                          }
                          // Old sneak peek music
                          else if coordinator.sneakPeek.type == .music {
                              if vm.notchState == .closed && !vm.hideOnClosed && Defaults[.sneakPeekStyles] == .standard {
                                  HStack(alignment: .center) {
                                      Image(systemName: "music.note")
                                      GeometryReader { geo in
                                          let sneakPeekText = musicManager.artistName.isEmpty
                                              ? musicManager.songTitle
                                              : "\(musicManager.songTitle) - \(musicManager.artistName)"
                                          MarqueeText(.constant(sneakPeekText), textColor: Defaults[.playerColorTinting] ? Color(nsColor: musicManager.avgColor).ensureMinimumBrightness(factor: 0.6) : .gray, minDuration: 1, frameWidth: geo.size.width)
                                      }
                                  }
                                  .foregroundStyle(.gray)
                                  .padding(.bottom, 10)
                              }
                          }
                      }
                  }
              }
              .conditionalModifier((coordinator.sneakPeek.show && (coordinator.sneakPeek.type == .music) && vm.notchState == .closed && !vm.hideOnClosed && Defaults[.sneakPeekStyles] == .standard) || (coordinator.sneakPeek.show && (coordinator.sneakPeek.type != .music) && (vm.notchState == .closed))) { view in
                  view
                      .fixedSize()
              }
              .zIndex(2)
            if vm.notchState == .open {
                VStack {
                    switch coordinator.currentView {
                    case .home:
                        NotchHomeView(albumArtNamespace: albumArtNamespace)
                    case .shelf:
                        ShelfView()
                    case .calendar:
                        CalendarView()
                    case .clipboard:
                        MaccyView()
                    case .aiUsage:
                        AIUsageView()
                    case .omnia:
                        OmniaView()
                    case .protonPass:
                        ProtonPassView()
                    }
                }
                .transition(
                    .scale(scale: 0.8, anchor: .top)
                    .combined(with: .opacity)
                    .animation(.smooth(duration: 0.35))
                )
                .zIndex(1)
                .allowsHitTesting(vm.notchState == .open)
                .opacity(gestureProgress != 0 ? 1.0 - min(abs(gestureProgress) * 0.1, 0.3) : 1.0)
            }
        }
        .onDrop(of: [.fileURL, .url, .utf8PlainText, .plainText, .data], delegate: GeneralDropTargetDelegate(isTargeted: $vm.generalDropTargeting))
    }

    @ViewBuilder
    func BoringFaceAnimation() -> some View {
        HStack {
            HStack {
                Rectangle()
                    .fill(.clear)
                    .frame(
                        width: max(0, vm.effectiveClosedNotchHeight - 12),
                        height: max(0, vm.effectiveClosedNotchHeight - 12)
                    )
                Rectangle()
                    .fill(.black)
                    .frame(width: vm.closedNotchSize.width - 20)
                MinimalFaceFeatures()
            }
        }.frame(
            height: vm.effectiveClosedNotchHeight,
            alignment: .center
        )
    }

    @ViewBuilder
    func MusicLiveActivity() -> some View {
        HStack {
            Color.clear
                .overlay {
                    Image(nsImage: musicManager.albumArt)
                        .resizable()
                        .scaledToFill()
                }
                .clipShape(
                    RoundedRectangle(
                        cornerRadius: MusicPlayerImageSizes.cornerRadiusInset.closed)
                )
                .contentShape(
                    RoundedRectangle(
                        cornerRadius: MusicPlayerImageSizes.cornerRadiusInset.closed)
                )
                .matchedGeometryEffect(id: "albumArt", in: albumArtNamespace)
                .frame(
                    width: max(0, vm.effectiveClosedNotchHeight - 12),
                    height: max(0, vm.effectiveClosedNotchHeight - 12)
                )

            Rectangle()
                .fill(.black)
                .overlay(
                    HStack(alignment: .top) {
                        if coordinator.expandingView.show
                            && coordinator.expandingView.type == .music
                        {
                            MarqueeText(
                                .constant(musicManager.songTitle),
                                textColor: Defaults[.coloredSpectrogram]
                                    ? Color(nsColor: musicManager.avgColor) : Color.gray,
                                minDuration: 0.4,
                                frameWidth: 100
                            )
                            .opacity(
                                (coordinator.expandingView.show
                                    && Defaults[.sneakPeekStyles] == .inline)
                                    ? 1 : 0
                            )
                            Spacer(minLength: vm.closedNotchSize.width)
                            // Song Artist
                            Text(musicManager.artistName)
                                .lineLimit(1)
                                .truncationMode(.tail)
                                .foregroundStyle(
                                    Defaults[.coloredSpectrogram]
                                        ? Color(nsColor: musicManager.avgColor)
                                        : Color.gray
                                )
                                .opacity(
                                    (coordinator.expandingView.show
                                        && coordinator.expandingView.type == .music
                                        && Defaults[.sneakPeekStyles] == .inline)
                                        ? 1 : 0
                                )
                        }
                    }
                )
                .frame(
                    width: (coordinator.expandingView.show
                        && coordinator.expandingView.type == .music
                        && Defaults[.sneakPeekStyles] == .inline)
                        ? 380
                        : vm.closedNotchSize.width
                            + -cornerRadiusInsets.closed.top
                )

            HStack {
                if useMusicVisualizer {
                    Rectangle()
                        .fill(
                            Defaults[.coloredSpectrogram]
                                ? Color(nsColor: musicManager.avgColor).gradient
                                : Color.gray.gradient
                        )
                        .frame(width: 50, alignment: .center)
                        .matchedGeometryEffect(id: "spectrum", in: albumArtNamespace)
                        .mask {
                            AudioSpectrumView(isPlaying: $musicManager.isPlaying)
                                .frame(width: 16, height: 12)
                        }
                } else {
                    LottieAnimationContainer()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(
                width: max(
                    0,
                    vm.effectiveClosedNotchHeight - 12
                        + gestureProgress / 2
                ),
                height: max(
                    0,
                    vm.effectiveClosedNotchHeight - 12
                ),
                alignment: .center
            )
        }
        .frame(
            height: vm.effectiveClosedNotchHeight,
            alignment: .center
        )
    }

    @ViewBuilder
    var dragDetector: some View {
        if Defaults[.boringShelf] && vm.notchState == .closed {
            Color.clear
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
        .onDrop(of: [.fileURL, .url, .utf8PlainText, .plainText, .data], isTargeted: $vm.dragDetectorTargeting) { providers in
            vm.dropEvent = true
            ShelfStateViewModel.shared.load(providers)
            return true
        }
        } else {
            EmptyView()
        }
    }

    private func doOpen() {
        withAnimation(animationSpring) {
            vm.open()
        }
    }

    private func scheduleAutoCloseIfNeeded(afterMs milliseconds: Int) {
        guard vm.notchState == .open, !isHovering, !shouldPreventAutoClose else { return }
        hoverTask?.cancel()
        hoverTask = Task {
            try? await Task.sleep(for: .milliseconds(milliseconds))
            guard !Task.isCancelled else { return }
            await MainActor.run {
                if !self.isHovering && self.vm.notchState == .open && !self.shouldPreventAutoClose {
                    self.vm.close()
                }
            }
        }
    }

    private func handleNotchStateChange(_ newState: NotchState) {
        if newState == .closed && isHovering {
            withAnimation {
                isHovering = false
            }
        }
        if newState == .closed && omniaState.isKeepingNotchOpen {
            OmniaManager.shared.endComposing()
        }
        if newState == .closed && calendarManager.isKeepingNotchOpen {
            calendarManager.endEditing()
        }
        if newState == .open {
            DieuthynoManager.shared.dismissHUDToast()
        }
        if newState == .open && coordinator.currentView == .aiUsage {
            AIUsageManager.shared.refreshIfStale(tabOpening: true)
        }
        if newState == .open && coordinator.currentView == .calendar {
            calendarManager.handleTabOpened()
        }
        syncOmniaKeyInputAvailability()
    }

    private func handleCurrentViewChange(_ newView: NotchViews) {
        if newView != .omnia && omniaState.isKeepingNotchOpen {
            OmniaManager.shared.endComposing()
        }
        if newView != .calendar && calendarManager.isKeepingNotchOpen {
            calendarManager.endEditing()
        }
        if newView != .protonPass {
            ProtonPassManager.shared.handleTabHidden()
            if protonPassState.isKeepingNotchOpen {
                ProtonPassManager.shared.cancelKeepOpen()
            }
        }
        if newView == .aiUsage && vm.notchState == .open {
            AIUsageManager.shared.refreshIfStale(tabOpening: true)
        }
        if newView == .calendar && vm.notchState == .open {
            calendarManager.handleTabOpened()
        }
        syncOmniaKeyInputAvailability()
    }

    private func openOmniaChat(_ roomID: String) {
        OmniaManager.shared.dismissSneakPeek()
        OmniaManager.shared.selectChat(roomID)
        coordinator.currentView = .omnia
        doOpen()
    }

    private func syncOmniaKeyInputAvailability() {
        // Proton Pass toggles allowsKeyInput dynamically (only while searching/unlocking,
        // disabled immediately after copying so copy-box clicks never steal browser focus).
        if vm.notchState == .open && coordinator.currentView == .protonPass {
            return
        }
        let allow = (vm.notchState == .open && (coordinator.currentView == .omnia || coordinator.currentView == .clipboard || coordinator.currentView == .calendar))
            || omniaState.isKeepingNotchOpen
            || maccyState.isKeepingNotchOpen
            || calendarManager.isKeepingNotchOpen
        NotificationCenter.default.post(
            name: .omniaKeyInputChanged,
            object: nil,
            userInfo: ["enabled": allow]
        )
    }

    // MARK: - Hover Management

    private func handleHover(_ hovering: Bool) {
        if coordinator.firstLaunch { return }
        hoverTask?.cancel()
        
        if hovering {
            withAnimation(animationSpring) {
                isHovering = true
            }
            
            if vm.notchState == .closed && Defaults[.enableHaptics] {
                haptics.toggle()
            }
            
            guard vm.notchState == .closed,
                  !coordinator.sneakPeek.show,
                  !isShowingClosedOmniaSneakPeek,
                  !isShowingClosedOmniaCall,
                  Defaults[.openNotchOnHover] else { return }
            
            hoverTask = Task {
                try? await Task.sleep(for: .seconds(Defaults[.minimumHoverDuration]))
                guard !Task.isCancelled else { return }
                
                await MainActor.run {
                    guard self.vm.notchState == .closed,
                          self.isHovering,
                          !self.coordinator.sneakPeek.show,
                          !self.isShowingClosedOmniaSneakPeek,
                          !self.isShowingClosedOmniaCall else { return }
                    
                    self.doOpen()
                }
            }
        } else {
            hoverTask = Task {
                try? await Task.sleep(for: .milliseconds(100))
                guard !Task.isCancelled else { return }
                
                await MainActor.run {
                    withAnimation(animationSpring) {
                        self.isHovering = false
                    }
                    
                    if self.vm.notchState == .open && !self.shouldPreventAutoClose {
                        self.vm.close()
                    }
                }
            }
        }
    }

    // MARK: - Gesture Handling

    private func handleDownGesture(translation: CGFloat, phase: NSEvent.Phase) {
        guard vm.notchState == .closed else { return }

        if phase == .ended {
            withAnimation(animationSpring) { gestureProgress = .zero }
            return
        }

        withAnimation(animationSpring) {
            gestureProgress = (translation / Defaults[.gestureSensitivity]) * 20
        }

        if translation > Defaults[.gestureSensitivity] {
            if Defaults[.enableHaptics] {
                haptics.toggle()
            }
            withAnimation(animationSpring) {
                gestureProgress = .zero
            }
            doOpen()
        }
    }

    private func handleUpGesture(translation: CGFloat, phase: NSEvent.Phase) {
        guard vm.notchState == .open && !vm.isHoveringCalendar else { return }

        withAnimation(animationSpring) {
            gestureProgress = (translation / Defaults[.gestureSensitivity]) * -20
        }

        if phase == .ended {
            withAnimation(animationSpring) {
                gestureProgress = .zero
            }
        }

        if translation > Defaults[.gestureSensitivity] {
            withAnimation(animationSpring) {
                isHovering = false
            }
            if !SharingStateManager.shared.preventNotchClose && !omniaState.isKeepingNotchOpen && !calendarManager.isKeepingNotchOpen {
                ProtonPassManager.shared.cancelKeepOpen()
                gestureProgress = .zero
                vm.close()
            }

            if Defaults[.enableHaptics] {
                haptics.toggle()
            }
        }
    }
}

enum ClosedNotchResolvedView: Equatable {
    case none
    case batteryNotification
    case inlineHUD
    case dieuthynoToast
    case omniaCall
    case omniaSneakPeek
    case music
    case aiUsage
    case omniaUnread
    case face
    case cat

    static func resolve(
        notchState: NotchState,
        hideOnClosed: Bool,
        defaultView: ClosedNotchDefaultView,
        allowMusicOverride: Bool,
        expandingView: ExpandedItem,
        showPowerStatusNotifications: Bool,
        sneakPeekState: sneakPeek,
        inlineHUD: Bool,
        dieuthynoHasActiveHUDToast: Bool = false,
        omniaShouldShowCall: Bool,
        omniaHasActiveCall: Bool,
        omniaShouldShowSneakPeek: Bool,
        omniaHasActiveSneakPeek: Bool,
        isMusicActive: Bool,
        musicLiveActivityEnabled: Bool,
        enableAIUsage: Bool,
        showAIUsageOnClosedNotch: Bool,
        aiUsageHasContent: Bool,
        enableOmnia: Bool,
        omniaIsSignedIn: Bool,
        omniaClosedNotchMode: OmniaClosedNotchMode,
        omniaUnreadCount: Int,
        idleAnimation: IdleNotchAnimation
    ) -> ClosedNotchResolvedView {
        guard notchState == .closed else { return .none }

        if expandingView.type == .battery && expandingView.show && showPowerStatusNotifications {
            return .batteryNotification
        }

        if sneakPeekState.show && inlineHUD && sneakPeekState.type != .music && sneakPeekState.type != .battery {
            return .inlineHUD
        }

        if dieuthynoHasActiveHUDToast {
            return .dieuthynoToast
        }

        guard !hideOnClosed else { return .none }

        if omniaShouldShowCall && omniaHasActiveCall {
            return .omniaCall
        }

        if !expandingView.show && omniaShouldShowSneakPeek && omniaHasActiveSneakPeek {
            return .omniaSneakPeek
        }

        if expandingView.show && expandingView.type == .music && isMusicActive && (musicLiveActivityEnabled || defaultView == .music) {
            return .music
        }

        if expandingView.show {
            return .none
        }

        let canShowMusic = isMusicActive && musicLiveActivityEnabled
        let canShowAIUsageData = enableAIUsage && aiUsageHasContent
        let canShowOmniaUnreadData = enableOmnia && omniaIsSignedIn && omniaUnreadCount > 0

        switch defaultView {
        case .automatic:
            if canShowMusic {
                return .music
            }
            if canShowAIUsageData && showAIUsageOnClosedNotch {
                return .aiUsage
            }
            if canShowOmniaUnreadData && omniaClosedNotchMode == .unreadWhenIdle {
                return .omniaUnread
            }
            switch idleAnimation {
            case .face:
                return .face
            case .cat:
                return .cat
            case .none:
                return .none
            }

        case .music:
            return isMusicActive ? .music : .none

        case .aiUsage:
            if allowMusicOverride && canShowMusic {
                return .music
            }
            return canShowAIUsageData ? .aiUsage : .none

        case .omnia:
            if allowMusicOverride && canShowMusic {
                return .music
            }
            return canShowOmniaUnreadData ? .omniaUnread : .none

        case .face:
            if allowMusicOverride && canShowMusic {
                return .music
            }
            return .face

        case .cat:
            if allowMusicOverride && canShowMusic {
                return .music
            }
            return .cat

        case .none:
            return .none
        }
    }
}

private struct BatteryNotificationClosedNotchView: View {
    @ObservedObject var batteryModel = BatteryStatusViewModel.shared
    @ObservedObject var dieuthynoManager = DieuthynoManager.shared
    let closedNotchWidth: CGFloat
    let closedNotchHeight: CGFloat

    private var resolvedStatusText: String {
        if let override = dieuthynoManager.activeBatteryLimit?.closedNotchBatteryStatusOverride(
            isPluggedIn: batteryModel.isPluggedIn,
            isCharging: batteryModel.isCharging
        ) {
            return override
        }
        return batteryModel.statusText
    }

    var body: some View {
        HStack(spacing: 0) {
            HStack {
                Text(resolvedStatusText)
                    .font(.subheadline)
                    .foregroundStyle(.white)
                    .lineLimit(1)
            }

            Rectangle()
                .fill(.black)
                .frame(width: closedNotchWidth + 10)

            HStack {
                BoringBatteryView(
                    batteryWidth: 30,
                    isCharging: batteryModel.isCharging,
                    isInLowPowerMode: batteryModel.isInLowPowerMode,
                    isPluggedIn: batteryModel.isPluggedIn,
                    levelBattery: batteryModel.levelBattery,
                    isForNotification: true
                )
            }
            .frame(width: 76, alignment: .trailing)
        }
        .frame(height: closedNotchHeight, alignment: .center)
    }
}

struct FullScreenDropDelegate: DropDelegate {
    @Binding var isTargeted: Bool
    let onDrop: () -> Void

    func dropEntered(info _: DropInfo) {
        isTargeted = true
    }

    func dropExited(info _: DropInfo) {
        isTargeted = false
    }

    func performDrop(info _: DropInfo) -> Bool {
        isTargeted = false
        onDrop()
        return true
    }

}

struct GeneralDropTargetDelegate: DropDelegate {
    @Binding var isTargeted: Bool

    func dropEntered(info: DropInfo) {
        isTargeted = true
    }

    func dropExited(info: DropInfo) {
        isTargeted = false
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        return DropProposal(operation: .cancel)
    }

    func performDrop(info: DropInfo) -> Bool {
        return false
    }
}

#Preview {
    let vm = BoringViewModel()
    vm.open()
    return ContentView()
        .environmentObject(vm)
        .frame(width: vm.notchSize.width, height: vm.notchSize.height)
}
