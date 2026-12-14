//
//  Constants.swift
//  boringNotch
//
//  Created by Richard Kunkli on 2024. 10. 17..
//

import SwiftUI
import Defaults

private let availableDirectories = FileManager
    .default
    .urls(for: .documentDirectory, in: .userDomainMask)
let documentsDirectory = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
let bundleIdentifier = Bundle.main.bundleIdentifier!
let appVersion = "\(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "") (\(Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? ""))"

let temporaryDirectory = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
let spacing: CGFloat = 16

struct CustomVisualizer: Codable, Hashable, Equatable, Defaults.Serializable {
    let UUID: UUID
    var name: String
    var url: URL
    var speed: CGFloat = 1.0
}

enum CalendarSelectionState: Codable, Defaults.Serializable {
    case all
    case selected(Set<String>)
}

enum HideNotchOption: String, Defaults.Serializable {
    case always
    case nowPlayingOnly
    case never
}

// Define notification names at file scope
extension Notification.Name {
    static let mediaControllerChanged = Notification.Name("mediaControllerChanged")
}

// Media controller types for selection in settings
enum MediaControllerType: String, CaseIterable, Identifiable, Defaults.Serializable {
    case nowPlaying = "Now Playing"
    case appleMusic = "Apple Music"
    case spotify = "Spotify"
    case youtubeMusic = "YouTube Music"
    
    var id: String { self.rawValue }
}

// Sneak peek styles for selection in settings
enum SneakPeekStyle: String, CaseIterable, Identifiable, Defaults.Serializable {
    case standard = "Default"
    case inline = "Inline"
    
    var id: String { self.rawValue }
}

// Action to perform when Option (⌥) is held while pressing media keys
enum OptionKeyAction: String, CaseIterable, Identifiable, Defaults.Serializable {
    case openSettings = "Open System Settings"
    case showHUD = "Show HUD"
    case none = "No Action"

    var id: String { self.rawValue }
}

// Default view shown when the notch is minimised (closed)
enum ClosedNotchDefaultView: String, CaseIterable, Identifiable, Defaults.Serializable, Sendable {
    case automatic = "automatic"
    case music = "music"
    case aiUsage = "aiUsage"
    case omnia = "omnia"
    case face = "face"
    case cat = "cat"
    case none = "none"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .automatic: return "Automatic"
        case .music: return "Music"
        case .aiUsage: return "AI Usage"
        case .omnia: return "omnia Unread"
        case .face: return "Cool Face"
        case .cat: return "Notch Cat"
        case .none: return "None (Empty)"
        }
    }

    var description: String {
        switch self {
        case .automatic:
            return "Shows Music while playing, then falls back to AI Usage, omnia unread, or your idle animation based on each feature's closed-notch settings."
        case .music:
            return "Shows the music live activity while playing and keeps the notch blank when idle."
        case .aiUsage:
            return "Shows your AI Usage readout when minimised (stays blank if no usage data is available)."
        case .omnia:
            return "Shows the omnia unread badge when you have unread messages and stays blank when caught up."
        case .face:
            return "Shows the cool face animation when minimised."
        case .cat:
            return "Shows a cute animated cat that runs across the bar, lies down, and curls up to sleep when minimised."
        case .none:
            return "Keeps the minimised notch blank. Transient alerts such as HUDs, calls, and sneak peeks still appear if enabled."
        }
    }
}

// Idle animation shown in Automatic mode when no other closed-notch feature is active
enum IdleNotchAnimation: String, CaseIterable, Identifiable, Defaults.Serializable, Sendable {
    case none = "none"
    case face = "face"
    case cat = "cat"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .none: return "Off"
        case .face: return "Cool Face"
        case .cat: return "Notch Cat"
        }
    }
}

// Coat colorways for the animated notch cat
enum NotchCatStyle: String, CaseIterable, Identifiable, Defaults.Serializable, Sendable {
    case ginger = "ginger"
    case white = "white"
    case tuxedo = "tuxedo"
    case calico = "calico"
    case gray = "gray"
    case void = "void"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .ginger: return "Ginger"
        case .white: return "Snow"
        case .tuxedo: return "Tuxedo"
        case .calico: return "Calico"
        case .gray: return "Gray Tabby"
        case .void: return "Black Cat"
        }
    }
}

