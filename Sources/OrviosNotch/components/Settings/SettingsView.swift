//
//  SettingsView.swift
//  boringNotch
//
//  Created by Richard Kunkli on 07/08/2024.
//

import AVFoundation
import Defaults
import EventKit
import KeyboardShortcuts
import SwiftUI
import SwiftUIIntrospect

struct SettingsView: View {
    @State private var selectedTab = "General"
    @State private var accentColorUpdateTrigger = UUID()

    init() {}

    var body: some View {
        NavigationSplitView {
            List(selection: $selectedTab) {
                NavigationLink(value: "General") {
                    Label("General", systemImage: "gear")
                }
                NavigationLink(value: "Appearance") {
                    Label("Appearance", systemImage: "eye")
                }
                NavigationLink(value: "Media") {
                    Label("Media", systemImage: "play.laptopcomputer")
                }
                NavigationLink(value: "Calendar") {
                    Label("Calendar", systemImage: "calendar")
                }
                NavigationLink(value: "HUD") {
                    Label("HUDs", systemImage: "dial.medium.fill")
                }
                NavigationLink(value: "Battery") {
                    Label("Battery", systemImage: "battery.100.bolt")
                }
//                NavigationLink(value: "Downloads") {
//                    Label("Downloads", systemImage: "square.and.arrow.down")
//                }
                NavigationLink(value: "Shelf") {
                    Label("Shelf", systemImage: "books.vertical")
                }
                NavigationLink(value: "Clipboard") {
                    Label("Maccy", systemImage: "doc.on.clipboard")
                }
                NavigationLink(value: "AIUsage") {
                    Label("AI Usage", systemImage: "chart.bar.fill")
                }
                NavigationLink(value: "omnia") {
                    Label {
                        Text("omnia")
                    } icon: {
                        OmniaLogoIcon(size: 13, color: OmniaBrand.purple)
                    }
                }
                NavigationLink(value: "ProtonPass") {
                    Label("Proton Pass", systemImage: "key.fill")
                }
                NavigationLink(value: "orvios") {
                    Label("orvios", systemImage: "square.grid.2x2")
                }
                NavigationLink(value: "Shortcuts") {
                    Label("Shortcuts", systemImage: "keyboard")
                }
                // NavigationLink(value: "Extensions") {
                //     Label("Extensions", systemImage: "puzzlepiece.extension")
                // }
                NavigationLink(value: "Advanced") {
                    Label("Advanced", systemImage: "gearshape.2")
                }
                NavigationLink(value: "About") {
                    Label("About", systemImage: "info.circle")
                }
            }
            .listStyle(SidebarListStyle())
            .tint(.effectiveAccent)
            .toolbar(removing: .sidebarToggle)
            .navigationSplitViewColumnWidth(200)
        } detail: {
            Group {
                switch selectedTab {
                case "General":
                    GeneralSettings()
                case "Appearance":
                    Appearance()
                case "Media":
                    Media()
                case "Calendar":
                    CalendarSettings()
                case "HUD":
                    HUD()
                case "Battery":
                    Charge()
                case "Shelf":
                    Shelf()
                case "Clipboard":
                    MaccySettings()
                case "AIUsage":
                    AIUsageSettings()
                case "omnia":
                    OmniaSettings()
                case "ProtonPass":
                    ProtonPassSettings()
                case "orvios":
                    OrviosSettings()
                case "Shortcuts":
                    Shortcuts()
                case "Extensions":
                    GeneralSettings()
                case "Advanced":
                    Advanced()
                case "About":
                    About()
                default:
                    GeneralSettings()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .navigationSplitViewStyle(.balanced)
        .toolbar(removing: .sidebarToggle)
        .toolbar {
            ToolbarItem(placement: .principal) {
                Text("")
                    .frame(width: 0, height: 0)
                    .accessibilityHidden(true)
            }
        }
        .formStyle(.grouped)
        .frame(width: 700)
        .background(Color(NSColor.windowBackgroundColor))
        .tint(.effectiveAccent)
        .id(accentColorUpdateTrigger)
        .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name("AccentColorChanged"))) { _ in
            accentColorUpdateTrigger = UUID()
        }
    }
}

struct GeneralSettings: View {
    @State private var screens: [(uuid: String, name: String)] = NSScreen.screens.compactMap { screen in
        guard let uuid = screen.displayUUID else { return nil }
        return (uuid, screen.localizedName)
    }
    @EnvironmentObject var vm: BoringViewModel
    @ObservedObject var coordinator = BoringViewCoordinator.shared
    @ObservedObject var omniaClosedState = OmniaManager.shared.closedNotchState
    @ObservedObject var hostActions = NotchHostActions.shared

    @Default(.mirrorShape) var mirrorShape
    @Default(.showEmojis) var showEmojis
    @Default(.gestureSensitivity) var gestureSensitivity
    @Default(.minimumHoverDuration) var minimumHoverDuration
    @Default(.nonNotchHeight) var nonNotchHeight
    @Default(.nonNotchHeightMode) var nonNotchHeightMode
    @Default(.notchHeight) var notchHeight
    @Default(.notchHeightMode) var notchHeightMode
    @Default(.showOnAllDisplays) var showOnAllDisplays
    @Default(.automaticallySwitchDisplay) var automaticallySwitchDisplay
    @Default(.enableGestures) var enableGestures
    @Default(.openNotchOnHover) var openNotchOnHover
    @Default(.closedNotchDefaultView) var closedNotchDefaultView
    @Default(.notchCatStyle) var notchCatStyle
    @Default(.enableAIUsage) var enableAIUsage
    @Default(.enableOmnia) var enableOmnia
    

    var body: some View {
        Form {
            Section {
                Toggle(isOn: Binding(
                    get: { hostActions.menuBarIconVisible },
                    set: {
                        Defaults[.menubarIcon] = $0
                        hostActions.setMenuBarIconVisible?($0)
                    }
                )) {
                    Text("Show orvios menu bar icon")
                }
                .tint(.effectiveAccent)
                Toggle(isOn: Binding(
                    get: { hostActions.launchAtLoginEnabled },
                    set: { hostActions.setLaunchAtLoginEnabled?($0) }
                )) {
                    Text("Launch at login")
                }
                .tint(.effectiveAccent)
                Defaults.Toggle(key: .showOnAllDisplays) {
                    Text("Show on all displays")
                }
                .onChange(of: showOnAllDisplays) {
                    NotificationCenter.default.post(
                        name: Notification.Name.showOnAllDisplaysChanged, object: nil)
                }
                Picker("Preferred display", selection: $coordinator.preferredScreenUUID) {
                    ForEach(screens, id: \.uuid) { screen in
                        Text(screen.name).tag(screen.uuid as String?)
                    }
                }
                .onChange(of: NSScreen.screens) {
                    screens = NSScreen.screens.compactMap { screen in
                        guard let uuid = screen.displayUUID else { return nil }
                        return (uuid, screen.localizedName)
                    }
                }
                .disabled(showOnAllDisplays)
                
                Defaults.Toggle(key: .automaticallySwitchDisplay) {
                    Text("Automatically switch displays")
                }
                    .onChange(of: automaticallySwitchDisplay) {
                        NotificationCenter.default.post(
                            name: Notification.Name.automaticallySwitchDisplayChanged, object: nil)
                    }
                    .disabled(showOnAllDisplays)
            } header: {
                Text("System features")
            }

            Section {
                Picker(
                    selection: $notchHeightMode,
                    label:
                        Text("Notch height on notch displays")
                ) {
                    Text("Match real notch height")
                        .tag(WindowHeightMode.matchRealNotchSize)
                    Text("Match menu bar height")
                        .tag(WindowHeightMode.matchMenuBar)
                    Text("Custom height")
                        .tag(WindowHeightMode.custom)
                }
                .onChange(of: notchHeightMode) {
                    switch notchHeightMode {
                    case .matchRealNotchSize:
                        notchHeight = 38
                    case .matchMenuBar:
                        notchHeight = 44
                    case .custom:
                        notchHeight = 38
                    }
                    NotificationCenter.default.post(
                        name: Notification.Name.notchHeightChanged, object: nil)
                }
                if notchHeightMode == .custom {
                    Slider(value: $notchHeight, in: 15...45, step: 1) {
                        Text("Custom notch size - \(notchHeight, specifier: "%.0f")")
                    }
                    .onChange(of: notchHeight) {
                        NotificationCenter.default.post(
                            name: Notification.Name.notchHeightChanged, object: nil)
                    }
                }
                Picker("Notch height on non-notch displays", selection: $nonNotchHeightMode) {
                    Text("Match menubar height")
                        .tag(WindowHeightMode.matchMenuBar)
                    Text("Match real notch height")
                        .tag(WindowHeightMode.matchRealNotchSize)
                    Text("Custom height")
                        .tag(WindowHeightMode.custom)
                }
                .onChange(of: nonNotchHeightMode) {
                    switch nonNotchHeightMode {
                    case .matchMenuBar:
                        nonNotchHeight = 24
                    case .matchRealNotchSize:
                        nonNotchHeight = 32
                    case .custom:
                        nonNotchHeight = 32
                    }
                    NotificationCenter.default.post(
                        name: Notification.Name.notchHeightChanged, object: nil)
                }
                if nonNotchHeightMode == .custom {
                    Slider(value: $nonNotchHeight, in: 0...40, step: 1) {
                        Text("Custom notch size - \(nonNotchHeight, specifier: "%.0f")")
                    }
                    .onChange(of: nonNotchHeight) {
                        NotificationCenter.default.post(
                            name: Notification.Name.notchHeightChanged, object: nil)
                    }
                }
            } header: {
                Text("Notch sizing")
            }

            NotchBehaviour()

            minimisedNotchSettings()

            gestureControls()
        }
        .toolbar {
            Button("Quit app") {
                NSApp.terminate(self)
            }
            .controlSize(.extraLarge)
        }
        .accentColor(.effectiveAccent)
        .navigationTitle("General")
        .onChange(of: openNotchOnHover) {
            if !openNotchOnHover {
                enableGestures = true
            }
        }
    }

    @ViewBuilder
    func gestureControls() -> some View {
        Section {
            Defaults.Toggle(key: .enableGestures) {
                Text("Enable gestures")
            }
                .disabled(!openNotchOnHover)
            if enableGestures {
                Toggle("Change media with horizontal gestures", isOn: .constant(false))
                    .disabled(true)
                Defaults.Toggle(key: .closeGestureEnabled) {
                    Text("Close gesture")
                }
                Slider(value: $gestureSensitivity, in: 100...300, step: 100) {
                    HStack {
                        Text("Gesture sensitivity")
                        Spacer()
                        Text(
                            Defaults[.gestureSensitivity] == 100
                                ? "High" : Defaults[.gestureSensitivity] == 200 ? "Medium" : "Low"
                        )
                        .foregroundStyle(.secondary)
                    }
                }
            }
        } header: {
            HStack {
                Text("Gesture control")
                customBadge(text: "Beta")
            }
        } footer: {
            Text(
                "Two-finger swipe up on notch to close, two-finger swipe down on notch to open when **Open notch on hover** option is disabled"
            )
            .multilineTextAlignment(.trailing)
            .foregroundStyle(.secondary)
            .font(.caption)
        }
    }

