import AppKit
import ApplicationServices
import CoreFoundation
import Darwin
import DieuthynoCore
import Foundation
import Observation
import notify
import os

/// Hides the macOS 27.3+ System & App Protection Override indicator: the blue Live Activity pill
/// and the white fallback icon `AXVisualSupportAgent` shows in its place.
///
/// macOS forgets a ⌘-drag removal after sleep, unlock or restart and re-shows the icon whenever an
/// app starts using Protection Override, so this keeps re-applying the settings while it's on:
/// every 15 seconds, on wake, when the menu bar processes relaunch, and on the matching unified-log
/// events. Approach adapted from Disbar (https://github.com/stuible/disbar, MIT).
@MainActor
@Observable
public final class ProtectionIndicatorHider {
    public static let shared = ProtectionIndicatorHider()

    private nonisolated static let log = Logger(subsystem: "com.orvoss.dieuthyno", category: "ProtectionIndicator")

    private enum Keys {
        static let enabled = "dieuthyno.protectionIndicator.hideEnabled"
        static let hiddenByUs = "dieuthyno.protectionIndicator.liveActivityHiddenByUs"
        static let backupVisibleCurrentHost = "dieuthyno.protectionIndicator.backup.visibleCurrentHost"
        static let backupVisibleAnyHost = "dieuthyno.protectionIndicator.backup.visibleAnyHost"
        static let backupTrackedEntry = "dieuthyno.protectionIndicator.backup.trackedEntry"
        static func bookmark(_ location: AccessLocation) -> String {
            "dieuthyno.protectionIndicator.bookmark.\(location.rawValue)"
        }
    }

    /// The two protected locations macOS keeps these settings in. Choosing each one in an Open
    /// panel grants dieuthyno access to just that location (Full Disk Access also works).
    public enum AccessLocation: String, CaseIterable, Sendable {
        case controlCenter
        case universalAccess

        var url: URL {
            let home = FileManager.default.homeDirectoryForCurrentUser
            switch self {
            case .controlCenter:
                return home.appendingPathComponent(
                    ProtectionIndicatorPreferences.controlCenterPreferencesRelativePath,
                    isDirectory: true
                )
            case .universalAccess:
                return home.appendingPathComponent(
                    ProtectionIndicatorPreferences.universalAccessRelativePath,
                    isDirectory: false
                )
            }
        }

        public var displayName: String {
            switch self {
            case .controlCenter: return "Control Center menu bar settings"
            case .universalAccess: return "Live Activity settings"
            }
        }
    }

    // MARK: - Observable state

    public private(set) var isEnabled: Bool
    public private(set) var isBusy = false
    public private(set) var lastErrorMessage: String?
    public private(set) var missingAccess: [AccessLocation] = []
    /// `true`/`false` when dieuthyno could check the menu bar (needs Accessibility), `nil` otherwise.
    public private(set) var isIconVisible: Bool?
    /// An earlier dieuthyno version wrote the `AX_TRANSPARENCY_INDICATOR` feature flag, which macOS
    /// 27.3 and later ignore.
    public private(set) var hasLegacyFeatureFlag = false

    public var isAccessibilityTrusted: Bool { AXIsProcessTrusted() }

    // MARK: - Private state

    @ObservationIgnored private let workQueue = DispatchQueue(label: "com.orvoss.dieuthyno.protectionIndicator", qos: .utility)
    @ObservationIgnored private var isStarted = false
    @ObservationIgnored private var isWatching = false
    @ObservationIgnored private var isApplying = false
    @ObservationIgnored private var session = 0
    @ObservationIgnored private var verifyTimer: Timer?
    @ObservationIgnored private var workspaceObservers: [NSObjectProtocol] = []
    @ObservationIgnored private var logWatcher: ProtectionIndicatorLogWatcher?
    @ObservationIgnored private var pendingEventWork: [DispatchWorkItem] = []
    @ObservationIgnored private var flipFailures = 0
    @ObservationIgnored private var lastFlipAttempt: Date = .distantPast
    @ObservationIgnored private var lastMenuBarRestart: Date = .distantPast
    @ObservationIgnored private var accessingURLs: [URL] = []

    /// Minimum gap between automatic MenuBarAgent restarts, so a stubborn icon never makes the menu
    /// bar flash repeatedly.
    private static let restartCooldown: TimeInterval = 10 * 60
    private static let flipsBeforeRestart = 2

    private init() {
        isEnabled = UserDefaults.standard.bool(forKey: Keys.enabled)
    }

    // MARK: - Lifecycle