extension Defaults.Keys {
    // MARK: General
    static let menubarIcon = Key<Bool>("menubarIcon", default: true)
    static let showOnAllDisplays = Key<Bool>("showOnAllDisplays", default: false)
    static let automaticallySwitchDisplay = Key<Bool>("automaticallySwitchDisplay", default: true)
    static let releaseName = Key<String>("releaseName", default: "Flying Rabbit 🐇🪽")
    
    // MARK: Behavior
    static let minimumHoverDuration = Key<TimeInterval>("minimumHoverDuration", default: 0.3)
    static let enableHaptics = Key<Bool>("enableHaptics", default: true)
    static let openNotchOnHover = Key<Bool>("openNotchOnHover", default: true)
    static let extendHoverArea = Key<Bool>("extendHoverArea", default: false)
    static let notchHeightMode = Key<WindowHeightMode>(
        "notchHeightMode",
        default: WindowHeightMode.matchRealNotchSize
    )
    static let nonNotchHeightMode = Key<WindowHeightMode>(
        "nonNotchHeightMode",
        default: WindowHeightMode.matchMenuBar
    )
    static let nonNotchHeight = Key<CGFloat>("nonNotchHeight", default: 32)
    static let notchHeight = Key<CGFloat>("notchHeight", default: 32)
    //static let openLastTabByDefault = Key<Bool>("openLastTabByDefault", default: false)
    static let closedNotchDefaultView = Key<ClosedNotchDefaultView>(
        "closedNotchDefaultView",
        default: .automatic
    )
    static let closedNotchAllowMusicOverride = Key<Bool>(
        "closedNotchAllowMusicOverride",
        default: false
    )
    static let showOnLockScreen = Key<Bool>("showOnLockScreen", default: false)
    static let hideFromScreenRecording = Key<Bool>("hideFromScreenRecording", default: false)
    
    // MARK: Appearance
    static let showEmojis = Key<Bool>("showEmojis", default: false)
    //static let alwaysShowTabs = Key<Bool>("alwaysShowTabs", default: true)
    static let showMirror = Key<Bool>("showMirror", default: false)
    static let mirrorShape = Key<MirrorShapeEnum>("mirrorShape", default: MirrorShapeEnum.rectangle)
    static let settingsIconInNotch = Key<Bool>("settingsIconInNotch", default: true)
    static let lightingEffect = Key<Bool>("lightingEffect", default: true)
    static let enableShadow = Key<Bool>("enableShadow", default: true)
    static let cornerRadiusScaling = Key<Bool>("cornerRadiusScaling", default: true)

    static let showNotHumanFace = Key<Bool>("showNotHumanFace", default: false)
    static let idleNotchAnimation = Key<IdleNotchAnimation?>("idleNotchAnimation", default: nil)
    static let notchCatStyle = Key<NotchCatStyle>("notchCatStyle", default: .ginger)
    static let tileShowLabels = Key<Bool>("tileShowLabels", default: false)
    static let showCalendar = Key<Bool>("showCalendar", default: false)
    static let hideCompletedReminders = Key<Bool>("hideCompletedReminders", default: true)
    static let sliderColor = Key<SliderColorEnum>(
        "sliderUseAlbumArtColor",
        default: SliderColorEnum.white
    )
    static let playerColorTinting = Key<Bool>("playerColorTinting", default: true)
    static let useMusicVisualizer = Key<Bool>("useMusicVisualizer", default: true)
    static let customVisualizers = Key<[CustomVisualizer]>("customVisualizers", default: [])
    static let selectedVisualizer = Key<CustomVisualizer?>("selectedVisualizer", default: nil)
    
    // MARK: Gestures
    static let enableGestures = Key<Bool>("enableGestures", default: true)
    static let closeGestureEnabled = Key<Bool>("closeGestureEnabled", default: true)
    static let gestureSensitivity = Key<CGFloat>("gestureSensitivity", default: 200.0)
    
