import AppKit
import CoreFoundation
import Darwin
import DieuthynoCore
import Dispatch
import Foundation
import IOKit

/// Executes and reads on-demand Finder and macOS system switches with zero idle overhead.
public enum SystemToggleExecutor {
    private static let finderSuiteName = "com.apple.finder"
    private static let createDesktopKey = "CreateDesktop"
    private static let showAllFilesKey = "AppleShowAllFiles"
    private static let interfaceStyleKey = "AppleInterfaceStyle"
    private static let defaultProcessTimeoutSeconds: Double = 8.0

    private typealias SACLockScreenImmediateFunc = @convention(c) () -> Void

    // MARK: - Finder: Desktop Icons

    /// Returns `true` when Finder desktop icons are currently hidden (`CreateDesktop == false`).
    /// When `CreateDesktop` is unset, macOS displays desktop icons by default.
    public static func isDesktopIconsHidden() -> Bool {
        CFPreferencesAppSynchronize(finderSuiteName as CFString)
        guard let suite = UserDefaults(suiteName: finderSuiteName) else {
            return false
        }
        guard suite.object(forKey: createDesktopKey) != nil else {
            return false
        }
        return !suite.bool(forKey: createDesktopKey)
    }

    /// Shows or hides desktop icons by updating `com.apple.finder CreateDesktop` and restarting Finder.
    @discardableResult
    public static func setDesktopIconsHidden(_ hidden: Bool) async -> Bool {
        let createDesktopValue = hidden ? "false" : "true"
        let wrote = await runProcess(
            executablePath: "/usr/bin/defaults",
            arguments: ["write", finderSuiteName, createDesktopKey, "-bool", createDesktopValue]
        )
        guard wrote else { return false }
        _ = await runProcess(executablePath: "/usr/bin/killall", arguments: ["Finder"])
        CFPreferencesAppSynchronize(finderSuiteName as CFString)
        return true
    }

    // MARK: - Finder: Hidden Files

    /// Returns `true` when Finder is configured to display hidden files (`AppleShowAllFiles == true`).
    public static func isShowingHiddenFiles() -> Bool {
        CFPreferencesAppSynchronize(finderSuiteName as CFString)
        guard let suite = UserDefaults(suiteName: finderSuiteName) else {
            return false
        }
        return suite.bool(forKey: showAllFilesKey)
    }

    /// Shows or hides dotfiles in Finder by updating `com.apple.finder AppleShowAllFiles` and restarting Finder.
    @discardableResult
    public static func setShowingHiddenFiles(_ show: Bool) async -> Bool {
        let boolString = show ? "true" : "false"
        let wrote = await runProcess(
            executablePath: "/usr/bin/defaults",
            arguments: ["write", finderSuiteName, showAllFilesKey, "-bool", boolString]
        )
        guard wrote else { return false }
        _ = await runProcess(executablePath: "/usr/bin/killall", arguments: ["Finder"])
        CFPreferencesAppSynchronize(finderSuiteName as CFString)
        return true
    }

    // MARK: - Appearance: Dark Mode

    /// Returns `true` when macOS Dark Mode is currently active (including Auto appearance).
    @MainActor
    public static func isDarkModeEnabled() -> Bool {
        if let app = NSApp {
            return app.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        }
        CFPreferencesAppSynchronize(kCFPreferencesAnyApplication)
        return UserDefaults.standard.string(forKey: interfaceStyleKey) == "Dark"
    }

    /// Toggles macOS Dark Mode via `/usr/bin/osascript` (thread-safe, cancellable, bounded timeout).
    @discardableResult
    public static func setDarkModeEnabled(_ enabled: Bool) async -> Bool {
        let target = enabled ? "true" : "false"
        let scriptSource = "tell application \"System Events\" to tell appearance preferences to set dark mode to \(target)"
        let succeeded = await runProcess(
            executablePath: "/usr/bin/osascript",
            arguments: ["-e", scriptSource]
        )
        CFPreferencesAppSynchronize(kCFPreferencesAnyApplication)
        return succeeded
    }

    // MARK: - macOS System & App Protection Override Indicator

    /// Returns `true` when `/Library/Preferences/FeatureFlags/Domain/TCC.plist` disables
    /// `AX_TRANSPARENCY_INDICATOR` (the blue menu bar pill shown for Accessibility/override apps).
    public static func isProtectionOverrideIndicatorHidden() -> Bool {
        ProtectionIndicatorFlag.isIndicatorHidden()
    }

    /// Hides or restores the macOS System & App Protection Override menu bar indicator via the
    /// system TCC feature flag (prompts for administrator privileges; requires a Mac restart).
    public static func setProtectionOverrideIndicatorHidden(_ hidden: Bool) async throws {
        let script = ProtectionIndicatorFlag.shellCommand(hideIndicator: hidden)
        _ = try await PrivilegedScriptRunner.runPrivilegedShellScript(
            script,
            fallbackErrorMessage: "Could not update macOS Protection Indicator preference."
        )
    }

    // MARK: - Display & Session Actions