    /// Called once at launch. Restores saved access and resumes hiding if it was on.
    public func start() {
        guard !isStarted else { return }
        isStarted = true
        restoreBookmarks()
        refresh()
        if isEnabled {
            startWatching()
        }
    }

    public func stopWatchersForTermination() {
        stopWatching()
    }

    /// Re-reads access and legacy-flag state for the settings UI.
    public func refresh() {
        hasLegacyFeatureFlag = ProtectionIndicatorFlag.isIndicatorHidden()
        missingAccess = Self.currentlyMissingAccess()
    }

    // MARK: - Public actions

    /// Turns hiding on or off. Turning it on asks for any file access still missing; returns
    /// whether the requested state is now in effect.
    @discardableResult
    public func setEnabled(_ enabled: Bool) async -> Bool {
        guard !isBusy else { return false }
        lastErrorMessage = nil
        if enabled {
            refresh()
            if !missingAccess.isEmpty {
                guard requestAccess(missingAccess) else {
                    lastErrorMessage = "dieuthyno needs access to both settings locations to hide the icon."
                    return false
                }
                refresh()
                guard missingAccess.isEmpty else {
                    lastErrorMessage = "macOS didn’t grant access to \(missingAccess.map(\.displayName).joined(separator: " and "))."
                    return false
                }
            }
            isEnabled = true
            UserDefaults.standard.set(true, forKey: Keys.enabled)
            flipFailures = 0
            startWatching()
            applyNow(expectIcon: true)
            return true
        }

        isEnabled = false
        UserDefaults.standard.set(false, forKey: Keys.enabled)
        stopWatching()
        isBusy = true
        defer { isBusy = false }
        let ok = await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            workQueue.async {
                let restored = Self.restoreEverything()
                continuation.resume(returning: restored)
            }
        }
        isIconVisible = nil
        if !ok {
            lastErrorMessage = "Couldn’t fully restore the macOS settings. Check dieuthyno’s access to them."
        }
        return ok
    }

    /// Asks for whichever locations dieuthyno can't use yet (from the settings UI).
    public func grantMissingAccess() {
        refresh()
        guard !missingAccess.isEmpty else { return }
        _ = requestAccess(missingAccess)
        refresh()
        if isEnabled, missingAccess.isEmpty {
            applyNow(expectIcon: true)
        }
    }

    /// Re-applies now and, if the icon is still showing, restarts the menu bar once.
    public func reapply() {
        guard isEnabled else { return }
        lastErrorMessage = nil
        flipFailures = Self.flipsBeforeRestart
        lastMenuBarRestart = .distantPast
        applyNow(expectIcon: true)
    }

    /// Removes the `AX_TRANSPARENCY_INDICATOR` flag an earlier version wrote (admin prompt).
    public func removeLegacyFeatureFlag() async {
        guard !isBusy else { return }
        isBusy = true
        defer { isBusy = false }
        do {
            try await SystemToggleExecutor.removeLegacyProtectionIndicatorFlag()
        } catch let error as PrivilegedScriptError {
            if case .authorizationCancelled = error {} else {
                lastErrorMessage = error.localizedDescription
            }
        } catch {
            lastErrorMessage = error.localizedDescription
        }
        refresh()
    }

    // MARK: - Watching

    private func startWatching() {
        guard !isWatching else { return }
        isWatching = true
        installObservers()

        let watcher = ProtectionIndicatorLogWatcher { [weak self] in
            self?.handleLogEvent()
        }
        watcher.start()
        logWatcher = watcher

        verifyTimer?.invalidate()
        // Only a backstop: the log watcher and app launches already trigger a check, and each one starts processes.
        let timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.applyNow(expectIcon: false)
            }
        }
        timer.tolerance = 10
        verifyTimer = timer
    }

    private func stopWatching() {
        session += 1
        guard isWatching else { return }
        isWatching = false
        verifyTimer?.invalidate()
        verifyTimer = nil
        pendingEventWork.forEach { $0.cancel() }
        pendingEventWork.removeAll()
        logWatcher?.stop()
        logWatcher = nil
        let center = NSWorkspace.shared.notificationCenter
        workspaceObservers.forEach { center.removeObserver($0) }
        workspaceObservers.removeAll()
    }

    private func installObservers() {
        let center = NSWorkspace.shared.notificationCenter
        workspaceObservers.append(
            center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.scheduleApply(after: [0.5, 3, 8])
                }
            }
        )
        workspaceObservers.append(
            center.addObserver(forName: NSWorkspace.sessionDidBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.scheduleApply(after: [0.5, 3])
                }
            }
        )
        workspaceObservers.append(
            center.addObserver(forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main) { [weak self] note in
                let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                let bundleID = app?.bundleIdentifier ?? ""
                Task { @MainActor [weak self] in
                    if bundleID == ProtectionIndicatorPreferences.menuBarAgentBundleID
                        || bundleID == ProtectionIndicatorPreferences.agentBundleID {
                        self?.scheduleApply(after: [1, 4])
                    } else {
                        self?.scheduleApply(after: [1.5])
                    }
                }
            }
        )
    }

    /// A Live Activity started or the fallback icon was shown: apply now and again shortly after
    /// (macOS registers the new app in `DisplayInUseState` a moment later).
    private func handleLogEvent() {
        scheduleApply(after: [0.25, 1.25, 2.75])
    }

    private func scheduleApply(after delays: [TimeInterval]) {
        guard isWatching else { return }
        pendingEventWork.forEach { $0.cancel() }
        pendingEventWork = delays.map { delay in
            let work = DispatchWorkItem { [weak self] in
                Task { @MainActor [weak self] in
                    self?.applyNow(expectIcon: true)
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
            return work
        }
    }

    // MARK: - Applying

    private func applyNow(expectIcon: Bool) {
        guard isEnabled, !isApplying else { return }
        isApplying = true
        let startedSession = session
        let ownBundleID = Bundle.main.bundleIdentifier
        let trusted = AXIsProcessTrusted()
        let wantFlip = flipFailures < Self.flipsBeforeRestart
            && (expectIcon || Date().timeIntervalSince(lastFlipAttempt) > 20)
        let mayRestart = Date().timeIntervalSince(lastMenuBarRestart) > Self.restartCooldown

        workQueue.async {
            let missing = Self.currentlyMissingAccess()
            guard missing.isEmpty else {
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    self.isApplying = false
                    self.missingAccess = missing
                    guard self.session == startedSession, self.isEnabled else { return }
                    self.lastErrorMessage = "Allow access to \(missing.map(\.displayName).joined(separator: " and ")) so dieuthyno can hide the icon."
                }
                return
            }

            Self.hideLiveActivities(ownBundleID: ownBundleID)
            let menuResult = Self.applyMenuBarPreferences()

            var visible: Bool?
            var flipped = false
            var removed = false
            var restarted = false

            if case .failed = menuResult {
                // Nothing more to do; report below.
            } else if trusted {
                visible = Self.iconVisibleStable()
                if visible == true {
                    if wantFlip {
                        flipped = true
                        removed = Self.flipTrackedEntry()
                        visible = !removed
                    } else if mayRestart {
                        restarted = Self.restartMenuBarAgent()
                    }
                }
            } else if case .changed = menuResult, mayRestart {
                // Without Accessibility dieuthyno can't see the menu bar, so restart it once to make
                // it re-read the settings.
                restarted = Self.restartMenuBarAgent()
            }

            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.isApplying = false
                self.missingAccess = []
                guard self.session == startedSession, self.isEnabled else { return }
                switch menuResult {
                case .failed(let message):
                    self.lastErrorMessage = message
                case .unchanged, .changed:
                    self.lastErrorMessage = nil
                }
                if flipped {
                    self.lastFlipAttempt = Date()
                    self.flipFailures = removed ? 0 : self.flipFailures + 1
                }
                if restarted {
                    self.lastMenuBarRestart = Date()
                    self.flipFailures = 0
                    self.scheduleApply(after: [2, 5])
                }
                if visible == false {
                    self.flipFailures = 0
                }
                self.isIconVisible = visible
            }
        }
    }

    // MARK: - Live Activity (com.apple.universalaccess)

    private typealias SetHiddenFn = @convention(c) (CFString, Bool) -> Bool

    private nonisolated static let setHiddenSymbol: SetHiddenFn? = {
        guard let handle = dlopen("/usr/lib/libAccessibility.dylib", RTLD_LAZY),
              let symbol = dlsym(handle, "_AXAPIUsageSetLiveActivityHiddenForClient")
        else {
            return nil
        }
        return unsafeBitCast(symbol, to: SetHiddenFn.self)
    }()

    /// com.apple.universalaccess as saved on disk, read by a separate `defaults` process. The
    /// private setter can report success while cfprefsd refuses the write, and this process's own
    /// CFPreferences cache would then show the unsaved value.
    private nonisolated static func persistedUniversalAccess() -> [String: Any]? {
        guard let data = runProcess(
            "/usr/bin/defaults",
            ["export", ProtectionIndicatorPreferences.universalAccessDomain, "-"],
            captureOutput: true
        ).output else {
            return nil
        }
        return (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any]
    }

    private nonisolated static func hideLiveActivities(ownBundleID: String?) {
        guard let domain = persistedUniversalAccess(),
              let before = ProtectionIndicatorPreferences.hiddenClients(in: domain)
        else {
            log.error("Couldn't read com.apple.universalaccess; skipping Live Activity hide")
            return
        }
        var ids = ProtectionIndicatorPreferences.clientIDs(
            fromDisplayInUseState: domain[ProtectionIndicatorPreferences.displayInUseStateKey] as? Data
        )
        if let ownBundleID, !ids.contains(ownBundleID) {
            ids.append(ownBundleID)
        }
        let pending = ids.filter { !before.contains($0) }
        guard !pending.isEmpty else { return }

        setLiveActivityHidden(true, clients: pending, savedBefore: before)

        // Remember only what actually reached disk, so turning off never shows apps that were
        // hidden before dieuthyno touched them.
        if let after = ProtectionIndicatorPreferences.hiddenClients(in: persistedUniversalAccess()) {
            let saved = pending.filter { after.contains($0) }
            if !saved.isEmpty {
                let defaults = UserDefaults.standard
                let existing = defaults.stringArray(forKey: Keys.hiddenByUs) ?? []
                defaults.set(ProtectionIndicatorPreferences.updatedHiddenClients(existing, ids: saved, hidden: true),
                             forKey: Keys.hiddenByUs)
            }
        }
    }

    /// The private setter first; if macOS didn't save that, write the list with `/usr/bin/defaults`
    /// and post the same notification the setter would have.
    private nonisolated static func setLiveActivityHidden(_ hidden: Bool, clients: [String], savedBefore: [String]) {
        let pending = clients.filter { savedBefore.contains($0) != hidden }
        guard !pending.isEmpty else { return }
        if let setter = setHiddenSymbol {
            for id in pending {
                _ = setter(id as CFString, hidden)
            }
        }
        guard let afterSetter = ProtectionIndicatorPreferences.hiddenClients(in: persistedUniversalAccess()) else {
            return
        }
        let unsaved = pending.filter { afterSetter.contains($0) != hidden }
        guard !unsaved.isEmpty else { return }

        let updated = ProtectionIndicatorPreferences.updatedHiddenClients(afterSetter, ids: unsaved, hidden: hidden)
        let wrote = runProcess(
            "/usr/bin/defaults",
            ["write", ProtectionIndicatorPreferences.universalAccessDomain,
             ProtectionIndicatorPreferences.hiddenClientsKey, "-array"] + updated
        ).status == 0
        if wrote {
            notify_post(ProtectionIndicatorPreferences.hiddenClientsChangedNotification)
        } else {
            writableCache.withLock { $0 = nil }
            log.error("Couldn't save Live Activity change for \(unsaved.joined(separator: ", "), privacy: .public)")
        }
    }

    // MARK: - Fallback menu bar icon (Control Center + AXVisualSupportAgent)

    private enum MenuResult {
        case unchanged
        case changed
        case failed(String)
    }

    private nonisolated static var controlCenterDomain: CFString {
        AccessLocation.controlCenter.url
            .appendingPathComponent(ProtectionIndicatorPreferences.controlCenterDomainFileName)
            .path as CFString
    }

    private nonisolated static let visibilityScopes: [(host: CFString, backupKey: String)] = [
        (kCFPreferencesCurrentHost, Keys.backupVisibleCurrentHost),
        (kCFPreferencesAnyHost, Keys.backupVisibleAnyHost),
    ]

    private enum TrackedReadError: Error {
        case unavailable
        case malformed
    }

    private nonisolated static func readTrackedApplications() throws -> [Any] {
        let domain = controlCenterDomain
        guard CFPreferencesSynchronize(domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost) else {
            throw TrackedReadError.unavailable
        }
        guard let raw = CFPreferencesCopyValue(
            ProtectionIndicatorPreferences.trackedApplicationsKey as CFString,
            domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost
        ) else {
            // An unreadable domain must never be treated as an empty list.
            guard let keys = CFPreferencesCopyKeyList(domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost),
                  CFArrayGetCount(keys) > 0
            else {
                throw TrackedReadError.unavailable
            }
            return []
        }
        guard let data = raw as? Data,
              let entries = ProtectionIndicatorPreferences.decodeTrackedApplications(data)
        else {
            throw TrackedReadError.malformed
        }
        return entries
    }

    private nonisolated static func writeTrackedApplications(_ entries: [Any]) -> Bool {
        guard let data = ProtectionIndicatorPreferences.encodeTrackedApplications(entries) else { return false }
        return writePreference(
            data as CFData,
            key: ProtectionIndicatorPreferences.trackedApplicationsKey,
            domain: controlCenterDomain,
            host: kCFPreferencesAnyHost
        )
    }

    private nonisolated static func writePreference(_ value: CFPropertyList?, key: String, domain: CFString, host: CFString) -> Bool {
        CFPreferencesSetValue(key as CFString, value, domain, kCFPreferencesCurrentUser, host)
        return CFPreferencesSynchronize(domain, kCFPreferencesCurrentUser, host)
    }

    private nonisolated static func backUpTrackedEntryIfNeeded(_ entries: [Any]) {
        let defaults = UserDefaults.standard
        guard defaults.object(forKey: Keys.backupTrackedEntry) == nil else { return }
        let pair = ProtectionIndicatorPreferences.trackedEntryPair(entries, bundleID: ProtectionIndicatorPreferences.agentBundleID)
        guard let data = try? PropertyListSerialization.data(fromPropertyList: pair, format: .binary, options: 0) else { return }
        defaults.set(data, forKey: Keys.backupTrackedEntry)
    }

    private nonisolated static func applyMenuBarPreferences() -> MenuResult {
        let entries: [Any]
        do {
            entries = try readTrackedApplications()
        } catch TrackedReadError.malformed {
            return .failed("This macOS version stores its menu bar list in a format dieuthyno doesn’t recognise.")
        } catch {
            return .failed("Couldn’t read Control Center’s menu bar settings. Check dieuthyno’s access to them.")
        }

        let agent = ProtectionIndicatorPreferences.agentBundleID as CFString
        let key = ProtectionIndicatorPreferences.statusItemVisibilityKey as CFString
        let defaults = UserDefaults.standard
        var changed = false

        for scope in visibilityScopes {
            _ = CFPreferencesSynchronize(agent, kCFPreferencesCurrentUser, scope.host)
            let raw = CFPreferencesCopyValue(key, agent, kCFPreferencesCurrentUser, scope.host)
            if raw as? Bool == false { continue }
            if defaults.object(forKey: scope.backupKey) == nil {
                defaults.set(raw == nil ? "missing" : ((raw as? Bool) == true ? "1" : "0"), forKey: scope.backupKey)
            }
            guard writePreference(kCFBooleanFalse, key: key as String, domain: agent, host: scope.host) else {
                return .failed("Couldn’t write AXVisualSupportAgent’s menu bar preference.")
            }
            changed = true
        }

        if ProtectionIndicatorPreferences.trackedIsAllowed(entries, bundleID: ProtectionIndicatorPreferences.agentBundleID) == false {
            return changed ? .changed : .unchanged
        }
        backUpTrackedEntryIfNeeded(entries)
        guard let updated = ProtectionIndicatorPreferences.settingTrackedAllowed(
            entries, bundleID: ProtectionIndicatorPreferences.agentBundleID, allowed: false
        ), writeTrackedApplications(updated) else {
            return .failed("Couldn’t update Control Center’s menu bar list.")
        }
        return .changed
    }

    /// MenuBarAgent only removes the icon when it sees `isAllowed` change from true to false while
    /// it's running, so flip it live, then check the icon actually went away.
    private nonisolated static func flipTrackedEntry() -> Bool {
        let agent = ProtectionIndicatorPreferences.agentBundleID
        guard let entries = try? readTrackedApplications(),
              let allowed = ProtectionIndicatorPreferences.settingTrackedAllowed(entries, bundleID: agent, allowed: true),
              writeTrackedApplications(allowed)
        else {
            return false
        }
        Thread.sleep(forTimeInterval: 1.5)
        guard let current = try? readTrackedApplications(),
              let disallowed = ProtectionIndicatorPreferences.settingTrackedAllowed(current, bundleID: agent, allowed: false),
              writeTrackedApplications(disallowed)
        else {
            return false
        }
        let deadline = Date().addingTimeInterval(3)
        while Date() < deadline {
            Thread.sleep(forTimeInterval: 0.3)
            if iconState() == .hidden {
                log.notice("Protection Override menu bar icon removed")
                return true
            }
        }
        log.notice("Protection Override menu bar icon still visible after flip")
        return false
    }

    @discardableResult
    private nonisolated static func restartMenuBarAgent() -> Bool {
        log.notice("Restarting MenuBarAgent to apply menu bar settings")
        return runProcess("/usr/bin/killall", ["MenuBarAgent"]).status == 0
    }

    // MARK: - Restoring

    private nonisolated static func restoreEverything() -> Bool {
        var ok = true
        let defaults = UserDefaults.standard

        // Live Activity: show only the apps dieuthyno hid.
        let hiddenByUs = defaults.stringArray(forKey: Keys.hiddenByUs) ?? []
        if !hiddenByUs.isEmpty {
            if let before = ProtectionIndicatorPreferences.hiddenClients(in: persistedUniversalAccess()) {
                setLiveActivityHidden(false, clients: hiddenByUs, savedBefore: before)
                let after = ProtectionIndicatorPreferences.hiddenClients(in: persistedUniversalAccess()) ?? before
                let stillHidden = hiddenByUs.filter { after.contains($0) }
                if stillHidden.isEmpty {
                    defaults.removeObject(forKey: Keys.hiddenByUs)
                } else {
                    defaults.set(stillHidden, forKey: Keys.hiddenByUs)
                    ok = false
                }
            } else {
                ok = false
            }
        }

        // Fallback icon: put back the Control Center entry and the visibility preference.
        var menuChanged = false
        if let data = defaults.data(forKey: Keys.backupTrackedEntry) {
            if let pair = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [Any],
               let entries = try? readTrackedApplications(),
               let restored = ProtectionIndicatorPreferences.restoringTrackedEntry(
                   entries, bundleID: ProtectionIndicatorPreferences.agentBundleID, pair: pair
               ),
               writeTrackedApplications(restored) {
                defaults.removeObject(forKey: Keys.backupTrackedEntry)
                menuChanged = true
            } else {
                ok = false
            }
        }

        let agent = ProtectionIndicatorPreferences.agentBundleID as CFString
        for scope in visibilityScopes {
            guard let original = defaults.string(forKey: scope.backupKey) else { continue }
            let value: CFPropertyList? = original == "missing" ? nil : (original == "1" ? kCFBooleanTrue : kCFBooleanFalse)
            if writePreference(value, key: ProtectionIndicatorPreferences.statusItemVisibilityKey, domain: agent, host: scope.host) {
                defaults.removeObject(forKey: scope.backupKey)
                menuChanged = true
            } else {
                ok = false
            }
        }

        if menuChanged {
            restartMenuBarAgent()
        }
        return ok
    }

    // MARK: - Is the icon on screen? (needs Accessibility)

    private enum IconState: Equatable {
        case unavailable
        case hidden
        case visible
    }

    /// Two matching samples a moment apart, so a menu bar still registering items isn't misread.
    private nonisolated static func iconVisibleStable() -> Bool? {
        let first = iconState()
        guard first != .unavailable else { return nil }
        Thread.sleep(forTimeInterval: 0.4)
        let second = iconState()
        switch (first, second) {
        case (.visible, .visible): return true
        case (.hidden, .hidden): return false
        default: return nil
        }
    }

    private nonisolated static func iconState() -> IconState {
        guard let app = NSRunningApplication.runningApplications(
            withBundleIdentifier: ProtectionIndicatorPreferences.agentBundleID
        ).first else {
            // No agent running means nothing is showing.
            return .hidden
        }
        let pid = app.processIdentifier
        let appElement = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appElement, 0.2)

        var extrasRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appElement, "AXExtrasMenuBar" as CFString, &extrasRef) == .success,
              let extrasRef, CFGetTypeID(extrasRef) == AXUIElementGetTypeID()
        else {
            return .unavailable
        }
        // swiftlint:disable:next force_cast
        let extras = extrasRef as! AXUIElement

        var childrenRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(extras, kAXChildrenAttribute as CFString, &childrenRef) == .success,
              let children = childrenRef as? [AXUIElement]
        else {
            return .unavailable
        }

        let systemWide = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(systemWide, 0.2)
        var uncertain = false
        for child in children {
            guard let frame = elementFrame(child), frame.width > 4, frame.height > 4 else {
                uncertain = true
                continue
            }
            // Confirm the agent is actually hit-testable there (an off-screen item isn't).
            var hit: AXUIElement?
            guard AXUIElementCopyElementAtPosition(systemWide, Float(frame.midX), Float(frame.midY), &hit) == .success,
                  let hit
            else {
                uncertain = true
                continue
            }
            var hitPID: pid_t = 0
            guard AXUIElementGetPid(hit, &hitPID) == .success, hitPID > 0 else {
                uncertain = true
                continue
            }
            if hitPID == pid {
                return .visible
            }
        }
        return uncertain ? .unavailable : .hidden
    }

    private nonisolated static func elementFrame(_ element: AXUIElement) -> CGRect? {
        var positionRef: CFTypeRef?
        var sizeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &positionRef) == .success,
              AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &sizeRef) == .success,
              let positionRef, let sizeRef,
              CFGetTypeID(positionRef) == AXValueGetTypeID(),
              CFGetTypeID(sizeRef) == AXValueGetTypeID()
        else {
            return nil
        }
        var position = CGPoint.zero
        var size = CGSize.zero
        // swiftlint:disable force_cast
        AXValueGetValue(positionRef as! AXValue, .cgPoint, &position)
        AXValueGetValue(sizeRef as! AXValue, .cgSize, &size)
        // swiftlint:enable force_cast
        return CGRect(origin: position, size: size)
    }

    // MARK: - File access

    private nonisolated static func currentlyMissingAccess() -> [AccessLocation] {
        var missing: [AccessLocation] = []
        if !controlCenterReadable() { missing.append(.controlCenter) }
        if !universalAccessWritable() { missing.append(.universalAccess) }
        return missing
    }

    private nonisolated static func controlCenterReadable() -> Bool {
        let directory = AccessLocation.controlCenter.url
        let plist = directory.appendingPathComponent("\(ProtectionIndicatorPreferences.controlCenterDomainFileName).plist")
        if FileManager.default.isReadableFile(atPath: plist.path),
           (try? Data(contentsOf: plist)) != nil {
            return true
        }
        return (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) != nil
    }

    private nonisolated static let writableCache = OSAllocatedUnfairLock<(writable: Bool, checked: Date)?>(initialState: nil)

    /// Anyone can read com.apple.universalaccess, but macOS refuses writes without access, so this
    /// writes a throwaway key and removes it. Working access is cached for 10 minutes (a write that
    /// fails clears it), missing access for 30 seconds so granting it is noticed quickly.
    private nonisolated static func universalAccessWritable() -> Bool {
        if let cached = writableCache.withLock({ $0 }),
           Date().timeIntervalSince(cached.checked) < (cached.writable ? 600 : 30) {
            return cached.writable
        }
        let probeKey = "DieuthynoAccessCheck"
        let domain = ProtectionIndicatorPreferences.universalAccessDomain
        let writable = runProcess("/usr/bin/defaults", ["write", domain, probeKey, "-bool", "true"]).status == 0
        if writable {
            _ = runProcess("/usr/bin/defaults", ["delete", domain, probeKey])
        }
        writableCache.withLock { $0 = (writable, Date()) }
        return writable
    }

    /// Shows one Open panel per location. Returns false if the person cancels.
    private func requestAccess(_ locations: [AccessLocation]) -> Bool {
        for location in locations {
            guard requestAccess(location) else { return false }
        }
        Self.writableCache.withLock { $0 = nil }
        return true
    }

    private func requestAccess(_ location: AccessLocation) -> Bool {
        let target = location.url.standardizedFileURL
        NSApp.activate(ignoringOtherApps: true)
        if location == .controlCenter {
            // Touching the container first brings up macOS's "data from other apps" prompt.
            let fd = open(target.path, O_RDONLY)
            if fd >= 0 { close(fd) }
        }

        let delegate = SingleTargetPanelDelegate(path: target.path)
        let panel = NSOpenPanel()
        panel.delegate = delegate
        panel.canChooseFiles = location == .universalAccess
        panel.canChooseDirectories = location == .controlCenter
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = false
        panel.showsHiddenFiles = true
        panel.prompt = "Allow"
        panel.directoryURL = target
        switch location {
        case .controlCenter:
            panel.title = "Allow Access to Menu Bar Settings"
            panel.message = "Click Allow to choose this “Preferences” folder. dieuthyno only changes Control Center’s menu bar list."
        case .universalAccess:
            panel.title = "Allow Access to Live Activity Settings"
            panel.message = "Select “com.apple.universalaccess.plist”, then click Allow."
        }

        let response = withExtendedLifetime(delegate) { panel.runModal() }
        guard response == .OK,
              let picked = panel.url?.standardizedFileURL,
              picked.path == target.path
        else {
            return false
        }
        if let bookmark = try? picked.bookmarkData(
            options: .withSecurityScope,
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        ) {
            UserDefaults.standard.set(bookmark, forKey: Keys.bookmark(location))
        }
        if picked.startAccessingSecurityScopedResource() {
            accessingURLs.append(picked)
        }
        return true
    }

    private func restoreBookmarks() {
        for location in AccessLocation.allCases {
            guard let data = UserDefaults.standard.data(forKey: Keys.bookmark(location)) else { continue }
            var stale = false
            guard let url = try? URL(
                resolvingBookmarkData: data,
                options: .withSecurityScope,
                relativeTo: nil,
                bookmarkDataIsStale: &stale
            ) else { continue }
            if url.startAccessingSecurityScopedResource() {
                accessingURLs.append(url)
            }
            if stale, let fresh = try? url.bookmarkData(
                options: .withSecurityScope,
                includingResourceValuesForKeys: nil,
                relativeTo: nil
            ) {
                UserDefaults.standard.set(fresh, forKey: Keys.bookmark(location))
            }
        }
    }

    // MARK: - Process helper

    private nonisolated static func runProcess(
        _ path: String,
        _ arguments: [String],
        captureOutput: Bool = false
    ) -> (status: Int32, output: Data?) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = captureOutput ? pipe : FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return (-1, nil)
        }
        let data = captureOutput ? pipe.fileHandleForReading.readDataToEndOfFile() : nil
        process.waitUntilExit()
        let status = process.terminationStatus
        return (status, status == 0 ? data : nil)
    }
}