    @ViewBuilder
    func NotchBehaviour() -> some View {
        Section {
            Defaults.Toggle(key: .openNotchOnHover) {
                Text("Open notch on hover")
            }
            Defaults.Toggle(key: .enableHaptics) {
                    Text("Enable haptic feedback")
            }
            Toggle("Remember last tab", isOn: $coordinator.openLastTabByDefault)
            if openNotchOnHover {
                Slider(value: $minimumHoverDuration, in: 0...1, step: 0.1) {
                    HStack {
                        Text("Hover delay")
                        Spacer()
                        Text("\(minimumHoverDuration, specifier: "%.1f")s")
                            .foregroundStyle(.secondary)
                    }
                }
                .onChange(of: minimumHoverDuration) {
                    NotificationCenter.default.post(
                        name: Notification.Name.notchHeightChanged, object: nil)
                }
            }
        } header: {
            Text("Notch behavior")
        }
    }

    @ViewBuilder
    func minimisedNotchSettings() -> some View {
        Section {
            Picker("Default view when minimised", selection: $closedNotchDefaultView) {
                ForEach(ClosedNotchDefaultView.allCases) { option in
                    Text(option.displayName).tag(option)
                }
            }
            .onChange(of: closedNotchDefaultView) { _, newValue in
                if newValue == .music && !coordinator.musicLiveActivityEnabled {
                    coordinator.musicLiveActivityEnabled = true
                }
            }

            if closedNotchDefaultView == .aiUsage
                || closedNotchDefaultView == .omnia
                || closedNotchDefaultView == .face
                || closedNotchDefaultView == .cat
            {
                Defaults.Toggle(key: .closedNotchAllowMusicOverride) {
                    Text("Show music live activity while playing")
                }
            }

            if closedNotchDefaultView == .cat {
                Picker("Cat style", selection: $notchCatStyle) {
                    ForEach(NotchCatStyle.allCases) { option in
                        Text(option.displayName).tag(option)
                    }
                }
                NotchCatPreviewCard(style: notchCatStyle)
            }

            if closedNotchDefaultView == .aiUsage && !enableAIUsage {
                Text("AI Usage is currently disabled. Enable it in AI Usage settings to show usage when minimised.")
                    .font(.caption)
                    .foregroundStyle(.orange)
            } else if closedNotchDefaultView == .omnia && (!enableOmnia || !omniaClosedState.isSignedIn) {
                Text("Enable and sign in to omnia in omnia settings to show unread counts when minimised.")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        } header: {
            Text("Minimised notch")
        } footer: {
            Text(closedNotchDefaultView.description)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}

struct Charge: View {
    var body: some View {
        Form {
            Section {
                Defaults.Toggle(key: .showBatteryIndicator) {
                    Text("Show battery indicator")
                }
                Defaults.Toggle(key: .showPowerStatusNotifications) {
                    Text("Show power status notifications")
                }
            } header: {
                Text("General")
            }
            Section {
                Defaults.Toggle(key: .showBatteryPercentage) {
                    Text("Show battery percentage")
                }
                Defaults.Toggle(key: .showPowerStatusIcons) {
                    Text("Show power status icons")
                }
            } header: {
                Text("Battery Information")
            }
            Section {
                Defaults.Toggle(key: .showOrviosInBatteryPopover) {
                    Text("Show orvios Charge Limit controls")
                }
                .disabled(!Defaults[.enableOrviosIntegration])
            } header: {
                Text("orvios Integration")
            } footer: {
                Text("Automatically shows Charge Limit controls, limit marker, and Top Up to 100% inside the battery popover whenever orvios is running.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .onAppear {
            Task { @MainActor in
                await XPCHelperClient.shared.isAccessibilityAuthorized()
            }
        }
        .accentColor(.effectiveAccent)
        .navigationTitle("Battery")
    }
}

//struct Downloads: View {
//    @Default(.selectedDownloadIndicatorStyle) var selectedDownloadIndicatorStyle
//    @Default(.selectedDownloadIconStyle) var selectedDownloadIconStyle
//    var body: some View {
//        Form {
//            warningBadge("We don't support downloads yet", "It will be supported later on.")
//            Section {
//                Defaults.Toggle(key: .enableDownloadListener) {
//                    Text("Show download progress")
//                }
//                    .disabled(true)
//                Defaults.Toggle(key: .enableSafariDownloads) {
//                    Text("Enable Safari Downloads")
//                }
//                    .disabled(!Defaults[.enableDownloadListener])
//                Picker("Download indicator style", selection: $selectedDownloadIndicatorStyle) {
//                    Text("Progress bar")
//                        .tag(DownloadIndicatorStyle.progress)
//                    Text("Percentage")
//                        .tag(DownloadIndicatorStyle.percentage)
//                }
//                Picker("Download icon style", selection: $selectedDownloadIconStyle) {
//                    Text("Only app icon")
//                        .tag(DownloadIconStyle.onlyAppIcon)
//                    Text("Only download icon")
//                        .tag(DownloadIconStyle.onlyIcon)
//                    Text("Both")
//                        .tag(DownloadIconStyle.iconAndAppIcon)
//                }
//
//            } header: {
//                HStack {
//                    Text("Download indicators")
//                    comingSoonTag()
//                }
//            }
//            Section {
//                List {
//                    ForEach([].indices, id: \.self) { index in
//                        Text("\(index)")
//                    }
//                }
//                .frame(minHeight: 96)
//                .overlay {
//                    if true {
//                        Text("No excluded apps")
//                            .foregroundStyle(Color(.secondaryLabelColor))
//                    }
//                }
//                .actionBar(padding: 0) {
//                    Group {
//                        Button {
//                        } label: {
//                            Image(systemName: "plus")
//                                .frame(width: 25, height: 16, alignment: .center)
//                                .contentShape(Rectangle())
//                                .foregroundStyle(.secondary)
//                        }
//
//                        Divider()
//                        Button {
//                        } label: {
//                            Image(systemName: "minus")
//                                .frame(width: 20, height: 16, alignment: .center)
//                                .contentShape(Rectangle())
//                                .foregroundStyle(.secondary)
//                        }
//                    }
//                }
//            } header: {
//                HStack(spacing: 4) {
//                    Text("Exclude apps")
//                    comingSoonTag()
//                }
//            }
//        }
//        .navigationTitle("Downloads")
//    }
//}

struct HUD: View {
    @EnvironmentObject var vm: BoringViewModel
    @Default(.inlineHUD) var inlineHUD
    @Default(.enableGradient) var enableGradient
    @Default(.optionKeyAction) var optionKeyAction
    @Default(.hudReplacement) var hudReplacement
    @ObservedObject var coordinator = BoringViewCoordinator.shared
    @State private var accessibilityAuthorized = false
    
    var body: some View {
        Form {
            Section {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Replace system HUD")
                            .font(.headline)
                        Text("Replaces the standard macOS volume, display brightness, and keyboard brightness HUDs with a custom design.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 40)
                    Defaults.Toggle("", key: .hudReplacement)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.large)
                    .disabled(!accessibilityAuthorized)
                }
                
                if !accessibilityAuthorized {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Accessibility access is required to replace the system HUD.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)

                        HStack(spacing: 12) {
                            Button("Request Accessibility") {
                                XPCHelperClient.shared.requestAccessibilityAuthorization()
                            }
                            .buttonStyle(.borderedProminent)
                        }
                    }
                    .padding(.top, 6)
                }
            }
            
            Section {
                Picker("Option key behaviour", selection: $optionKeyAction) {
                    ForEach(OptionKeyAction.allCases) { opt in
                        Text(opt.rawValue).tag(opt)
                    }
                }
                
                Picker("Progress bar style", selection: $enableGradient) {
                    Text("Hierarchical")
                        .tag(false)
                    Text("Gradient")
                        .tag(true)
                }
                Defaults.Toggle(key: .systemEventIndicatorShadow) {
                    Text("Enable glowing effect")
                }
                Defaults.Toggle(key: .systemEventIndicatorUseAccent) {
                    Text("Tint progress bar with accent color")
                }
            } header: {
                Text("General")
            }
            .disabled(!hudReplacement)
            
            Section {
                Defaults.Toggle(key: .showOpenNotchHUD) {
                    Text("Show HUD in open notch")
                }
                Defaults.Toggle(key: .showOpenNotchHUDPercentage) {
                    Text("Show percentage")
                }
                .disabled(!Defaults[.showOpenNotchHUD])
            } header: {
                HStack {
                    Text("Open Notch")
                    customBadge(text: "Beta")
                }
            }
            .disabled(!hudReplacement)
            
            Section {
                Picker("HUD style", selection: $inlineHUD) {
                    Text("Default")
                        .tag(false)
                    Text("Inline")
                        .tag(true)
                }
                .onChange(of: Defaults[.inlineHUD]) {
                    if Defaults[.inlineHUD] {
                        withAnimation {
                            Defaults[.systemEventIndicatorShadow] = false
                            Defaults[.enableGradient] = false
                        }
                    }
                }
                
                Defaults.Toggle(key: .showClosedNotchHUDPercentage) {
                    Text("Show percentage")
                }
            } header: {
                Text("Closed Notch")
            }
            .disabled(!Defaults[.hudReplacement])
        }
        .accentColor(.effectiveAccent)
        .navigationTitle("HUDs")
        .task {
            accessibilityAuthorized = await XPCHelperClient.shared.isAccessibilityAuthorized()
        }
        .onAppear {
            XPCHelperClient.shared.startMonitoringAccessibilityAuthorization()
        }
        .onDisappear {
            XPCHelperClient.shared.stopMonitoringAccessibilityAuthorization()
        }
        .onReceive(NotificationCenter.default.publisher(for: .accessibilityAuthorizationChanged)) { notification in
            if let granted = notification.userInfo?["granted"] as? Bool {
                accessibilityAuthorized = granted
            }
        }
    }
}

struct Media: View {
    @Default(.waitInterval) var waitInterval
    @Default(.mediaController) var mediaController
    @ObservedObject var coordinator = BoringViewCoordinator.shared
    @Default(.hideNotchOption) var hideNotchOption
    @Default(.enableSneakPeek) private var enableSneakPeek
    @Default(.sneakPeekStyles) var sneakPeekStyles

    @Default(.enableLyrics) var enableLyrics

    var body: some View {
        Form {
            Section {
                Picker("Music Source", selection: $mediaController) {
                    ForEach(availableMediaControllers) { controller in
                        Text(controller.rawValue).tag(controller)
                    }
                }
                .onChange(of: mediaController) { _, _ in
                    NotificationCenter.default.post(
                        name: Notification.Name.mediaControllerChanged,
                        object: nil
                    )
                }
                if mediaController == .nowPlaying {
                    Defaults.Toggle(
                        "Prioritize music apps over browsers",
                        key: .prioritizeMusicAppsOverBrowsers
                    )
                }
            } header: {
                Text("Media Source")
            } footer: {
                if MusicManager.shared.isNowPlayingDeprecated {
                    HStack {
                        Text("YouTube Music requires this third-party app to be installed: ")
                            .foregroundStyle(.secondary)
                            .font(.caption)
                        Link(
                            "https://github.com/pear-devs/pear-desktop",
                            destination: URL(string: "https://github.com/pear-devs/pear-desktop")!
                        )
                        .font(.caption)
                        .foregroundColor(.blue)  // Ensures it's visibly a link
                    }
                } else {
                    Text(
                        mediaController == .nowPlaying
                            ? "'Now Playing' works with all media apps. Prioritizing music apps keeps Spotify or Apple Music active when a browser video plays."
                            : "'Now Playing' was the only option on previous versions and works with all media apps."
                    )
                    .foregroundStyle(.secondary)
                    .font(.caption)
                }
            }
            
            Section {
                Toggle(
                    "Show music live activity",
                    isOn: $coordinator.musicLiveActivityEnabled.animation()
                )
                Toggle("Show sneak peek on playback changes", isOn: $enableSneakPeek)
                Picker("Sneak Peek Style", selection: $sneakPeekStyles) {
                    ForEach(SneakPeekStyle.allCases) { style in
                        Text(style.rawValue).tag(style)
                    }
                }
                HStack {
                    Stepper(value: $waitInterval, in: 0...10, step: 1) {
                        HStack {
                            Text("Media inactivity timeout")
                            Spacer()
                            Text("\(Defaults[.waitInterval], specifier: "%.0f") seconds")
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                Picker(
                    selection: $hideNotchOption,
                    label:
                        HStack {
                            Text("Full screen behavior")
                            customBadge(text: "Beta")
                        }
                ) {
                    Text("Hide for all apps").tag(HideNotchOption.always)
                    Text("Hide for media app only").tag(
                        HideNotchOption.nowPlayingOnly)
                    Text("Never hide").tag(HideNotchOption.never)
                }
            } header: {
                Text("Media playback live activity")
            }
            
            Section {
                MusicSlotConfigurationView()
                Defaults.Toggle(key: .enableLyrics) {
                    HStack {
                        Text("Show lyrics below artist name")
                        customBadge(text: "Beta")
                    }
                }
            } header: {
                Text("Media controls")
            }  footer: {
                Text("Customize which controls appear in the music player. Volume expands when active.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .accentColor(.effectiveAccent)
        .navigationTitle("Media")
    }

    // Only show controller options that are available on this macOS version
    private var availableMediaControllers: [MediaControllerType] {
        if MusicManager.shared.isNowPlayingDeprecated {
            return MediaControllerType.allCases.filter { $0 != .nowPlaying }
        } else {
            return MediaControllerType.allCases
        }
    }
}

struct CalendarSettings: View {
    @ObservedObject private var calendarManager = CalendarManager.shared
    @Default(.showCalendar) var showCalendar: Bool
    @Default(.hideCompletedReminders) var hideCompletedReminders
    @Default(.hideAllDayEvents) var hideAllDayEvents
    @Default(.autoScrollToNextEvent) var autoScrollToNextEvent

    var body: some View {
        Form {
            Defaults.Toggle(key: .showCalendar) {
                Text("Show calendar")
            }
            Defaults.Toggle(key: .hideCompletedReminders) {
                Text("Hide completed reminders")
            }
            Defaults.Toggle(key: .hideAllDayEvents) {
                Text("Hide all-day events")
            }
            Defaults.Toggle(key: .autoScrollToNextEvent) {
                Text("Auto-scroll to next event")
            }
            Defaults.Toggle(key: .showFullEventTitles) {
                Text("Always show full event titles")
            }
            Section(header: Text("Calendars")) {
                if calendarManager.calendarAuthorizationStatus != .fullAccess {
                    Text("Calendar access is denied. Please enable it in System Settings.")
                        .foregroundColor(.red)
                        .multilineTextAlignment(.center)
                        .padding()
                    Button("Open Calendar Settings") {
                        if let settingsURL = URL(
                            string:
                                "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars"
                        ) {
                            NSWorkspace.shared.open(settingsURL)
                        }
                    }
                } else {
                    List {
                        ForEach(calendarManager.eventCalendars, id: \.id) { calendar in
                            Toggle(
                                isOn: Binding(
                                    get: { calendarManager.getCalendarSelected(calendar) },
                                    set: { isSelected in
                                        Task {
                                            await calendarManager.setCalendarSelected(
                                                calendar, isSelected: isSelected)
                                        }
                                    }
                                )
                            ) {
                                Text(calendar.title)
                            }
                            .accentColor(lighterColor(from: calendar.color))
                            .disabled(!showCalendar)
                        }
                    }
                }
            }
            Section(header: Text("Reminders")) {
                if calendarManager.reminderAuthorizationStatus != .fullAccess {
                    Text("Reminder access is denied. Please enable it in System Settings.")
                        .foregroundColor(.red)
                        .multilineTextAlignment(.center)
                        .padding()
                    Button("Open Reminder Settings") {
                        if let settingsURL = URL(
                            string:
                                "x-apple.systempreferences:com.apple.preference.security?Privacy_Reminders"
                        ) {
                            NSWorkspace.shared.open(settingsURL)
                        }
                    }
                } else {
                    List {
                        ForEach(calendarManager.reminderLists, id: \.id) { calendar in
                            Toggle(
                                isOn: Binding(
                                    get: { calendarManager.getCalendarSelected(calendar) },
                                    set: { isSelected in
                                        Task {
                                            await calendarManager.setCalendarSelected(
                                                calendar, isSelected: isSelected)
                                        }
                                    }
                                )
                            ) {
                                Text(calendar.title)
                            }
                            .accentColor(lighterColor(from: calendar.color))
                            .disabled(!showCalendar)
                        }
                    }
                }
            }
        }
        .accentColor(.effectiveAccent)
        .navigationTitle("Calendar")
        .onAppear {
            Task {
                await calendarManager.checkCalendarAuthorization()
                await calendarManager.checkReminderAuthorization()
            }
        }
    }
}

func lighterColor(from nsColor: NSColor, amount: CGFloat = 0.14) -> Color {
    let srgb = nsColor.usingColorSpace(.sRGB) ?? nsColor
    var (r, g, b, a): (CGFloat, CGFloat, CGFloat, CGFloat) = (0,0,0,0)
    srgb.getRed(&r, green: &g, blue: &b, alpha: &a)

    func lighten(_ c: CGFloat) -> CGFloat {
        let increased = c + (1.0 - c) * amount
        return min(max(increased, 0), 1)
    }

    let nr = lighten(r)
    let ng = lighten(g)
    let nb = lighten(b)

    return Color(red: Double(nr), green: Double(ng), blue: Double(nb), opacity: Double(a))
}

struct About: View {
    @State private var showBuildNumber: Bool = false
    @State private var copiedMergePrompt: Bool = false
    @ObservedObject var upstreamManager = UpstreamUpdateManager.shared
    @Environment(\.openWindow) var openWindow
    var body: some View {
        VStack {
            Form {
                Section {
                    HStack {
                        Text("Release name")
                        Spacer()
                        Text(Defaults[.releaseName])
                            .foregroundStyle(.secondary)
                    }
                    HStack {
                        Text("Version")
                        Spacer()
                        if showBuildNumber {
                            Text("(\(Bundle.main.buildVersionNumber ?? ""))")
                                .foregroundStyle(.secondary)
                        }
                        Text(Bundle.main.releaseVersionNumber ?? "unkown")
                            .foregroundStyle(.secondary)
                    }
                    .onTapGesture {
                        withAnimation {
                            showBuildNumber.toggle()
                        }
                    }
                } header: {
                    Text("Version info")
                }

                UpdaterSettingsView()

                Section {
                    Defaults.Toggle(key: .enableUpstreamUpdateCheck) {
                        Text("Check upstream for new commits")
                    }

                    HStack {
                        Text("Upstream status")
                        Spacer()
                        if upstreamManager.isChecking {
                            ProgressView()
                                .controlSize(.small)
                        } else if upstreamManager.hasUpdates {
                            Text("\(upstreamManager.aheadBy) new commit\(upstreamManager.aheadBy == 1 ? "" : "s")")
                                .font(.system(.caption, design: .monospaced))
                                .foregroundStyle(.orange)
                        } else if let err = upstreamManager.errorMessage {
                            Text(err)
                                .font(.caption)
                                .foregroundStyle(.red)
                                .lineLimit(1)
                        } else if upstreamManager.lastChecked != nil {
                            Text("Up to date")
                                .foregroundStyle(.green)
                        } else {
                            Text("Not checked yet")
                                .foregroundStyle(.secondary)
                        }
                    }

                    HStack {
                        Text("Synced upstream commit")
                        Spacer()
                        Text(UpstreamUpdateManager.lastSyncedShortSHA)
                            .font(.system(.caption, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }

                    if let tag = upstreamManager.latestReleaseTag {
                        HStack {
                            Text("Latest upstream release")
                            Spacer()
                            Text(tag)
                                .font(.system(.caption, design: .monospaced))
                                .foregroundStyle(.secondary)
                        }
                    }

                    if upstreamManager.hasUpdates {
                        ForEach(upstreamManager.commits.prefix(5)) { commit in
                            HStack(spacing: 8) {
                                Text(commit.shortSHA)
                                    .font(.system(.caption, design: .monospaced))
                                    .foregroundStyle(.secondary)
                                Text(commit.title)
                                    .font(.caption)
                                    .lineLimit(1)
                            }
                        }
                    }

                    HStack {
                        Button("Check Now") {
                            upstreamManager.checkForUpdates()
                        }
                        .disabled(upstreamManager.isChecking)

                        if upstreamManager.hasUpdates {
                            Button(copiedMergePrompt ? "Copied Prompt!" : "Copy Agent Merge Prompt") {
                                upstreamManager.copyAgentPrompt()
                                copiedMergePrompt = true
                                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                                    copiedMergePrompt = false
                                }
                            }
                        }

                        Spacer()

                        Button("Compare on GitHub") {
                            upstreamManager.openCompareInBrowser()
                        }
                    }
                } header: {
                    Text("Upstream Sync (TheBoredTeam/boring.notch)")
                } footer: {
                    Text("Compares TheBoredTeam/boring.notch (main) against the last synced upstream commit (\(UpstreamUpdateManager.lastSyncedShortSHA)) so you know when upstream fixes are ready to port into orvios.")
                }

                HStack(spacing: 30) {
                    Spacer(minLength: 0)
                    Button {
                        if let url = URL(string: "https://github.com/TheBoredTeam/boring.notch") {
                            NSWorkspace.shared.open(url)
                        }
                    } label: {
                        VStack(spacing: 5) {
                            Image("Github")
                                .resizable()
                                .aspectRatio(contentMode: .fit)
                                .frame(width: 18)
                            Text("GitHub")
                        }
                        .contentShape(Rectangle())
                    }
                    Spacer(minLength: 0)
                }
                .buttonStyle(PlainButtonStyle())
            }
            VStack(spacing: 0) {
                Divider()
                Text("Made with 🫶🏻 by not so boring not.people")
                    .foregroundStyle(.secondary)
                    .padding(.top, 5)
                    .padding(.bottom, 7)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 10)
            }
            .frame(maxWidth: .infinity, alignment: .center)
        }
        .toolbar {
            //            Button("Welcome window") {
            //                openWindow(id: "onboarding")
            //            }
            //            .controlSize(.extraLarge)
            CheckForUpdatesView()
        }
        .navigationTitle("About")
    }
}

struct Shelf: View {
    
    @Default(.shelfTapToOpen) var shelfTapToOpen: Bool
    @Default(.quickShareProvider) var quickShareProvider
    @Default(.expandedDragDetection) var expandedDragDetection: Bool
    @StateObject private var quickShareService = QuickShareService.shared

    private var selectedProvider: QuickShareProvider? {
        quickShareService.availableProviders.first(where: { $0.id == quickShareProvider })
    }
    
    init() {
        Task { await QuickShareService.shared.discoverAvailableProviders() }
    }
    
    var body: some View {
        Form {
            Section {
                Defaults.Toggle(key: .boringShelf) {
                    Text("Enable shelf")
                }
                Defaults.Toggle(key: .openShelfByDefault) {
                    Text("Open shelf by default if items are present")
                }
                Defaults.Toggle(key: .expandedDragDetection) {
                    Text("Expanded drag detection area")
                }
                .onChange(of: expandedDragDetection) {
                    NotificationCenter.default.post(
                        name: Notification.Name.expandedDragDetectionChanged,
                        object: nil
                    )
                }
                Defaults.Toggle(key: .copyOnDrag) {
                    Text("Copy items on drag")
                }
                Defaults.Toggle(key: .autoRemoveShelfItems) {
                    Text("Remove from shelf after dragging")
                }

            } header: {
                HStack {
                    Text("General")
                }
            }
            
            Section {
                Picker("Quick Share Service", selection: $quickShareProvider) {
                    ForEach(quickShareService.availableProviders, id: \.id) { provider in
                        HStack {
                            Group {
                                if let imgData = provider.imageData, let nsImg = NSImage(data: imgData) {
                                    Image(nsImage: nsImg)
                                        .resizable()
                                        .aspectRatio(contentMode: .fit)
                                } else {
                                    Image(systemName: "square.and.arrow.up")
                                }
                            }
                            .frame(width: 16, height: 16)
                            .foregroundColor(.accentColor)
                            Text(provider.id)
                        }
                        .tag(provider.id)
                    }
                }
                .pickerStyle(.menu)
                
                if let selectedProvider = selectedProvider {
                    HStack {
                        Group {
                            if let imgData = selectedProvider.imageData, let nsImg = NSImage(data: imgData) {
                                Image(nsImage: nsImg)
                                    .resizable()
                                    .aspectRatio(contentMode: .fit)
                            } else {
                                Image(systemName: "square.and.arrow.up")
                            }
                        }
                        .frame(width: 16, height: 16)
                        .foregroundColor(.accentColor)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Currently selected: \(selectedProvider.id)")
                                .font(.caption)
                                .foregroundColor(.secondary)
                            Text("Files dropped on the shelf will be shared via this service")
                                .font(.caption2)
                                .foregroundColor(.secondary)
                        }
                    }
                    .padding(.vertical, 4)
                }
                // Providers are always enabled; user can pick default service above.
                
            } header: {
                HStack {
                    Text("Quick Share")
                }
            } footer: {
                Text("Choose which service to use when sharing files from the shelf. Click the shelf button to select files, or drag files onto it to share immediately.")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
        }
        .accentColor(.effectiveAccent)
        .navigationTitle("Shelf")
    }
}

//struct Extensions: View {
//    @State private var effectTrigger: Bool = false
//    var body: some View {
//        Form {
//            Section {
//                List {
//                    ForEach(extensionManager.installedExtensions.indices, id: \.self) { index in
//                        let item = extensionManager.installedExtensions[index]
//                        HStack {
//                            AppIcon(for: item.bundleIdentifier)
//                                .resizable()
//                                .frame(width: 24, height: 24)
//                            Text(item.name)
//                            ListItemPopover {
//                                Text("Description")
//                            }
//                            Spacer(minLength: 0)
//                            HStack(spacing: 6) {
//                                Circle()
//                                    .frame(width: 6, height: 6)
//                                    .foregroundColor(
//                                        isExtensionRunning(item.bundleIdentifier)
//                                            ? .green : item.status == .disabled ? .gray : .red
//                                    )
//                                    .conditionalModifier(isExtensionRunning(item.bundleIdentifier))
//                                { view in
//                                    view
//                                        .shadow(color: .green, radius: 3)
//                                }
//                                Text(
//                                    isExtensionRunning(item.bundleIdentifier)
//                                        ? "Running"
//                                        : item.status == .disabled ? "Disabled" : "Stopped"
//                                )
//                                .contentTransition(.numericText())
//                                .foregroundStyle(.secondary)
//                                .font(.footnote)
//                            }
//                            .frame(width: 60, alignment: .leading)
//
//                            Menu(
//                                content: {
//                                    Button("Restart") {
//                                        let ws = NSWorkspace.shared
//
//                                        if let ext = ws.runningApplications.first(where: {
//                                            $0.bundleIdentifier == item.bundleIdentifier
//                                        }) {
//                                            ext.terminate()
//                                        }
//
//                                        if let appURL = ws.urlForApplication(
//                                            withBundleIdentifier: item.bundleIdentifier)
//                                        {
//                                            ws.openApplication(
//                                                at: appURL, configuration: .init(),
//                                                completionHandler: nil)
//                                        }
//                                    }
//                                    .keyboardShortcut("R", modifiers: .command)
//                                    Button("Disable") {
//                                        if let ext = NSWorkspace.shared.runningApplications.first(
//                                            where: { $0.bundleIdentifier == item.bundleIdentifier })
//                                        {
//                                            ext.terminate()
//                                        }
//                                        extensionManager.installedExtensions[index].status =
//                                            .disabled
//                                    }
//                                    .keyboardShortcut("D", modifiers: .command)
//                                    Divider()
//                                    Button("Uninstall", role: .destructive) {
//                                        //
//                                    }
//                                },
//                                label: {
//                                    Image(systemName: "ellipsis.circle")
//                                        .foregroundStyle(.secondary)
//                                }
//                            )
//                            .controlSize(.regular)
//                        }
//                        .buttonStyle(PlainButtonStyle())
//                        .padding(.vertical, 5)
//                    }
//                }
//                .frame(minHeight: 120)
//                .actionBar {
//                    Button {
//                    } label: {
//                        HStack(spacing: 3) {
//                            Image(systemName: "plus")
//                            Text("Add manually")
//                        }
//                        .foregroundStyle(.secondary)
//                    }
//                    .disabled(true)
//                    Spacer()
//                    Button {
//                        withAnimation(.linear(duration: 1)) {
//                            effectTrigger.toggle()
//                        } completion: {
//                            effectTrigger.toggle()
//                        }
//                        extensionManager.checkIfExtensionsAreInstalled()
//                    } label: {
//                        HStack(spacing: 3) {
//                            Image(systemName: "arrow.triangle.2.circlepath")
//                                .rotationEffect(effectTrigger ? .degrees(360) : .zero)
//                        }
//                        .foregroundStyle(.secondary)
//                    }
//                }
//                .controlSize(.small)
//                .buttonStyle(PlainButtonStyle())
//                .overlay {
//                    if extensionManager.installedExtensions.isEmpty {
//                        Text("No extension installed")
//                            .foregroundStyle(Color(.secondaryLabelColor))
//                            .padding(.bottom, 22)
//                    }
//                }
//            } header: {
//                HStack(spacing: 0) {
//                    Text("Installed extensions")
//                    if !extensionManager.installedExtensions.isEmpty {
//                        Text(" – \(extensionManager.installedExtensions.count)")
//                            .foregroundStyle(.secondary)
//                    }
//                }
//            }
//        }
//        .accentColor(.effectiveAccent)
//        .navigationTitle("Extensions")
//        // TipsView()
//        // .padding(.horizontal, 19)
//    }
//}

struct Appearance: View {
    @ObservedObject var coordinator = BoringViewCoordinator.shared
    @Default(.mirrorShape) var mirrorShape
    @Default(.sliderColor) var sliderColor
    @Default(.useMusicVisualizer) var useMusicVisualizer
    @Default(.customVisualizers) var customVisualizers
    @Default(.selectedVisualizer) var selectedVisualizer
    @Default(.showNotHumanFace) var showNotHumanFace
    @Default(.idleNotchAnimation) var idleNotchAnimation
    @Default(.notchCatStyle) var notchCatStyle
    @Default(.closedNotchDefaultView) var closedNotchDefaultView

    private var effectiveIdleAnimation: IdleNotchAnimation {
        idleNotchAnimation ?? (showNotHumanFace ? .face : .none)
    }

    private var idleAnimationBinding: Binding<IdleNotchAnimation> {
        Binding(
            get: { effectiveIdleAnimation },
            set: { newValue in
                idleNotchAnimation = newValue
                showNotHumanFace = (newValue == .face)
            }
        )
    }

    private var isIdleAnimationOverridden: Bool {
        guard effectiveIdleAnimation != .none else { return false }
        switch closedNotchDefaultView {
        case .automatic:
            return false
        case .face:
            return effectiveIdleAnimation != .face
        case .cat:
            return effectiveIdleAnimation != .cat
        case .music, .aiUsage, .omnia, .none:
            return true
        }
    }

    let icons: [String] = ["logo2"]
    @State private var selectedIcon: String = "logo2"
    @State private var selectedListVisualizer: CustomVisualizer? = nil
    @State private var isPresented: Bool = false
    @State private var name: String = ""
    @State private var url: String = ""
    @State private var speed: CGFloat = 1.0
    var body: some View {
        Form {
            Section {
                Toggle("Always show tabs", isOn: $coordinator.alwaysShowTabs)
                Defaults.Toggle(key: .settingsIconInNotch) {
                    Text("Show settings icon in notch")
                }

            } header: {
                Text("General")
            }

            Section {
                Defaults.Toggle(key: .coloredSpectrogram) {
                    Text("Colored spectrogram")
                }
                Defaults
                    .Toggle("Player tinting", key: .playerColorTinting)
                Defaults.Toggle(key: .lightingEffect) {
                    Text("Enable blur effect behind album art")
                }
                Picker("Slider color", selection: $sliderColor) {
                    ForEach(SliderColorEnum.allCases, id: \.self) { option in
                        Text(option.rawValue)
                    }
                }
            } header: {
                Text("Media")
            }

            Section {
                Toggle(
                    "Use music visualizer spectrogram",
                    isOn: $useMusicVisualizer.animation()
                )
                .disabled(true)
                if !useMusicVisualizer {
                    if customVisualizers.count > 0 {
                        Picker(
                            "Selected animation",
                            selection: $selectedVisualizer
                        ) {
                            ForEach(
                                customVisualizers,
                                id: \.self
                            ) { visualizer in
                                Text(visualizer.name)
                                    .tag(visualizer)
                            }
                        }
                    } else {
                        HStack {
                            Text("Selected animation")
                            Spacer()
                            Text("No custom animation available")
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            } header: {
                HStack {
                    Text("Custom music live activity animation")
                    customBadge(text: "Coming soon")
                }
            }

            Section {
                List {
                    ForEach(customVisualizers, id: \.self) { visualizer in
                        HStack {
                            LottieView(
                                url: visualizer.url, speed: visualizer.speed,
                                loopMode: .loop
                            )
                            .frame(width: 30, height: 30, alignment: .center)
                            Text(visualizer.name)
                            Spacer(minLength: 0)
                            if selectedVisualizer == visualizer {
                                Text("selected")
                                    .font(.caption)
                                    .fontWeight(.medium)
                                    .foregroundStyle(.secondary)
                                    .padding(.trailing, 8)
                            }
                        }
                        .buttonStyle(PlainButtonStyle())
                        .padding(.vertical, 2)
                        .background(
                            selectedListVisualizer != nil
                                ? selectedListVisualizer == visualizer
                                    ? Color.effectiveAccent : Color.clear : Color.clear,
                            in: RoundedRectangle(cornerRadius: 5)
                        )
                        .contentShape(Rectangle())
                        .onTapGesture {
                            if selectedListVisualizer == visualizer {
                                selectedListVisualizer = nil
                                return
                            }
                            selectedListVisualizer = visualizer
                        }
                    }
                }
                .safeAreaPadding(
                    EdgeInsets(top: 5, leading: 0, bottom: 5, trailing: 0)
                )
                .frame(minHeight: 120)
                .actionBar {
                    HStack(spacing: 5) {
                        Button {
                            name = ""
                            url = ""
                            speed = 1.0
                            isPresented.toggle()
                        } label: {
                            Image(systemName: "plus")
                                .foregroundStyle(.secondary)
                                .contentShape(Rectangle())
                        }
                        Divider()
                        Button {
                            if selectedListVisualizer != nil {
                                let visualizer = selectedListVisualizer!
                                selectedListVisualizer = nil
                                customVisualizers.remove(
                                    at: customVisualizers.firstIndex(of: visualizer)!)
                                if visualizer == selectedVisualizer && customVisualizers.count > 0 {
                                    selectedVisualizer = customVisualizers[0]
                                }
                            }
                        } label: {
                            Image(systemName: "minus")
                                .foregroundStyle(.secondary)
                                .contentShape(Rectangle())
                        }
                    }
                }
                .controlSize(.small)
                .buttonStyle(PlainButtonStyle())
                .overlay {
                    if customVisualizers.isEmpty {
                        Text("No custom visualizer")
                            .foregroundStyle(Color(.secondaryLabelColor))
                            .padding(.bottom, 22)
                    }
                }
                .sheet(isPresented: $isPresented) {
                    VStack(alignment: .leading) {
                        Text("Add new visualizer")
                            .font(.largeTitle.bold())
                            .padding(.vertical)
                        TextField("Name", text: $name)
                        TextField("Lottie JSON URL", text: $url)
                        HStack {
                            Text("Speed")
                            Spacer(minLength: 80)
                            Text("\(speed, specifier: "%.1f")s")
                                .multilineTextAlignment(.trailing)
                                .foregroundStyle(.secondary)
                            Slider(value: $speed, in: 0...2, step: 0.1)
                        }
                        .padding(.vertical)
                        HStack {
                            Button {
                                isPresented.toggle()
                            } label: {
                                Text("Cancel")
                                    .frame(maxWidth: .infinity, alignment: .center)
                            }

                            Button {
                                let visualizer: CustomVisualizer = .init(
                                    UUID: UUID(),
                                    name: name,
                                    url: URL(string: url)!,
                                    speed: speed
                                )

                                if !customVisualizers.contains(visualizer) {
                                    customVisualizers.append(visualizer)
                                }

                                isPresented.toggle()
                            } label: {
                                Text("Add")
                                    .frame(maxWidth: .infinity, alignment: .center)
                            }
                            .buttonStyle(BorderedProminentButtonStyle())
                        }
                    }
                    .textFieldStyle(RoundedBorderTextFieldStyle())
                    .controlSize(.extraLarge)
                    .padding()
                }
            } header: {
                HStack(spacing: 0) {
                    Text("Custom vizualizers (Lottie)")
                    if !Defaults[.customVisualizers].isEmpty {
                        Text(" – \(Defaults[.customVisualizers].count)")
                            .foregroundStyle(.secondary)
                    }
                }
            }

            Section {
                Defaults.Toggle(key: .showMirror) {
                    Text("Enable boring mirror")
                }
                    .disabled(!checkVideoInput())
                Picker("Mirror shape", selection: $mirrorShape) {
                    Text("Circle")
                        .tag(MirrorShapeEnum.circle)
                    Text("Square")
                        .tag(MirrorShapeEnum.rectangle)
                }
                Picker("Idle animation while inactive", selection: idleAnimationBinding) {
                    ForEach(IdleNotchAnimation.allCases) { option in
                        Text(option.displayName).tag(option)
                    }
                }
                if effectiveIdleAnimation == .cat {
                    Picker("Cat style", selection: $notchCatStyle) {
                        ForEach(NotchCatStyle.allCases) { option in
                            Text(option.displayName).tag(option)
                        }
                    }
                    NotchCatPreviewCard(style: notchCatStyle)
                }
                if isIdleAnimationOverridden {
                    Text("Overridden by Default view when minimised (\(closedNotchDefaultView.displayName)) in General settings.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } header: {
                HStack {
                    Text("Additional features")
                }
            }
        }
        .accentColor(.effectiveAccent)
        .navigationTitle("Appearance")
    }

    func checkVideoInput() -> Bool {
        if AVCaptureDevice.default(for: .video) != nil {
            return true
        }

        return false
    }
}

struct Advanced: View {
    @Default(.useCustomAccentColor) var useCustomAccentColor
    @Default(.customAccentColorData) var customAccentColorData
    @Default(.extendHoverArea) var extendHoverArea
    @Default(.showOnLockScreen) var showOnLockScreen
    @Default(.hideFromScreenRecording) var hideFromScreenRecording
    
    @State private var customAccentColor: Color = .accentColor
    @State private var selectedPresetColor: PresetAccentColor? = nil
    let icons: [String] = ["logo2"]
    @State private var selectedIcon: String = "logo2"
    
    // macOS accent colors
    enum PresetAccentColor: String, CaseIterable, Identifiable {
        case blue = "Blue"
        case purple = "Purple"
        case pink = "Pink"
        case red = "Red"
        case orange = "Orange"
        case yellow = "Yellow"
        case green = "Green"
        case graphite = "Graphite"
        
        var id: String { self.rawValue }
        
        var color: Color {
            switch self {
            case .blue: return Color(red: 0.0, green: 0.478, blue: 1.0)
            case .purple: return Color(red: 0.686, green: 0.322, blue: 0.871)
            case .pink: return Color(red: 1.0, green: 0.176, blue: 0.333)
            case .red: return Color(red: 1.0, green: 0.271, blue: 0.227)
            case .orange: return Color(red: 1.0, green: 0.584, blue: 0.0)
            case .yellow: return Color(red: 1.0, green: 0.8, blue: 0.0)
            case .green: return Color(red: 0.4, green: 0.824, blue: 0.176)
            case .graphite: return Color(red: 0.557, green: 0.557, blue: 0.576)
            }
        }
    }
    
    var body: some View {
        Form {
            Section {
                VStack(alignment: .leading, spacing: 16) {
                    // Toggle between system and custom
                    Picker("Accent color", selection: $useCustomAccentColor) {
                        Text("System").tag(false)
                        Text("Custom").tag(true)
                    }
                    .pickerStyle(.segmented)
                    
                    if !useCustomAccentColor {
                        // System accent info
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(spacing: 12) {
                                AccentCircleButton(
                                    isSelected: true,
                                    color: .accentColor,
                                    isSystemDefault: true
                                ) {}
                                
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("Using System Accent")
                                        .font(.body)
                                    Text("Your macOS system accent color")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                            }
                        }
                    } else {
                        // Custom color options
                        VStack(alignment: .leading, spacing: 12) {
                            Text("Color Presets")
                                .font(.caption)
                                .fontWeight(.semibold)
                                .foregroundStyle(.secondary)
                            
                            HStack(spacing: 12) {
                                ForEach(PresetAccentColor.allCases) { preset in
                                    AccentCircleButton(
                                        isSelected: selectedPresetColor == preset,
                                        color: preset.color,
                                        isMulticolor: false
                                    ) {
                                        selectedPresetColor = preset
                                        customAccentColor = preset.color
                                        saveCustomColor(preset.color)
                                        forceUiUpdate()
                                    }
                                }
                                Spacer()
                            }
                            
                            Divider()
                                .padding(.vertical, 4)
                            
                            // Custom color picker
                            HStack(spacing: 12) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("Pick a Color")
                                        .font(.body)
                                    Text("Choose any color")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                
                                Spacer()
                                
                                ColorPicker(selection: Binding(
                                    get: { customAccentColor },
                                    set: { newColor in
                                        customAccentColor = newColor
                                        selectedPresetColor = nil
                                        saveCustomColor(newColor)
                                        forceUiUpdate()
                                    }
                                ), supportsOpacity: false) {
                                    ZStack {
                                        Circle()
                                            .fill(customAccentColor)
                                            .frame(width: 32, height: 32)
                                        
                                        if selectedPresetColor == nil {
                                            Circle()
                                                .strokeBorder(.primary.opacity(0.3), lineWidth: 2)
                                                .frame(width: 32, height: 32)
                                        }
                                    }
                                }
                                .labelsHidden()
                            }
                        }
                    }
                }
                .padding(.vertical, 4)
            } header: {
                Text("Accent color")
            } footer: {
                Text("Choose between your system accent color or customize it with your own selection.")
                    .multilineTextAlignment(.trailing)
                    .foregroundStyle(.secondary)
                    .font(.caption)
            }
            .onAppear {
                initializeAccentColorState()
            }
            
            Section {
                Defaults.Toggle(key: .enableShadow) {
                    Text("Enable window shadow")
                }
                Defaults.Toggle(key: .cornerRadiusScaling) {
                    Text("Corner radius scaling")
                }
            } header: {
                Text("Window Appearance")
            }
            
            Section {
                HStack {
                    ForEach(icons, id: \.self) { icon in
                        Spacer()
                        VStack {
                            Image(icon)
                                .resizable()
                                .frame(width: 80, height: 80)
                                .background(
                                    RoundedRectangle(cornerRadius: 20, style: .circular)
                                        .strokeBorder(
                                            icon == selectedIcon ? Color.effectiveAccent : .clear,
                                            lineWidth: 2.5
                                        )
                                )

                            Text("Default")
                                .fontWeight(.medium)
                                .font(.caption)
                                .foregroundStyle(icon == selectedIcon ? .white : .secondary)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 3)
                                .background(
                                    Capsule()
                                        .fill(icon == selectedIcon ? Color.effectiveAccent : .clear)
                                )
                        }
                        .onTapGesture {
                            withAnimation {
                                selectedIcon = icon
                            }
                            NSApp.applicationIconImage = NSImage(named: icon)
                        }
                        Spacer()
                    }
                }
                .disabled(true)
            } header: {
                HStack {
                    Text("App icon")
                    customBadge(text: "Coming soon")
                }
            }
            
            Section {
                Defaults.Toggle(key: .extendHoverArea) {
                    Text("Extend hover area")
                }
                Defaults.Toggle(key: .hideTitleBar) {
                    Text("Hide title bar")
                }
                Defaults.Toggle(key: .showOnLockScreen) {
                    Text("Show notch on lock screen")
                }
                Defaults.Toggle(key: .hideFromScreenRecording) {
                    Text("Hide from screen recording")
                }
            } header: {
                Text("Window Behavior")
            }
        }
        .accentColor(.effectiveAccent)
        .navigationTitle("Advanced")
        .onAppear {
            loadCustomColor()
        }
    }
    
    private func forceUiUpdate() {
        // Force refresh the UI
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: Notification.Name("AccentColorChanged"), object: nil)
        }
    }
    
    private func saveCustomColor(_ color: Color) {
        let nsColor = NSColor(color)
        if let colorData = try? NSKeyedArchiver.archivedData(withRootObject: nsColor, requiringSecureCoding: false) {
            Defaults[.customAccentColorData] = colorData
            forceUiUpdate()
        }
    }
    
    private func loadCustomColor() {
        if let colorData = Defaults[.customAccentColorData],
           let nsColor = try? NSKeyedUnarchiver.unarchivedObject(ofClass: NSColor.self, from: colorData) {
            customAccentColor = Color(nsColor: nsColor)
            
            // Check if loaded color matches a preset
            selectedPresetColor = nil
            for preset in PresetAccentColor.allCases {
                if colorsAreEqual(Color(nsColor: nsColor), preset.color) {
                    selectedPresetColor = preset
                    break
                }
            }
        }
    }
    
    private func colorsAreEqual(_ color1: Color, _ color2: Color) -> Bool {
        let nsColor1 = NSColor(color1).usingColorSpace(.sRGB) ?? NSColor(color1)
        let nsColor2 = NSColor(color2).usingColorSpace(.sRGB) ?? NSColor(color2)
        
        return abs(nsColor1.redComponent - nsColor2.redComponent) < 0.01 &&
               abs(nsColor1.greenComponent - nsColor2.greenComponent) < 0.01 &&
               abs(nsColor1.blueComponent - nsColor2.blueComponent) < 0.01
    }
    
    private func initializeAccentColorState() {
        if !useCustomAccentColor {
            selectedPresetColor = nil // Multicolor is selected when useCustomAccentColor is false
        } else {
            loadCustomColor()
        }
    }
}

// MARK: - Accent Circle Button Component
struct AccentCircleButton: View {
    let isSelected: Bool
    let color: Color
    var isSystemDefault: Bool = false
    var isMulticolor: Bool = false
    let action: () -> Void
    
    var body: some View {
        Button(action: action) {
            ZStack {
                // Color circle
                Circle()
                    .fill(color)
                    .frame(width: 32, height: 32)
                
                // Subtle border
                Circle()
                    .strokeBorder(Color.primary.opacity(0.15), lineWidth: 1)
                    .frame(width: 32, height: 32)
                
                // Apple-style highlight ring around the middle when selected
                if isSelected {
                    Circle()
                        .strokeBorder(
                            Color.white.opacity(0.5),
                            lineWidth: 2
                        )
                        .frame(width: 28, height: 28)
                }
            }
        }
        .buttonStyle(.plain)
        .help(isSystemDefault ? "Use your macOS system accent color" : "")
    }
}

struct Shortcuts: View {
    var body: some View {
        Form {
            Section {
                KeyboardShortcuts.Recorder("Toggle Sneak Peek:", name: .toggleSneakPeek)
            } header: {
                Text("Media")
            } footer: {
                Text(
                    "Sneak Peek shows the media title and artist under the notch for a few seconds."
                )
                .multilineTextAlignment(.trailing)
                .foregroundStyle(.secondary)
                .font(.caption)
            }
            Section {
                KeyboardShortcuts.Recorder("Toggle Notch Open:", name: .toggleNotchOpen)
                KeyboardShortcuts.Recorder("Open Maccy Clipboard:", name: .clipboardHistoryPanel)
                KeyboardShortcuts.Recorder("Open AI Usage:", name: .openAIUsage)
                KeyboardShortcuts.Recorder("Open omnia in Notch:", name: .openOmniaNotch)
                KeyboardShortcuts.Recorder("Open Proton Pass:", name: .openProtonPass)
            } header: {
                Text("Notch")
            }
        }
        .accentColor(.effectiveAccent)
        .navigationTitle("Shortcuts")
    }
}

func proFeatureBadge() -> some View {
    Text("Upgrade to Pro")
        .foregroundStyle(Color(red: 0.545, green: 0.196, blue: 0.98))
        .font(.footnote.bold())
        .padding(.vertical, 3)
        .padding(.horizontal, 6)
        .background(
            RoundedRectangle(cornerRadius: 4).stroke(
                Color(red: 0.545, green: 0.196, blue: 0.98), lineWidth: 1))
}

func comingSoonTag() -> some View {
    Text("Coming soon")
        .foregroundStyle(.secondary)
        .font(.footnote.bold())
        .padding(.vertical, 3)
        .padding(.horizontal, 6)
        .background(Color(nsColor: .secondarySystemFill))
        .clipShape(.capsule)
}

func customBadge(text: String) -> some View {
    Text(text)
        .foregroundStyle(.secondary)
        .font(.footnote.bold())
        .padding(.vertical, 3)
        .padding(.horizontal, 6)
        .background(Color(nsColor: .secondarySystemFill))
        .clipShape(.capsule)
}

func warningBadge(_ text: String, _ description: String) -> some View {
    Section {
        HStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 22))
                .foregroundStyle(.yellow)
            VStack(alignment: .leading) {
                Text(text)
                    .font(.headline)
                Text(description)
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
    }
}

struct AIUsageSettings: View {
    @ObservedObject var manager = AIUsageManager.shared
    @Default(.enableAIUsage) var enableAIUsage
    @Default(.showAIUsageOnClosedNotch) var showAIUsageOnClosedNotch
    @Default(.aiUsageClosedNotchStyle) var aiUsageClosedNotchStyle
    @Default(.aiUsageShowRemaining) var aiUsageShowRemaining
    @Default(.aiUsageRefreshInterval) var aiUsageRefreshInterval
    @Default(.aiUsageCustomCLIPath) var aiUsageCustomCLIPath
    @Default(.aiUsagePinnedProvider) var aiUsagePinnedProvider
    @Default(.aiUsageClosedNotchMinPercent) var aiUsageClosedNotchMinPercent
    @Default(.enableCLIProxy) var enableCLIProxy
    @Default(.cliProxyBaseURL) var cliProxyBaseURL
    @Default(.enableLocalCodexBar) var enableLocalCodexBar
    @Default(.aiUsageAntigravityAllModels) var aiUsageAntigravityAllModels
    @Default(.closedNotchDefaultView) var closedNotchDefaultView

    @State private var cliProxyKeyInput: String = CLIProxyKeyStore.load()
    @State private var keySaveTask: Task<Void, Never>?

    private var isClosedNotchAIUsageEnabled: Bool {
        showAIUsageOnClosedNotch || closedNotchDefaultView == .aiUsage
    }

    var body: some View {
        Form {
            Section {
                Defaults.Toggle(key: .enableCLIProxy) {
                    Text("Enable CLIProxy")
                }
                .disabled(!enableAIUsage)

                TextField("Base URL", text: $cliProxyBaseURL, prompt: Text("https://cliproxy.tail20ea33.ts.net"))
                    .textFieldStyle(.roundedBorder)
                    .disabled(!enableAIUsage || !enableCLIProxy)

                HStack(spacing: 6) {
                    SecureField("Management Key", text: $cliProxyKeyInput, prompt: Text("Paste CLIProxy management key"))
                        .textFieldStyle(.roundedBorder)
                        .disabled(!enableAIUsage || !enableCLIProxy)
                        .onChange(of: cliProxyKeyInput) { _, newValue in
                            keySaveTask?.cancel()
                            keySaveTask = Task {
                                try? await Task.sleep(for: .milliseconds(450))
                                guard !Task.isCancelled else { return }
                                await MainActor.run {
                                    saveCLIProxyKey(newValue)
                                }
                            }
                        }
                        .onSubmit {
                            keySaveTask?.cancel()
                            saveCLIProxyKey(cliProxyKeyInput)
                        }

                    if !cliProxyKeyInput.isEmpty {
                        Button("Clear") {
                            keySaveTask?.cancel()
                            cliProxyKeyInput = ""
                            CLIProxyKeyStore.delete()
                            manager.cliProxyCredentialsChanged()
                        }
                        .disabled(!enableAIUsage || !enableCLIProxy)
                    }
                }

                Defaults.Toggle(key: .aiUsageAntigravityAllModels) {
                    Text("Show all Antigravity model groups (include non-Gemini)")
                }
                .disabled(!enableAIUsage || !enableCLIProxy)

                HStack {
                    Text("Status")
                    Spacer()
                    Text(manager.cliProxyStatus ?? (manager.isCLIProxyConfigured ? "Ready" : "Not configured"))
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(manager.cliProxyError != nil ? .red : (manager.isCLIProxyConfigured ? .green : .secondary))
                        .lineLimit(1)
                        .truncationMode(.tail)
                }

                HStack {
                    Button("Test & Refresh") {
                        keySaveTask?.cancel()
                        saveCLIProxyKey(cliProxyKeyInput)
                        manager.refresh()
                    }
                    .disabled(manager.isLoading || !enableAIUsage)

                    if let updated = manager.lastUpdated {
                        Spacer()
                        Text("Updated \(updated.formatted(date: .omitted, time: .shortened))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            } header: {
                Text("CLIProxy (Antigravity & Claude)")
            } footer: {
                Text("Fetches live 5h & weekly quotas via CLIProxy's management API over HTTPS. The management key is stored in a 0600 backup-excluded file in Application Support, never in UserDefaults.")
            }

            Section {
                Defaults.Toggle(key: .enableAIUsage) {
                    Text("Enable AI Usage Tab")
                }
                Defaults.Toggle(key: .showAIUsageOnClosedNotch) {
                    Text("Show usage readout when notch is closed")
                }
                .disabled(!enableAIUsage)

                if showAIUsageOnClosedNotch && closedNotchDefaultView != .automatic && closedNotchDefaultView != .aiUsage {
                    Text("Overridden by Default view when minimised (\(closedNotchDefaultView.displayName)) in General settings.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Picker("Closed-notch layout", selection: $aiUsageClosedNotchStyle) {
                    ForEach(AIUsageClosedNotchStyle.allCases, id: \.self) { style in
                        Text(style.displayName).tag(style)
                    }
                }
                .disabled(!enableAIUsage || !isClosedNotchAIUsageEnabled)

                if aiUsageClosedNotchStyle == .wings {
                    Picker("Closed-notch provider", selection: $aiUsagePinnedProvider) {
                        Text("Auto (highest usage)").tag("")
                        ForEach(manager.validProviders) { provider in
                            Text(provider.pickerDisplayName).tag(provider.id)
                        }
                        if !aiUsagePinnedProvider.isEmpty
                            && !manager.validProviders.contains(where: { $0.id == aiUsagePinnedProvider }) {
                            Text(aiUsagePinnedProvider.capitalized).tag(aiUsagePinnedProvider)
                        }
                    }
                    .disabled(!enableAIUsage || !isClosedNotchAIUsageEnabled)
                }

                Picker("Only show on closed notch when", selection: $aiUsageClosedNotchMinPercent) {
                    Text("Always").tag(Double(0))
                    Text("Usage ≥ 25%").tag(Double(25))
                    Text("Usage ≥ 50%").tag(Double(50))
                    Text("Usage ≥ 75%").tag(Double(75))
                    Text("Usage ≥ 85%").tag(Double(85))
                }
                .disabled(!enableAIUsage || !isClosedNotchAIUsageEnabled)
                Defaults.Toggle(key: .aiUsageShowRemaining) {
                    Text("Show remaining quota instead of used")
                }
                .disabled(!enableAIUsage)

                Picker("Refresh interval", selection: $aiUsageRefreshInterval) {
                    Text("1 minute").tag(TimeInterval(60))
                    Text("2 minutes").tag(TimeInterval(120))
                    Text("5 minutes").tag(TimeInterval(300))
                    Text("10 minutes").tag(TimeInterval(600))
                }
                .disabled(!enableAIUsage)
            } header: {
                Text("Display")
            }

            Section {
                Defaults.Toggle(key: .enableLocalCodexBar) {
                    Text("Auto-detect local CodexBar CLI")
                }
                .disabled(!enableAIUsage)

                HStack {
                    Text("CodexBar CLI")
                    Spacer()
                    if let path = manager.detectedCLIPath {
                        Text(path)
                            .font(.system(.caption, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    } else {
                        Text("Not detected (optional)")
                            .foregroundStyle(.secondary)
                    }
                }

                TextField("Custom codexbar path (optional)", text: $aiUsageCustomCLIPath)
                    .textFieldStyle(.roundedBorder)
                    .disabled(!enableAIUsage || !enableLocalCodexBar)
            } header: {
                Text("CodexBar (Optional)")
            } footer: {
                Text("Optionally supplements CLIProxy with local CodexBar providers (codexbar usage --format json).")
            }

            Section {
                KeyboardShortcuts.Recorder("Open AI Usage:", name: .openAIUsage)
            } header: {
                Text("Keyboard Shortcut")
            }
        }
        .navigationTitle("AI Usage")
        .onAppear {
            CLIProxyKeyStore.migrateFromDefaultsIfNeeded()
            cliProxyKeyInput = CLIProxyKeyStore.load()
        }
    }

    private func saveCLIProxyKey(_ rawValue: String) {
        let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            CLIProxyKeyStore.delete()
        } else {
            _ = CLIProxyKeyStore.save(trimmed)
        }
        manager.cliProxyCredentialsChanged()
    }
}

struct OmniaSettings: View {
    @ObservedObject var manager = OmniaManager.shared
    @Default(.enableOmnia) var enableOmnia
    @Default(.omniaHomeserverURL) var homeserverURL
    @Default(.omniaDefaultFilter) var defaultFilter
    @Default(.omniaMarkReadOnReply) var markReadOnReply
    @Default(.omniaMarkReadOnCopyCode) var markReadOnCopyCode
    @Default(.omniaClosedNotchMode) var closedNotchMode
    @Default(.omniaSneakPeekEnabled) var sneakPeekEnabled
    @Default(.omniaHidePreviewText) var hidePreviewText
    @Default(.omniaShow2FABanner) var show2FABanner
    @Default(.omniaShowCallAlerts) var showCallAlerts
    @Default(.closedNotchDefaultView) var closedNotchDefaultView

    @State private var useAccessToken: Bool = false
    @State private var username: String = ""
    @State private var password: String = ""
    @State private var accessToken: String = ""
    @State private var isAuthenticating: Bool = false
    @State private var authError: String? = nil

    var body: some View {
        Form {
            Section {
                Defaults.Toggle(key: .enableOmnia) {
                    Text("Enable omnia Tab")
                }

                if manager.isSignedIn {
                    HStack {
                        Text("Signed-In Account")
                        Spacer()
                        Text(manager.signedInUserID ?? "")
                            .font(.system(.caption, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }

                    HStack {
                        Text("Homeserver")
                        Spacer()
                        Text(manager.homeserverURL)
                            .font(.system(.caption, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }

                    HStack {
                        Text("Connection Status")
                        Spacer()
                        if let error = manager.connectionError {
                            Text(error)
                                .font(.caption)
                                .foregroundStyle(.red)
                                .lineLimit(1)
                                .truncationMode(.tail)
                        } else if manager.isSyncing {
                            HStack(spacing: 5) {
                                Circle()
                                    .fill(Color.green)
                                    .frame(width: 7, height: 7)
                                Text(manager.hasCompletedInitialSync ? "Connected" : "Syncing…")
                                    .font(.caption)
                                    .foregroundStyle(.green)
                            }
                        } else {
                            Text("Disconnected")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }

                    HStack(spacing: 10) {
                        Button("Reconnect") {
                            manager.reconnect()
                        }
                        .disabled(!enableOmnia)

                        if manager.isOmniaAppInstalled {
                            Button("Open omnia") {
                                manager.openOmniaApp()
                            }
                        }

                        Spacer()

                        Button("Sign out", role: .destructive) {
                            Task {
                                await manager.signOut()
                            }
                        }
                    }
                } else {
                    TextField("Homeserver URL", text: $homeserverURL, prompt: Text("https://hermes.tail20ea33.ts.net:8448"))
                        .textFieldStyle(.roundedBorder)

                    Picker("Sign-In Method", selection: $useAccessToken) {
                        Text("Password").tag(false)
                        Text("Access Token").tag(true)
                    }
                    .pickerStyle(.segmented)

                    if useAccessToken {
                        SecureField("Access Token", text: $accessToken, prompt: Text("Paste Matrix access token"))
                            .textFieldStyle(.roundedBorder)
                        Text("Password sign-in is recommended so boring.notch gets its own Matrix device ID. Reusing a token copied from omnia desktop shares its device queue and can disrupt call alerts, sync pokes, or encrypted messages.")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    } else {
                        TextField("Username", text: $username, prompt: Text("@user:server or username"))
                            .textFieldStyle(.roundedBorder)
                        SecureField("Password", text: $password, prompt: Text("Enter password"))
                            .textFieldStyle(.roundedBorder)
                    }

                    if let authError {
                        Text(authError)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }

                    HStack {
                        Button(useAccessToken ? "Sign in with token" : "Sign in") {
                            submitAuth()
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(isAuthenticating || !canSubmitAuth)

                        if isAuthenticating {
                            ProgressView()
                                .controlSize(.small)
                        }
                    }
                }
            } header: {
                Text("Account")
            } footer: {
                Text("Connect to your omnia homeserver to read and reply to bridged chats directly from the notch.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if !manager.bridgeIssues.isEmpty {
                Section {
                    ForEach(manager.bridgeIssues) { issue in
                        HStack(spacing: 8) {
                            if let network = issue.omniaNetwork {
                                OmniaNetworkBadgeView(network: network, size: 16, outlined: false)
                            } else {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .foregroundStyle(issue.severity == .error ? .red : .orange)
                            }
                            Text(issue.summary)
                                .font(.subheadline)
                            Spacer()
                            Text(issue.severity == .error ? "Error" : "Warning")
                                .font(.caption)
                                .foregroundStyle(issue.severity == .error ? .red : .orange)
                        }
                    }
                } header: {
                    Text("Bridge Health")
                }
            }

            Section {
                Picker("Default Filter", selection: $defaultFilter) {
                    ForEach(OmniaDefaultFilter.allCases, id: \.self) { filter in
                        Text(filter.displayName).tag(filter)
                    }
                }
                .disabled(!enableOmnia)

                Defaults.Toggle(key: .omniaMarkReadOnReply) {
                    Text("Mark Read on Reply")
                }
                .disabled(!enableOmnia)

                Defaults.Toggle(key: .omniaMarkReadOnCopyCode) {
                    Text("Mark Read on Copy Code")
                }
                .disabled(!enableOmnia)
            } header: {
                Text("Inbox")
            }

            Section {
                Picker("Closed-Notch Display", selection: $closedNotchMode) {
                    ForEach(OmniaClosedNotchMode.allCases, id: \.self) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                .disabled(!enableOmnia)

                if closedNotchMode == .unreadWhenIdle && closedNotchDefaultView != .automatic && closedNotchDefaultView != .omnia {
                    Text("Idle unread badge is overridden by Default view when minimised (\(closedNotchDefaultView.displayName)) in General settings.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Defaults.Toggle(key: .omniaSneakPeekEnabled) {
                    Text("Incoming Message Sneak Peeks")
                }
                .disabled(!enableOmnia || closedNotchMode == .off)

                Defaults.Toggle(key: .omniaHidePreviewText) {
                    Text("Hide Message Preview Text")
                }
                .disabled(!enableOmnia || closedNotchMode == .off || !sneakPeekEnabled)

                Defaults.Toggle(key: .omniaShow2FABanner) {
                    Text("Verification Code Auto-Banner")
                }
                .disabled(!enableOmnia)

                Defaults.Toggle(key: .omniaShowCallAlerts) {
                    Text("Incoming Call Alerts")
                }
                .disabled(!enableOmnia)
            } header: {
                Text("Closed Notch")
            } footer: {
                Text("When Hide Message Preview Text is on, sneak peeks show the sender name without message text.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section {
                KeyboardShortcuts.Recorder("Open omnia in Notch:", name: .openOmniaNotch)
            } header: {
                Text("Keyboard Shortcut")
            }
        }
        .accentColor(.effectiveAccent)
        .navigationTitle("omnia")
    }

    private var canSubmitAuth: Bool {
        let trimmedURL = homeserverURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedURL.isEmpty else { return false }
        if useAccessToken {
            return !accessToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        return !username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !password.isEmpty
    }

    private func submitAuth() {
        authError = nil
        isAuthenticating = true
        let url = homeserverURL
        let user = username
        let pass = password
        let token = accessToken
        let usingToken = useAccessToken

        Task {
            do {
                if usingToken {
                    try await manager.signInWithToken(homeserverURL: url, accessToken: token)
                } else {
                    try await manager.signIn(homeserverURL: url, username: user, password: pass)
                }
                password = ""
                accessToken = ""
            } catch {
                authError = error.localizedDescription
            }
            isAuthenticating = false
        }
    }
}

struct ProtonPassSettings: View {
    @ObservedObject var manager = ProtonPassManager.shared
    @Default(.enableProtonPass) var enableProtonPass
    @Default(.protonPassCustomCLIPath) var customCLIPath
    @Default(.protonPassKeepOpenSeconds) var keepOpenSeconds
    @Default(.protonPassClipboardClearSeconds) var clipboardClearSeconds
    @Default(.protonPassRequireBiometrics) var requireBiometrics
    @Default(.protonPassMatchBrowserTab) var matchBrowserTab
    @Default(.protonPassOfflineCache) var offlineCache
    @State private var unlockCode: String = ""

    private var statusText: String {
        switch manager.authState {
        case .idle:
            return manager.detectedCLIPath == nil ? "pass-cli not installed" : "Ready"
        case .checking:
            return "Checking session…"
        case .notInstalled:
            return "pass-cli not installed"
        case .notAuthenticated:
            return "Not signed in"
        case .loggingIn(_, let isFinishing):
            return isFinishing ? "Saving session…" : "Waiting for browser login…"
        case .sessionLocked:
            return "Session locked"
        case .authenticated:
            if manager.isAppLocked {
                return "Locked"
            }
            if let email = manager.accountEmail, !email.isEmpty {
                return "Signed in (\(email))"
            }
            return "Signed in · \(manager.items.count) items"
        case .error(let msg):
            return msg
        }
    }

    private var statusColor: Color {
        switch manager.authState {
        case .authenticated: return manager.isAppLocked ? .orange : .green
        case .notInstalled, .error: return .red
        case .notAuthenticated, .sessionLocked: return .orange
        case .idle, .checking, .loggingIn: return .secondary
        }
    }

    var body: some View {
        Form {
            Section {
                Defaults.Toggle(key: .enableProtonPass) {
                    Text("Enable Proton Pass Tab")
                }

                HStack {
                    Text("Session Status")
                    Spacer()
                    Text(statusText)
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(statusColor)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }

                if manager.authState == .sessionLocked || (manager.authState == .authenticated && manager.isAppLocked) {
                    if manager.authState == .sessionLocked {
                        SecureField("Unlock PIN or password", text: $unlockCode)
                            .textFieldStyle(.roundedBorder)
                            .onSubmit {
                                submitUnlock()
                            }
                    }

                    if let error = manager.errorMessage, !error.isEmpty {
                        Text(error)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }

                    HStack {
                        if manager.isAppLocked && manager.authState == .authenticated {
                            Button("Unlock with Touch ID") {
                                manager.unlockWithBiometrics()
                            }
                            .buttonStyle(.borderedProminent)
                            .disabled(manager.isLoading)
                        } else {
                            Button("Unlock Session") {
                                submitUnlock()
                            }
                            .buttonStyle(.borderedProminent)
                            .disabled(unlockCode.isEmpty || manager.isLoading)

                            if manager.isBiometricUnlockAvailable {
                                Button("Touch ID") {
                                    manager.unlockWithBiometrics()
                                }
                                .disabled(manager.isLoading)
                            }
                        }

                        Spacer()

                        Button("Sign Out", role: .destructive) {
                            unlockCode = ""
                            manager.logout()
                        }
                    }
                } else {
                    HStack {
                        if case .loggingIn = manager.authState {
                            Button("Cancel Sign-In") {
                                manager.cancelBrowserLogin()
                            }
                        } else if manager.authState == .authenticated {
                            Button("Refresh Vaults") {
                                manager.refresh(force: true)
                            }
                            .disabled(manager.isLoading)

                            Button("Lock Session") {
                                manager.lockSession()
                            }
                            .disabled(manager.isLoading)

                            Spacer()

                            Button("Sign Out", role: .destructive) {
                                manager.logout()
                            }
                        } else {
                            Button("Sign in via Browser") {
                                manager.startBrowserLogin()
                            }
                            .disabled(manager.detectedCLIPath == nil)

                            Button("Check Session") {
                                manager.refresh(force: true)
                            }
                            .disabled(manager.isLoading)
                        }
                    }
                }
            } header: {
                Text("Proton Pass")
            } footer: {
                Text("Uses Proton's official pass-cli (brew install protonpass/tap/pass-cli). Only non-secret vault metadata (titles, usernames, URLs) is saved locally for instant loading; decrypted secrets stay in memory only, are hidden from screen recording while visible, are evicted 2 minutes after closing the notch, and are wiped immediately on sleep or screen lock.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section {
                Defaults.Toggle(key: .protonPassOfflineCache) {
                    Text("Cache vault list offline for instant loading")
                }
                .disabled(!enableProtonPass)

                if offlineCache, let savedAt = manager.offlineCacheSavedAt {
                    HStack {
                        Text("Offline Cache")
                        Spacer()
                        Text("Saved \(savedAt.formatted(.relative(presentation: .named)))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Button("Clear") {
                            manager.clearOfflineCache()
                        }
                        .controlSize(.small)
                    }
                    .disabled(!enableProtonPass)
                }

                Defaults.Toggle(key: .protonPassRequireBiometrics) {
                    Text("Require Touch ID / Biometrics on unlock")
                }
                .disabled(!enableProtonPass)

                Defaults.Toggle(key: .protonPassMatchBrowserTab) {
                    Text("Suggest logins matching active browser tab domain")
                }
                .disabled(!enableProtonPass)

                Picker("Stay open after copying", selection: $keepOpenSeconds) {
                    Text("30 seconds").tag(30)
                    Text("60 seconds (Default)").tag(60)
                    Text("120 seconds").tag(120)
                    Text("Off (close normally)").tag(0)
                }
                .disabled(!enableProtonPass)

                Picker("Auto-clear copied secrets", selection: $clipboardClearSeconds) {
                    Text("15 seconds").tag(15)
                    Text("30 seconds (Default)").tag(30)
                    Text("60 seconds").tag(60)
                    Text("Never").tag(0)
                }
                .disabled(!enableProtonPass)
            } header: {
                Text("Behavior & Security")
            } footer: {
                Text("Keeping the notch open after copying lets you paste your email/username, then immediately click Password and TOTP without re-searching or losing focus. Copied secrets are restricted to this Mac (no Universal Clipboard Handoff) and marked concealed so clipboard managers ignore them.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section {
                HStack {
                    Text("Detected pass-cli")
                    Spacer()
                    if let path = manager.detectedCLIPath {
                        Text(path)
                            .font(.system(.caption, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    } else {
                        Text("Not detected")
                            .foregroundStyle(.secondary)
                    }
                }

                TextField("Custom pass-cli path (optional)", text: $customCLIPath, prompt: Text("/opt/homebrew/bin/pass-cli"))
                    .textFieldStyle(.roundedBorder)
            } header: {
                Text("CLI Binary")
            }

            Section {
                KeyboardShortcuts.Recorder("Open Proton Pass:", name: .openProtonPass)
            } header: {
                Text("Keyboard Shortcut")
            }
        }
        .accentColor(.effectiveAccent)
        .navigationTitle("Proton Pass")
    }

    private func submitUnlock() {
        let code = unlockCode
        guard !code.isEmpty else { return }
        unlockCode = ""
        manager.unlockSession(code: code)
    }
}

struct MaccySettings: View {
    @ObservedObject var manager = MaccyManager.shared
    @Default(.enableMaccyClipboard) var enableMaccyClipboard
    @Default(.maccyCustomDatabasePath) var customDatabasePath
    @Default(.maccyMaxItems) var maxItems
    @Default(.maccyPasteOnSelect) var pasteOnSelect
    @Default(.maccyCloseOnCopy) var closeOnCopy

    var body: some View {
        Form {
            Section {
                Defaults.Toggle(key: .enableMaccyClipboard) {
                    Text("Show Maccy tab in the notch")
                }

                Defaults.Toggle(key: .maccyCloseOnCopy) {
                    Text("Close notch after copying an item")
                }

                Defaults.Toggle(key: .maccyPasteOnSelect) {
                    Text("Paste automatically after copying (requires Accessibility)")
                }

                Picker("History items to load", selection: $maxItems) {
                    Text("50").tag(50)
                    Text("100").tag(100)
                    Text("150").tag(150)
                    Text("250").tag(250)
                    Text("500").tag(500)
                }
            } header: {
                Text("General")
            }

            Section {
                HStack {
                    Text("Detected source")
                    Spacer()
                    Text(manager.detectedSource.displayName)
                        .foregroundStyle(manager.detectedSource == .notFound ? .secondary : .primary)
                }

                if let path = manager.detectedDatabasePath {
                    HStack {
                        Text("Database path")
                        Spacer()
                        Text(path)
                            .font(.system(.caption, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }

                TextField(
                    "Custom Storage.sqlite path (optional)",
                    text: $customDatabasePath,
                    prompt: Text("~/Library/Containers/org.p0deje.Maccy/Data/Library/Application Support/Maccy/Storage.sqlite")
                )
                .textFieldStyle(.roundedBorder)

                HStack {
                    Button("Locate Storage.sqlite…") {
                        manager.pickCustomDatabase()
                    }
                    Button("Refresh Now") {
                        manager.refresh(force: true)
                    }
                    if manager.permissionDeniedPath != nil {
                        Button("Open Full Disk Access") {
                            manager.openFullDiskAccessSettings()
                        }
                    }
                    Spacer()
                }
            } header: {
                Text("Maccy Database")
            } footer: {
                Text("Reads Maccy's SQLite database in read-only mode (supports both Mac App Store and direct/Homebrew installs).")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section {
                KeyboardShortcuts.Recorder("Open Maccy Clipboard:", name: .clipboardHistoryPanel)
            } header: {
                Text("Keyboard Shortcut")
            }
        }
        .accentColor(.effectiveAccent)
        .navigationTitle("Maccy")
        .onAppear {
            manager.refresh(force: true)
        }
    }
}

struct OrviosSettings: View {
    @ObservedObject var orviosManager = OrviosManager.shared
    @Default(.enableOrviosIntegration) var enableOrviosIntegration
    @Default(.showOrviosInHeader) var showOrviosInHeader
    @Default(.showOrviosInBatteryPopover) var showOrviosInBatteryPopover
    @Default(.showOrviosHUDToasts) var showOrviosHUDToasts

    var body: some View {
        Form {
            Section {
                Defaults.Toggle(key: .enableOrviosIntegration) {
                    Text("Enable orvios integration")
                }

                HStack(spacing: 8) {
                    Circle()
                        .fill(orviosManager.isConnected ? Color.green : Color.secondary.opacity(0.45))
                        .frame(width: 8, height: 8)
                    Text(statusLabel)
                        .foregroundStyle(orviosManager.isConnected ? .primary : .secondary)
                    Spacer()
                    if orviosManager.isConnected {
                        Button("Open orvios Settings…") {
                            orviosManager.openSettings(utilityID: nil)
                        }
                        .controlSize(.small)
                    } else {
                        Button("Refresh") {
                            orviosManager.refreshState(requestRemoteSync: true)
                        }
                        .controlSize(.small)
                    }
                }
            } header: {
                Text("Notch Integration")
            } footer: {
                Text("Notch runs directly inside orvios with live utility controls, Charge Limit integration, and closed-notch HUD toasts.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section {
                Defaults.Toggle(key: .showOrviosInBatteryPopover) {
                    Text("Integrate Charge Limit into Battery popover & alerts")
                }
                .disabled(!enableOrviosIntegration)

                Defaults.Toggle(key: .showOrviosInHeader) {
                    Text("Show quick utility popover in open notch header")
                }
                .disabled(!enableOrviosIntegration)

                Defaults.Toggle(key: .showOrviosHUDToasts) {
                    Text("Show closed-notch HUD toasts for hotkeys & events")
                }
                .disabled(!enableOrviosIntegration)
            } header: {
                Text("Notch Surfaces")
            }
        }
        .accentColor(.effectiveAccent)
        .navigationTitle("orvios")
        .onAppear {
            orviosManager.refreshState(requestRemoteSync: true)
        }
    }

    private var statusLabel: String {
        if !enableOrviosIntegration {
            return "Integration disabled"
        }
        if orviosManager.isConnected, let snapshot = orviosManager.snapshot {
            return "Integrated in orvios v\(snapshot.appVersion) (\(snapshot.activeUtilitiesCount)/\(snapshot.utilities.count) active)"
        }
        if orviosManager.isOrviosRunning {
            return "Syncing with orvios…"
        }
        return "Notch integration paused"
    }
}

#Preview {
    HUD()
}