    // MARK: Media playback
    static let coloredSpectrogram = Key<Bool>("coloredSpectrogram", default: true)
    static let enableSneakPeek = Key<Bool>("enableSneakPeek", default: false)
    static let sneakPeekStyles = Key<SneakPeekStyle>("sneakPeekStyles", default: .standard)
    static let waitInterval = Key<Double>("waitInterval", default: 3)
    static let showShuffleAndRepeat = Key<Bool>("showShuffleAndRepeat", default: false)
    static let enableLyrics = Key<Bool>("enableLyrics", default: false)
    static let musicControlSlots = Key<[MusicControlButton]>(
        "musicControlSlots",
        default: MusicControlButton.defaultLayout
    )
    static let musicControlSlotLimit = Key<Int>(
        "musicControlSlotLimit",
        default: MusicControlButton.defaultLayout.count
    )
    
    // MARK: Battery
    static let showPowerStatusNotifications = Key<Bool>("showPowerStatusNotifications", default: true)
    static let showBatteryIndicator = Key<Bool>("showBatteryIndicator", default: true)
    static let showBatteryPercentage = Key<Bool>("showBatteryPercentage", default: true)
    static let showPowerStatusIcons = Key<Bool>("showPowerStatusIcons", default: true)
    
    // MARK: Downloads
    static let enableDownloadListener = Key<Bool>("enableDownloadListener", default: true)
    static let enableSafariDownloads = Key<Bool>("enableSafariDownloads", default: true)
    static let selectedDownloadIndicatorStyle = Key<DownloadIndicatorStyle>("selectedDownloadIndicatorStyle", default: DownloadIndicatorStyle.progress)
    static let selectedDownloadIconStyle = Key<DownloadIconStyle>("selectedDownloadIconStyle", default: DownloadIconStyle.onlyAppIcon)
    
    // MARK: HUD
    static let hudReplacement = Key<Bool>("hudReplacement", default: false)
    static let inlineHUD = Key<Bool>("inlineHUD", default: false)
    static let enableGradient = Key<Bool>("enableGradient", default: false)
    static let systemEventIndicatorShadow = Key<Bool>("systemEventIndicatorShadow", default: false)
    static let systemEventIndicatorUseAccent = Key<Bool>("systemEventIndicatorUseAccent", default: false)
    static let showOpenNotchHUD = Key<Bool>("showOpenNotchHUD", default: true)
    static let showOpenNotchHUDPercentage = Key<Bool>("showOpenNotchHUDPercentage", default: true)
    static let showClosedNotchHUDPercentage = Key<Bool>("showClosedNotchHUDPercentage", default: false)
    // Option key modifier behaviour for media keys
    static let optionKeyAction = Key<OptionKeyAction>("optionKeyAction", default: OptionKeyAction.openSettings)
    
    // MARK: Shelf
    static let boringShelf = Key<Bool>("boringShelf", default: true)
    static let openShelfByDefault = Key<Bool>("openShelfByDefault", default: true)
    static let shelfTapToOpen = Key<Bool>("shelfTapToOpen", default: true)
    static let quickShareProvider = Key<String>("quickShareProvider", default: QuickShareProvider.defaultProvider.id)
    static let copyOnDrag = Key<Bool>("copyOnDrag", default: false)
    static let autoRemoveShelfItems = Key<Bool>("autoRemoveShelfItems", default: false)
    static let expandedDragDetection = Key<Bool>("expandedDragDetection", default: true)
    
    // MARK: Calendar
    static let calendarSelectionState = Key<CalendarSelectionState>("calendarSelectionState", default: .all)
    static let hideAllDayEvents = Key<Bool>("hideAllDayEvents", default: false)
    static let showFullEventTitles = Key<Bool>("showFullEventTitles", default: false)
    static let autoScrollToNextEvent = Key<Bool>("autoScrollToNextEvent", default: true)
    
    // MARK: Fullscreen Media Detection
    static let hideNotchOption = Key<HideNotchOption>("hideNotchOption", default: .nowPlayingOnly)
    
