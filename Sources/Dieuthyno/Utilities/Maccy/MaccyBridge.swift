import AppKit
import CoreGraphics
import Foundation
import DieuthynoCore

/// Everything dieuthyno knows about the Maccy installation at one moment in time.
public struct MaccyBridgeState: Equatable, Sendable {
    public var applicationURL: URL?
    public var isRunning: Bool
    public var preferences: MaccyPreferencesSnapshot
    /// Path of the plist the preferences were read from, or `nil` when they came from
    /// `UserDefaults` (or defaults only).
    public var preferencesSourcePath: String?
    /// `true` when Maccy is sandboxed (Maccy 2.x across all channels, as well as the Mac App
    /// Store build), whose preferences live in a container that dieuthyno must not write to.
    public var isSandboxed: Bool
    /// `true` when the installed Maccy bundle carries a Mac App Store receipt.
    public var hasAppStoreReceipt: Bool
    /// Whether Maccy's preferences plist could be read, was blocked by macOS App Data privacy,
    /// or was not found on disk.
    public var preferencesAccess: MaccyPreferencesAccess

    public var installationState: MaccyInstallationState {
        MaccyInstallationState.resolve(isInstalled: applicationURL != nil, isRunning: isRunning)
    }

    public static let notDetected = MaccyBridgeState(
        applicationURL: nil,
        isRunning: false,
        preferences: MaccyPreferencesSnapshot(),
        preferencesSourcePath: nil,
        isSandboxed: false,
        hasAppStoreReceipt: false,
        preferencesAccess: .unavailable
    )
}

/// Result of trying to change one of Maccy's preferences from dieuthyno.
public enum MaccyPreferenceWriteOutcome: Equatable, Sendable {
    /// Written; Maccy is not running so it picks the value up on its next launch.
    case applied
    /// Written, but the running Maccy may only notice after a restart.
    case restartRecommended
    /// Sandboxed (App Store) Maccy: the user must change it in Maccy's own Settings window.
    case manualActionRequired
    case failed
}

public enum MaccyTriggerResult: Equatable, Sendable {
    case posted
    case notInstalled
    case notRunning
    case launchFailed
    case eventCreationFailed
}

/// Talks to the Maccy app: detection, launch / quit, reading its preferences, and opening its
/// history popup by pressing Maccy's global shortcut.
@MainActor
public final class MaccyBridge {
    public static let websiteURL = URL(string: "https://maccy.app")

    private static let launchPollInterval: Duration = .milliseconds(50)
    private static let launchMaxPollAttempts: Int = 50 // ~2.5s
    private static let postLaunchSettleDelay: Duration = .milliseconds(250)
    private static let dismissSettleDelay: Duration = .milliseconds(80)
    private static let modifierReleasePollInterval: Duration = .milliseconds(20)
    private static let modifierReleaseMaxAttempts: Int = 12 // ~240ms

    public init() {}

    // MARK: - Detection

    public func installedApplicationURL() -> URL? {
        let fileManager = FileManager.default
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: MaccyDefaultsParser.bundleIdentifier),
           fileManager.fileExists(atPath: url.path) {
            return url
        }