/// Lets the Open panel enable only the one file or folder being requested.
private final class SingleTargetPanelDelegate: NSObject, NSOpenSavePanelDelegate {
    let path: String

    init(path: String) {
        self.path = path
    }

    func panel(_ sender: Any, shouldEnable url: URL) -> Bool {
        url.standardizedFileURL.path == path
    }
}

/// Streams the unified log so hiding reacts as soon as macOS starts a Protection Override Live
/// Activity or shows its fallback menu bar icon, instead of waiting for the 15-second check.
@MainActor
final class ProtectionIndicatorLogWatcher {
    private var process: Process?
    private var shouldRun = false
    private let onEvent: @MainActor () -> Void

    init(onEvent: @escaping @MainActor () -> Void) {
        self.onEvent = onEvent
    }

    func start() {
        shouldRun = true
        guard process == nil else { return }
        let logProcess = Process()
        logProcess.executableURL = URL(fileURLWithPath: "/usr/bin/log")
        logProcess.arguments = [
            "stream", "--style", "compact", "--level", "default", "--predicate",
            #"(process == "MenuBarAgent" AND category == "liveActivities" AND eventMessage CONTAINS "active") OR (process == "MenuBarAgent" AND category == "ProcessWorkspace" AND eventMessage CONTAINS "Registered new scene" AND eventMessage CONTAINS "AXVisualSupportAgent") OR (process == "AXVisualSupportAgent" AND eventMessage CONTAINS "Showing the menu extra")"#,
        ]
        let pipe = Pipe()
        logProcess.standardOutput = pipe
        logProcess.standardError = FileHandle.nullDevice
        let onEvent = onEvent
        let buffer = OSAllocatedUnfairLock(initialState: Data())
        pipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            guard !data.isEmpty else {
                handle.readabilityHandler = nil
                return
            }
            let lines = buffer.withLock { buffer -> [String] in
                buffer.append(data)
                var lines: [String] = []
                while let newline = buffer.firstIndex(of: 0x0A) {
                    lines.append(String(decoding: buffer[..<newline], as: UTF8.self))
                    buffer.removeSubrange(...newline)
                }
                return lines
            }
            for line in lines {
                // The stream header echoes the predicate; skip it.
                if line.hasPrefix("Filtering the log data") { continue }
                if line.contains(": active") || line.contains("Showing the menu extra") || line.contains("Registered new scene") {
                    Task { @MainActor in onEvent() }
                }
            }
        }
        logProcess.terminationHandler = { [weak self] ended in
            Task { @MainActor [weak self] in
                pipe.fileHandleForReading.readabilityHandler = nil
                guard let self, self.process === ended else { return }
                self.process = nil
                guard self.shouldRun else { return }
                try? await Task.sleep(for: .seconds(2))
                if self.shouldRun { self.start() }
            }
        }
        do {
            try logProcess.run()
            process = logProcess
        } catch {
            self.process = nil
        }
    }

    func stop() {
        shouldRun = false
        if let process, process.isRunning {
            process.terminate()
        }
        (process?.standardOutput as? Pipe)?.fileHandleForReading.readabilityHandler = nil
        process = nil
    }
}