    /// Puts connected displays to sleep via IOKit `IODisplayWrangler`, falling back to `pmset displaysleepnow`.
    @discardableResult
    public static func sleepDisplay() async -> Bool {
        let idleRequested = await Task.detached(priority: .userInitiated) {
            let wrangler = IOServiceGetMatchingService(
                kIOMainPortDefault,
                IOServiceMatching("IODisplayWrangler")
            )
            guard wrangler != 0 else { return false }
            defer { IOObjectRelease(wrangler) }
            let result = IORegistryEntrySetCFProperty(
                wrangler,
                "IORequestIdle" as CFString,
                kCFBooleanTrue
            )
            return result == KERN_SUCCESS
        }.value
        if idleRequested {
            return true
        }
        return await runProcess(executablePath: "/usr/bin/pmset", arguments: ["displaysleepnow"])
    }

    /// Locks the macOS session immediately via `SACLockScreenImmediate`, falling back to `CGSession -suspend`.
    @discardableResult
    public static func lockScreen() async -> Bool {
        let lockedImmediately = await Task.detached(priority: .userInitiated) {
            let frameworkPath = "/System/Library/PrivateFrameworks/login.framework/Versions/Current/login"
            guard let handle = dlopen(frameworkPath, RTLD_LAZY) else { return false }
            defer { dlclose(handle) }
            guard let symbol = dlsym(handle, "SACLockScreenImmediate") else { return false }
            let lockImmediate = unsafeBitCast(symbol, to: SACLockScreenImmediateFunc.self)
            lockImmediate()
            return true
        }.value
        if lockedImmediately {
            return true
        }
        return await runProcess(
            executablePath: "/System/Library/CoreServices/Menu Extras/User.menu/Contents/Resources/CGSession",
            arguments: ["-suspend"]
        )
    }

    // MARK: - Private

    private final class ProcessExecutionState: @unchecked Sendable {
        private let lock = NSLock()
        private let process: Process
        private var continuation: CheckedContinuation<Bool, Never>?
        private var timeoutWorkItem: DispatchWorkItem?
        private var isStarted = false
        private var isFinished = false
        private var isCancelled = false

        init(process: Process) {
            self.process = process
        }

        func start(continuation: CheckedContinuation<Bool, Never>) -> Bool {
            lock.lock()
            if isCancelled || isFinished {
                isFinished = true
                lock.unlock()
                continuation.resume(returning: false)
                return false
            }
            self.continuation = continuation
            self.isStarted = true
            lock.unlock()

            process.terminationHandler = { proc in
                proc.terminationHandler = nil
                let succeeded = proc.terminationReason == .exit && proc.terminationStatus == 0
                self.finish(succeeded: succeeded)
            }

            do {
                try process.run()
            } catch {
                process.terminationHandler = nil
                finish(succeeded: false)
                return false
            }

            lock.lock()
            let cancelledDuringLaunch = isCancelled
            lock.unlock()
            if cancelledDuringLaunch && process.isRunning {
                process.terminate()
            }
            return !cancelledDuringLaunch
        }

        func setTimeoutWorkItem(_ workItem: DispatchWorkItem) {
            lock.lock()
            if isFinished {
                lock.unlock()
                workItem.cancel()
                return
            }
            timeoutWorkItem = workItem
            lock.unlock()
        }

        func finish(succeeded: Bool) {
            let cont: CheckedContinuation<Bool, Never>?
            let workItem: DispatchWorkItem?
            lock.lock()
            if isFinished {
                cont = nil
                workItem = nil
            } else {
                isFinished = true
                cont = continuation
                continuation = nil
                workItem = timeoutWorkItem
                timeoutWorkItem = nil
            }
            lock.unlock()

            workItem?.cancel()
            cont?.resume(returning: succeeded)
        }

        func cancelAndTerminate() {
            let cont: CheckedContinuation<Bool, Never>?
            let workItem: DispatchWorkItem?
            let shouldTerminate: Bool
            lock.lock()
            isCancelled = true
            if isFinished || !isStarted {
                cont = nil
                workItem = nil
                shouldTerminate = false
            } else {
                isFinished = true
                cont = continuation
                continuation = nil
                workItem = timeoutWorkItem
                timeoutWorkItem = nil
                shouldTerminate = true
            }
            lock.unlock()

            workItem?.cancel()
            if shouldTerminate && process.isRunning {
                process.terminate()
            }
            cont?.resume(returning: false)
        }
    }

    private static func runProcess(
        executablePath: String,
        arguments: [String],
        timeoutSeconds: Double = defaultProcessTimeoutSeconds
    ) async -> Bool {
        guard !Task.isCancelled else { return false }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: executablePath)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice

        let state = ProcessExecutionState(process: process)

        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
                guard state.start(continuation: continuation) else {
                    return
                }

                let timeoutWorkItem = DispatchWorkItem {
                    state.cancelAndTerminate()
                }
                state.setTimeoutWorkItem(timeoutWorkItem)
                DispatchQueue.global(qos: .utility).asyncAfter(
                    deadline: .now() + max(0.5, timeoutSeconds),
                    execute: timeoutWorkItem
                )
            }
        } onCancel: {
            state.cancelAndTerminate()
        }
    }
}