        let candidates = [
            URL(fileURLWithPath: "/Applications/Maccy.app", isDirectory: true),
            fileManager.homeDirectoryForCurrentUser
                .appendingPathComponent("Applications", isDirectory: true)
                .appendingPathComponent("Maccy.app", isDirectory: true)
        ]
        return candidates.first { fileManager.fileExists(atPath: $0.path) }
    }

    public func runningApplication() -> NSRunningApplication? {
        NSRunningApplication
            .runningApplications(withBundleIdentifier: MaccyDefaultsParser.bundleIdentifier)
            .first { !$0.isTerminated }
    }

    public var isRunning: Bool {
        runningApplication() != nil
    }

    /// Lightweight initial state (app presence + running status only, no blocking plist disk I/O)
    /// suitable for synchronous startup on `@MainActor`.
    public func quickState() -> MaccyBridgeState {
        let applicationURL = installedApplicationURL()
        return MaccyBridgeState(
            applicationURL: applicationURL,
            isRunning: isRunning,
            preferences: MaccyPreferencesSnapshot(),
            preferencesSourcePath: nil,
            isSandboxed: false,
            hasAppStoreReceipt: false,
            preferencesAccess: .unavailable
        )
    }

    /// Reads installation, run state, and preferences off `@MainActor` so container plist I/O
    /// and TCC checks never stall the UI thread.
    public func readCurrentState() async -> MaccyBridgeState {
        let applicationURL = installedApplicationURL()
        let running = isRunning
        let containerDir = containerDirectoryURL
        let containerPlist = containerPreferencesURL
        let directPlist = directPreferencesURL

        let preferences = await Task.detached(priority: .utility) {
            Self.readPreferencesOffMain(
                applicationURL: applicationURL,
                containerDirectoryURL: containerDir,
                containerPreferencesURL: containerPlist,
                directPreferencesURL: directPlist
            )
        }.value

        return MaccyBridgeState(
            applicationURL: applicationURL,
            isRunning: running,
            preferences: preferences.snapshot,
            preferencesSourcePath: preferences.sourcePath,
            isSandboxed: preferences.isSandboxed,
            hasAppStoreReceipt: preferences.hasAppStoreReceipt,
            preferencesAccess: preferences.access
        )
    }

    /// Synchronous convenience read for tests or explicit call sites.
    public func currentState() -> MaccyBridgeState {
        let applicationURL = installedApplicationURL()
        let running = isRunning
        let preferences = Self.readPreferencesOffMain(
            applicationURL: applicationURL,
            containerDirectoryURL: containerDirectoryURL,
            containerPreferencesURL: containerPreferencesURL,
            directPreferencesURL: directPreferencesURL
        )
        return MaccyBridgeState(
            applicationURL: applicationURL,
            isRunning: running,
            preferences: preferences.snapshot,
            preferencesSourcePath: preferences.sourcePath,
            isSandboxed: preferences.isSandboxed,
            hasAppStoreReceipt: preferences.hasAppStoreReceipt,
            preferencesAccess: preferences.access
        )
    }

    // MARK: - Preferences

    private struct PreferencesRead: Sendable {
        let snapshot: MaccyPreferencesSnapshot
        let sourcePath: String?
        let isSandboxed: Bool
        let hasAppStoreReceipt: Bool
        let access: MaccyPreferencesAccess
    }

    private struct ReadablePreferencesCandidate {
        let snapshot: MaccyPreferencesSnapshot
        let sourcePath: String
        let isContainer: Bool
        let modificationDate: Date
    }

    private var containerDirectoryURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Containers", isDirectory: true)
            .appendingPathComponent(MaccyDefaultsParser.bundleIdentifier, isDirectory: true)
    }

    private var containerPreferencesURL: URL {
        containerDirectoryURL.appendingPathComponent(
            "Data/Library/Preferences/\(MaccyDefaultsParser.bundleIdentifier).plist"
        )
    }

    private var directPreferencesURL: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(
            "Library/Preferences/\(MaccyDefaultsParser.bundleIdentifier).plist"
        )
    }

    /// Attempts to read both the sandboxed-container plist and the direct plist without pre-gating
    /// on `fileExists(atPath:)` (which hides `EPERM`/`EACCES` under macOS App Data TCC).
    /// Picks the most recently modified readable plist, or explicitly surfaces `.permissionDenied`
    /// if the container plist was blocked by macOS.
    private nonisolated static func readPreferencesOffMain(
        applicationURL: URL?,
        containerDirectoryURL: URL,
        containerPreferencesURL: URL,
        directPreferencesURL: URL
    ) -> PreferencesRead {
        let fileManager = FileManager.default
        let hasAppStoreReceipt = applicationURL.map {
            fileManager.fileExists(atPath: $0.appendingPathComponent("Contents/_MASReceipt/receipt").path)
        } ?? false

        let containerExists = fileManager.fileExists(atPath: containerDirectoryURL.path)
        let entries: [(url: URL, isContainer: Bool)] = [
            (url: containerPreferencesURL, isContainer: true),
            (url: directPreferencesURL, isContainer: false)
        ]

        var readableCandidates: [ReadablePreferencesCandidate] = []
        var containerPermissionDenied = false

        for entry in entries {
            do {
                let data = try Data(contentsOf: entry.url)
                guard let snapshot = MaccyDefaultsParser.parse(plistData: data) else {
                    continue
                }
                let date = (try? entry.url.resourceValues(forKeys: [.contentModificationDateKey]))?
                    .contentModificationDate ?? .distantPast
                readableCandidates.append(
                    ReadablePreferencesCandidate(
                        snapshot: snapshot,
                        sourcePath: entry.url.path,
                        isContainer: entry.isContainer,
                        modificationDate: date
                    )
                )
            } catch {
                if MaccyDefaultsParser.isPermissionDeniedError(error) {
                    if entry.isContainer {
                        containerPermissionDenied = true
                    } else if readableCandidates.isEmpty {
                        containerPermissionDenied = true
                    }
                }
            }
        }

        // If the sandboxed container plist was blocked by macOS App Data TCC, surface that
        // explicitly rather than silently falling back to a stale legacy direct plist.
        if containerPermissionDenied {
            return PreferencesRead(
                snapshot: MaccyPreferencesSnapshot(),
                sourcePath: nil,
                isSandboxed: true,
                hasAppStoreReceipt: hasAppStoreReceipt,
                access: .permissionDenied
            )
        }

        if let newest = readableCandidates.max(by: { $0.modificationDate < $1.modificationDate }) {
            return PreferencesRead(
                snapshot: newest.snapshot,
                sourcePath: newest.sourcePath,
                isSandboxed: hasAppStoreReceipt || newest.isContainer,
                hasAppStoreReceipt: hasAppStoreReceipt,
                access: .readable
            )
        }

        let fallbackSnapshot: MaccyPreferencesSnapshot
        if let suite = UserDefaults(suiteName: MaccyDefaultsParser.bundleIdentifier) {
            fallbackSnapshot = MaccyDefaultsParser.parse(suite.dictionaryRepresentation())
        } else {
            fallbackSnapshot = MaccyPreferencesSnapshot()
        }
        return PreferencesRead(
            snapshot: fallbackSnapshot,
            sourcePath: nil,
            isSandboxed: hasAppStoreReceipt || (applicationURL != nil && containerExists),
            hasAppStoreReceipt: hasAppStoreReceipt,
            access: .unavailable
        )
    }

    /// Clears any previously denied/stale user `SystemPolicyAppData` TCC entry for this app and
    /// probes Maccy's container plist off the main thread so macOS can show its "access data from
    /// other apps" prompt without freezing the UI.
    public func requestContainerPreferencesAccess() async -> MaccyBridgeState {
        let bundleID = Bundle.main.bundleIdentifier
        let targetURL = containerPreferencesURL

        NSApp.activate(ignoringOtherApps: true)

        await Task.detached(priority: .userInitiated) {
            if let bundleID, !bundleID.isEmpty {
                Self.resetAppDataTCCEntry(bundleID: bundleID)
            }
            _ = try? Data(contentsOf: targetURL)
        }.value

        return await readCurrentState()
    }

    public func openFullDiskAccessSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") else {
            return
        }
        NSWorkspace.shared.open(url)
    }

    private nonisolated static func resetAppDataTCCEntry(bundleID: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
        process.arguments = ["reset", "SystemPolicyAppData", bundleID]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            process.waitUntilExit()
        } catch {
            // Non-fatal: still attempt the read in case macOS prompts directly.
        }
    }

    // MARK: - Launch / Quit

    @discardableResult
    public func launchMaccy() async -> Bool {
        guard let url = installedApplicationURL() else { return false }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        do {
            _ = try await NSWorkspace.shared.openApplication(at: url, configuration: configuration)
            return true
        } catch {
            return false
        }
    }

    @discardableResult
    public func quitMaccy() -> Bool {
        runningApplication()?.terminate() ?? false
    }

    /// Quits Maccy, waits (bounded) for it to exit, then launches it again.
    @discardableResult
    public func restartMaccy() async -> Bool {
        if let app = runningApplication() {
            app.terminate()
            var waited = 0
            while !app.isTerminated && waited < 30 {
                try? await Task.sleep(for: .milliseconds(100))
                waited += 1
            }
            if !app.isTerminated {
                return false
            }
        }
        return await launchMaccy()
    }

    public func openMaccyWebsite() {
        guard let url = Self.websiteURL else { return }
        NSWorkspace.shared.open(url)
    }

    // MARK: - Opening the popup

    /// Dismisses the dieuthyno popover, makes sure Maccy is running, then presses Maccy's global
    /// shortcut so its history popup appears. Requires Accessibility permission to post events.
    public func triggerPopup(
        shortcut: GlobalHotkey,
        autoLaunchIfNeeded: Bool
    ) async -> MaccyTriggerResult {
        NotificationCenter.default.post(name: .dieuthynoRequestDismissPopover, object: nil)

        guard installedApplicationURL() != nil else { return .notInstalled }

        if !isRunning {
            guard autoLaunchIfNeeded else { return .notRunning }
            guard await launchMaccy() else { return .launchFailed }

            // Poll until Maccy finishes launching (up to ~2.5s) before posting its shortcut,
            // so a slow cold start doesn't leak a stray ⇧⌘C into the frontmost app.
            var finishedLaunching = false
            for _ in 0..<Self.launchMaxPollAttempts {
                guard !Task.isCancelled else { return .notRunning }
                if let app = runningApplication(), app.isFinishedLaunching {
                    finishedLaunching = true
                    break
                }
                try? await Task.sleep(for: Self.launchPollInterval)
            }
            guard !Task.isCancelled else { return .notRunning }
            guard finishedLaunching else { return .launchFailed }

            // Give Maccy a brief settle margin after finishing launch to register its hotkey.
            try? await Task.sleep(for: Self.postLaunchSettleDelay)
            guard !Task.isCancelled else { return .notRunning }
        }

        // Let the dieuthyno popover finish dismissing so focus settles on the previous app.
        try? await Task.sleep(for: Self.dismissSettleDelay)
        guard !Task.isCancelled else { return .notRunning }

        // If invoked via an extra dieuthyno global hotkey, wait briefly for conflicting physical
        // modifiers (not part of Maccy's shortcut) to be released so they don't corrupt the combo.
        await waitForConflictingPhysicalModifiersToRelease(targetModifiers: shortcut.modifiers)
        guard !Task.isCancelled else { return .notRunning }

        return postShortcut(shortcut) ? .posted : .eventCreationFailed
    }

    private func waitForConflictingPhysicalModifiersToRelease(targetModifiers: GlobalHotkey.Modifiers) async {
        let relevantMask: CGEventFlags = [.maskCommand, .maskShift, .maskAlternate, .maskControl]
        let desiredFlags = Self.cgEventFlags(from: targetModifiers)

        for _ in 0..<Self.modifierReleaseMaxAttempts {
            let physical = CGEventSource.flagsState(.hidSystemState).intersection(relevantMask)
            let conflicting = physical.subtracting(desiredFlags)
            if conflicting.isEmpty {
                return
            }
            try? await Task.sleep(for: Self.modifierReleasePollInterval)
            if Task.isCancelled { return }
        }
    }

    /// Posts the key press at the HID tap using an isolated `.privateState` event source so
    /// residual physical modifier flags don't bleed into the synthesized shortcut.
    private func postShortcut(_ shortcut: GlobalHotkey) -> Bool {
        let source = CGEventSource(stateID: .privateState) ?? CGEventSource(stateID: .hidSystemState)
        let keyCode = CGKeyCode(truncatingIfNeeded: shortcut.keyCode)
        guard let keyDown = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: true),
              let keyUp = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: false)
        else {
            return false
        }

        let flags = Self.cgEventFlags(from: shortcut.modifiers)
        keyDown.flags = flags
        keyUp.flags = flags
        keyDown.setIntegerValueField(.eventSourceUserData, value: DieuthynoSyntheticEvent.tag)
        keyUp.setIntegerValueField(.eventSourceUserData, value: DieuthynoSyntheticEvent.tag)

        keyDown.post(tap: .cghidEventTap)
        keyUp.post(tap: .cghidEventTap)
        return true
    }

    private static func cgEventFlags(from modifiers: GlobalHotkey.Modifiers) -> CGEventFlags {
        var flags: CGEventFlags = []
        if modifiers.contains(.command) { flags.insert(.maskCommand) }
        if modifiers.contains(.option)  { flags.insert(.maskAlternate) }
        if modifiers.contains(.control) { flags.insert(.maskControl) }
        if modifiers.contains(.shift)   { flags.insert(.maskShift) }
        return flags
    }

    // MARK: - Writing Maccy preferences (direct installs only)

    @discardableResult
    public func setShowInStatusBar(_ visible: Bool) -> MaccyPreferenceWriteOutcome {
        writePreference(key: MaccyDefaultsParser.showInStatusBarKey, value: visible)
    }

    @discardableResult
    public func setIgnoreEvents(_ ignore: Bool) -> MaccyPreferenceWriteOutcome {
        writePreference(key: MaccyDefaultsParser.ignoreEventsKey, value: ignore)
    }

    /// Writes a Boolean into Maccy's preference domain. The Mac App Store build keeps its
    /// preferences in a sandbox container that cannot be written from outside, so for that build
    /// this reports `.manualActionRequired` instead of touching anything.
    private func writePreference(key: String, value: Bool) -> MaccyPreferenceWriteOutcome {
        let state = currentState()
        guard state.applicationURL != nil else { return .failed }
        if state.isSandboxed { return .manualActionRequired }

        let domain = MaccyDefaultsParser.bundleIdentifier as CFString
        CFPreferencesSetAppValue(key as CFString, NSNumber(value: value), domain)
        guard CFPreferencesAppSynchronize(domain) else { return .failed }

        let stored = CFPreferencesCopyAppValue(key as CFString, domain) as? Bool
        guard stored == value else { return .failed }

        return state.isRunning ? .restartRecommended : .applied
    }
}
