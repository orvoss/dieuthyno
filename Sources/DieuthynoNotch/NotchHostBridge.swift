import AppKit
import Defaults
import DieuthynoCore
import SwiftUI

/// Every settings page from boring.notch exposed cleanly for dieuthyno's unified Settings sidebar.
public enum NotchSettingsTab: String, CaseIterable, Hashable, Identifiable, Sendable {
    case general
    case appearance
    case media
    case calendar
    case hud
    case battery
    case shelf
    case clipboard
    case aiUsage
    case omnia
    case protonPass
    case integration
    case shortcuts
    case advanced
    case about

    public var id: String { rawValue }

    /// Tabs shown in dieuthyno's Settings sidebar. `.integration` and `.about` stay as cases so existing
    /// deep links keep compiling, but their controls live in General and Advanced.
    public static let primaryTabs: [NotchSettingsTab] = [
        .general, .appearance, .media, .calendar, .hud, .battery, .shelf,
        .clipboard, .aiUsage, .omnia, .protonPass, .shortcuts, .advanced
    ]

    public var title: String {
        switch self {
        case .general: return "General"
        case .appearance: return "Appearance"
        case .media: return "Media"
        case .calendar: return "Calendar"
        case .hud: return "HUDs"
        case .battery: return "Battery"
        case .shelf: return "Shelf"
        case .clipboard: return "Clipboard"
        case .aiUsage: return "AI Usage"
        case .omnia: return "omnia"
        case .protonPass: return "Proton Pass"
        case .integration: return "Notch Hub"
        case .shortcuts: return "Shortcuts"
        case .advanced: return "Advanced"
        case .about: return "About"
        }
    }

    public var symbolName: String {
        switch self {
        case .general: return "macbook.gen2"
        case .appearance: return "eye"
        case .media: return "play.laptopcomputer"
        case .calendar: return "calendar"
        case .hud: return "dial.medium.fill"
        case .battery: return "battery.100.bolt"
        case .shelf: return "books.vertical"
        case .clipboard: return "doc.on.clipboard"
        case .aiUsage: return "chart.bar.fill"
        case .omnia: return "bubble.left.and.bubble.right.fill"
        case .protonPass: return "key.fill"
        case .integration: return "square.grid.2x2"
        case .shortcuts: return "keyboard"
        case .advanced: return "gearshape.2"
        case .about: return "info.circle"
        }
    }
}

/// Public sidebar label that preserves the custom omnia glyph in dieuthyno's Settings sidebar.
public struct NotchSettingsSidebarLabel: View {
    public let tab: NotchSettingsTab

    public init(tab: NotchSettingsTab) {
        self.tab = tab
    }

    public var body: some View {
        if tab == .omnia {
            Label {
                Text(tab.title)
            } icon: {
                OmniaLogoIcon(size: 13, color: OmniaBrand.purple)
            }
        } else {
            Label(tab.title, systemImage: tab.symbolName)
        }
    }
}

/// Public detail view rendered inside dieuthyno's unified Settings window for any Notch tab.
public struct NotchSettingsDetailView: View {
    public let tab: NotchSettingsTab

    public init(tab: NotchSettingsTab) {
        self.tab = tab
    }

    public var body: some View {
        Group {
            switch tab {
            case .general:
                GeneralSettings()
            case .appearance:
                Appearance()
            case .media:
                Media()
            case .calendar:
                CalendarSettings()
            case .hud:
                HUD()
            case .battery:
                Charge()
            case .shelf:
                Shelf()
            case .clipboard:
                MaccySettings()
            case .aiUsage:
                AIUsageSettings()
            case .omnia:
                OmniaSettings()
            case .protonPass:
                ProtonPassSettings()
            case .integration:
                GeneralSettings()
            case .shortcuts:
                Shortcuts()
            case .advanced:
                Advanced()
            case .about:
                Advanced()
            }
        }
        .environmentObject(NotchController.shared.vm)
        .formStyle(.grouped)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Snapshot of dieuthyno's own AppUpdateManager state surfaced inside the Notch header.
public struct NotchUpdateSnapshot: Equatable, Sendable {
    public var hasUpdate: Bool
    public var isChecking: Bool
    public var isDownloading: Bool
    public var isInstalling: Bool
    public var downloadProgress: Double
    public var shortSha: String?
    public var title: String
    public var noteLines: [String]
    public var formattedSize: String?
    public var installedBuildLabel: String
    public var statusText: String
    public var errorMessage: String?

    public var isBusy: Bool {
        isDownloading || isInstalling
    }

    public static let empty = NotchUpdateSnapshot(
        hasUpdate: false,
        isChecking: false,
        isDownloading: false,
        isInstalling: false,
        downloadProgress: 0,
        shortSha: nil,
        title: "",
        noteLines: [],
        formattedSize: nil,
        installedBuildLabel: "",
        statusText: "Not checked yet",
        errorMessage: nil
    )

    public init(
        hasUpdate: Bool,
        isChecking: Bool,
        isDownloading: Bool,
        isInstalling: Bool,
        downloadProgress: Double,
        shortSha: String?,
        title: String,
        noteLines: [String],
        formattedSize: String?,
        installedBuildLabel: String,
        statusText: String,
        errorMessage: String?
    ) {
        self.hasUpdate = hasUpdate
        self.isChecking = isChecking
        self.isDownloading = isDownloading
        self.isInstalling = isInstalling
        self.downloadProgress = downloadProgress
        self.shortSha = shortSha
        self.title = title
        self.noteLines = noteLines
        self.formattedSize = formattedSize
        self.installedBuildLabel = installedBuildLabel
        self.statusText = statusText
        self.errorMessage = errorMessage
    }
}

/// Host callbacks wired by dieuthyno's AppDelegate so all Notch views integrate seamlessly in-process.
@MainActor
public final class NotchHostActions: ObservableObject {
    public static let shared = NotchHostActions()

    @Published public var updateSnapshot: NotchUpdateSnapshot = .empty
    @Published public var menuBarIconVisible: Bool = true
    @Published public var launchAtLoginEnabled: Bool = false
    @Published public var autoCheckUpdatesEnabled: Bool = true

    public var openSettings: ((NotchSettingsTab?) -> Void)?
    public var openDieuthynoUtilitySettings: ((String?) -> Void)?
    public var setMenuBarIconVisible: ((Bool) -> Void)?
    public var setLaunchAtLoginEnabled: ((Bool) -> Void)?
    public var setAutoCheckUpdatesEnabled: ((Bool) -> Void)?
    public var checkForUpdates: (() -> Void)?
    public var downloadAndInstallUpdate: (() -> Void)?
    public var cancelUpdate: (() -> Void)?
    public var openReleasePage: (() -> Void)?
    /// Builds the host's shortcut recorder control for a binding and its `ShortcutRegistry` ID.
    public var makeShortcutRecorder: ((Binding<GlobalHotkey?>, String) -> AnyView)?

    private init() {}
}

/// Compatibility shim replacing boring.notch's standalone SettingsWindowController so every
/// internal gear button and deep link opens dieuthyno's unified Settings window directly.
@MainActor
final class SettingsWindowController {
    static let shared = SettingsWindowController()
    private init() {}

    func showWindow(tab: NotchSettingsTab? = nil) {
        NotchHostActions.shared.openSettings?(tab ?? .general)
    }
}