    // MARK: Media Controller
    static let mediaController = Key<MediaControllerType>("mediaController", default: defaultMediaController)
    static let prioritizeMusicAppsOverBrowsers = Key<Bool>("prioritizeMusicAppsOverBrowsers", default: true)
    
    // MARK: Advanced Settings
    static let useCustomAccentColor = Key<Bool>("useCustomAccentColor", default: false)
    static let customAccentColorData = Key<Data?>("customAccentColorData", default: nil)
    // Show or hide the title bar
    static let hideTitleBar = Key<Bool>("hideTitleBar", default: true)
    
    // Helper to determine the default media controller based on NowPlaying deprecation status
    static var defaultMediaController: MediaControllerType {
        if MusicManager.shared.isNowPlayingDeprecated {
            return .appleMusic
        } else {
            return .nowPlaying
        }
    }

    // MARK: AI Usage
    static let enableAIUsage = Key<Bool>("enableAIUsage", default: true)
    static let showAIUsageOnClosedNotch = Key<Bool>("showAIUsageOnClosedNotch", default: true)
    static let aiUsageClosedNotchStyle = Key<AIUsageClosedNotchStyle>("aiUsageClosedNotchStyle", default: .wings)
    static let aiUsageShowRemaining = Key<Bool>("aiUsageShowRemaining", default: false)
    static let aiUsageRefreshInterval = Key<TimeInterval>("aiUsageRefreshInterval", default: 120)
    static let aiUsageCustomCLIPath = Key<String>("aiUsageCustomCLIPath", default: "")
    static let aiUsagePinnedProvider = Key<String>("aiUsagePinnedProvider", default: "")
    static let aiUsageClosedNotchMinPercent = Key<Double>("aiUsageClosedNotchMinPercent", default: 0)

    // MARK: CLIProxy
    static let enableCLIProxy = Key<Bool>("enableCLIProxy", default: true)
    static let cliProxyBaseURL = Key<String>("cliProxyBaseURL", default: "https://cliproxy.tail20ea33.ts.net")
    static let cliProxyManagementKey = Key<String>("cliProxyManagementKey", default: "")

    // MARK: Proton Pass
    static let enableProtonPass = Key<Bool>("enableProtonPass", default: true)
    static let protonPassCustomCLIPath = Key<String>("protonPassCustomCLIPath", default: "")
    static let protonPassClipboardClearSeconds = Key<Int>("protonPassClipboardClearSeconds", default: 30)
    static let protonPassKeepOpenSeconds = Key<Int>("protonPassKeepOpenSeconds", default: 60)
    static let protonPassRecentItemIDs = Key<[String]>("protonPassRecentItemIDs", default: [])

    // MARK: Maccy Clipboard
    static let enableMaccyClipboard = Key<Bool>("enableMaccyClipboard", default: true)
    static let maccyCustomDatabasePath = Key<String>("maccyCustomDatabasePath", default: "")
    static let maccyMaxItems = Key<Int>("maccyMaxItems", default: 150)
    static let maccyPasteOnSelect = Key<Bool>("maccyPasteOnSelect", default: false)
    static let maccyCloseOnCopy = Key<Bool>("maccyCloseOnCopy", default: true)

    // MARK: orvios Integration
    static let enableOrviosIntegration = Key<Bool>("enableOrviosIntegration", default: true)
    static let showOrviosInHeader = Key<Bool>("showOrviosInHeader", default: true)
    static let showOrviosInBatteryPopover = Key<Bool>("showOrviosInBatteryPopover", default: true)
    static let showOrviosHUDToasts = Key<Bool>("showOrviosHUDToasts", default: true)

    // MARK: Fork & Upstream Updates
    static let enableForkAutoUpdates = Key<Bool>("enableForkAutoUpdates", default: true)
    static let enableUpstreamUpdateCheck = Key<Bool>("enableUpstreamUpdateCheck", default: true)

    static let didClearLegacyURLCacheV1 = Key<Bool>("didClearLegacyURLCache_v1", default: false)
}
