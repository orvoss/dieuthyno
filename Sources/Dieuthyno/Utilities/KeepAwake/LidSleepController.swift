import Foundation
import IOKit
import Observation
import DieuthynoCore

/// Holds off lid-close sleep using `pmset disablesleep`, because IOKit idle-sleep assertions do not
/// cover closing the lid.
///
/// `disablesleep` needs root and outlives this process, so:
/// - a `visudo`-validated sudoers rule permits exactly `pmset -a disablesleep 0` and `1`, nothing else;
/// - a defaults marker records that dieuthyno turned it on, so a crash is cleaned up at the next launch
///   and an override set by something else is never switched off.
@MainActor
@Observable
public final class LidSleepController {
    private nonisolated static let sudoersPath = "/etc/sudoers.d/dieuthyno-keep-awake"
    private nonisolated static let pmsetPath = "/usr/bin/pmset"
    private static let ownershipKey = "dieuthyno.utility.keepAwake.ownsSleepOverride"

    public private(set) var isAuthorized: Bool
    public private(set) var isAuthorizing = false
    public private(set) var errorMessage: String?

    @ObservationIgnored
    var onChange: (() -> Void)?
    @ObservationIgnored
    private let defaults: UserDefaults
    @ObservationIgnored
    private var wantsLidAwake = false
    @ObservationIgnored
    private var isApplying = false
    @ObservationIgnored
    private var isShutDown = false
    /// Serializes `pmset` calls so the restore on quit always runs after any in-flight change.
    @ObservationIgnored
    private let commandLock = NSLock()

    init(defaults: UserDefaults) {
        self.defaults = defaults
        self.isAuthorized = FileManager.default.fileExists(atPath: Self.sudoersPath)
    }

    private var ownsOverride: Bool {
        get { defaults.bool(forKey: Self.ownershipKey) }
        set { defaults.set(newValue, forKey: Self.ownershipKey) }
    }

    func refreshAuthorization() {
        isAuthorized = FileManager.default.fileExists(atPath: Self.sudoersPath)
    }

    // MARK: - Applying

    func setLidAwake(_ enabled: Bool) {
        isShutDown = false
        wantsLidAwake = enabled
        guard !isApplying else { return }
        guard needsChange else {
            if errorMessage != nil {
                errorMessage = nil
                onChange?()
            }
            return
        }
        isApplying = true
        Task { await applyUntilSettled() }
    }

    private var needsChange: Bool {
        if wantsLidAwake {
            return Self.rootDomainFlag("SleepDisabled") != true
        }
        return ownsOverride
    }

    private func applyUntilSettled() async {
        var failure: String?
        while needsChange && !isShutDown {
            let enable = wantsLidAwake
            if enable {
                // Recorded first so a crash right after the change is still cleaned up.
                ownsOverride = true
            }
            let lock = commandLock
            failure = await Task.detached(priority: .userInitiated) {
                lock.withLock { Self.setSleepDisabled(enable, timeout: 10) }
            }.value
            if isShutDown { break }

            if failure == nil && enable {
                failure = await Self.waitForSleepDisabled()
                    ? nil
                    : "macOS did not apply the closed-lid setting."
            }
            if failure != nil { break }
            if !enable {
                ownsOverride = false
                await Self.sleepIfLidIsClosed()
            }
        }
        isApplying = false
        guard !isShutDown else { return }
        errorMessage = failure
        refreshAuthorization()
        onChange?()
    }

    /// Restores normal sleep before the app quits, bounded so termination cannot hang.
    func restoreSynchronously() {
        isShutDown = true
        wantsLidAwake = false
        guard ownsOverride else { return }
        guard commandLock.lock(before: Date().addingTimeInterval(2)) else { return }
        defer { commandLock.unlock() }
        if let failure = Self.setSleepDisabled(false, timeout: 2.5) {
            // The marker stays set, so the next launch tries again.
            DieuthynoLog.power.error("Could not restore lid sleep on quit: \(failure, privacy: .public)")
        } else if !isApplying {
            // With a change still queued the marker stays set, so the next launch checks again.
            ownsOverride = false
        }
    }

    // MARK: - Authorization

    /// Installs the sudoers rule through the standard macOS administrator prompt.
    /// Returns `false` if the user cancelled or the install failed.
    func authorize() async -> Bool {
        refreshAuthorization()
        if isAuthorized { return true }

        let rule = "%admin ALL=(root) NOPASSWD: "
            + "\(Self.pmsetPath) -a disablesleep 0, "
            + "\(Self.pmsetPath) -a disablesleep 1"
        let script = [
            "set -e",
            "umask 077",
            "/bin/mkdir -p /etc/sudoers.d",
            "tmp=$(/usr/bin/mktemp /etc/sudoers.d/.dieuthyno-keep-awake.XXXXXX)",
            "trap '/bin/rm -f \"$tmp\"' EXIT",
            "/usr/bin/printf '%s\\n' \(PrivilegedScriptRunner.shellSingleQuoted(rule)) > \"$tmp\"",
            "/usr/sbin/chown root:wheel \"$tmp\"",
            "/bin/chmod 440 \"$tmp\"",
            "/usr/sbin/visudo -cf \"$tmp\" >/dev/null",
            "/bin/mv -f \"$tmp\" \(Self.sudoersPath)"
        ].joined(separator: "\n")
        return await runPrivileged(script) && isAuthorized
    }

    /// Restores normal lid sleep (if dieuthyno changed it) and removes the sudoers rule.
    func removeAuthorization() async -> Bool {
        var lines = ["set -e"]
        if ownsOverride {
            lines.append("\(Self.pmsetPath) -a disablesleep 0")
        }
        lines.append("/bin/rm -f \(Self.sudoersPath)")
        guard await runPrivileged(lines.joined(separator: "\n")) else { return false }
        ownsOverride = false
        return true
    }

    private func runPrivileged(_ script: String) async -> Bool {
        guard !isAuthorizing else { return false }
        isAuthorizing = true
        defer {
            isAuthorizing = false
            refreshAuthorization()
            onChange?()
        }
        do {
            try await PrivilegedScriptRunner.runPrivilegedShellScript(script)
            refreshAuthorization()
            errorMessage = nil
            return true
        } catch PrivilegedScriptError.authorizationCancelled {
            return false
        } catch {
            DieuthynoLog.power.error("Closed-lid authorization failed: \(error.localizedDescription, privacy: .public)")
            errorMessage = error.localizedDescription
            return false
        }
    }

    // MARK: - System Access

    private nonisolated static func rootDomainFlag(_ key: String) -> Bool? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        return IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue() as? Bool
    }

    private nonisolated static func waitForSleepDisabled() async -> Bool {
        for _ in 0..<10 {
            if rootDomainFlag("SleepDisabled") == true { return true }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return false
    }

    /// macOS only acts on the lid at the moment it closes, so once the override is lifted with the lid
    /// already shut the Mac has to be told to sleep. Skipped when docked to an external display.
    private nonisolated static func sleepIfLidIsClosed() async {
        try? await Task.sleep(for: .milliseconds(500))
        guard rootDomainFlag("AppleClamshellState") == true,
              rootDomainFlag("AppleClamshellCausesSleep") == true,
              rootDomainFlag("SleepDisabled") != true
        else { return }
        await Task.detached {
            if let failure = run(pmsetPath, ["sleepnow"], timeout: 10) {
                DieuthynoLog.power.error("Could not sleep with the lid closed: \(failure, privacy: .public)")
            }
        }.value
    }

    private nonisolated static func setSleepDisabled(_ disabled: Bool, timeout: TimeInterval) -> String? {
        guard FileManager.default.fileExists(atPath: sudoersPath) else {
            return "Closed-lid mode needs administrator approval."
        }
        return run(
            "/usr/bin/sudo",
            ["-n", pmsetPath, "-a", "disablesleep", disabled ? "1" : "0"],
            timeout: timeout
        )
    }

    /// Runs a command to completion and returns a failure description, or `nil` on success.
    private nonisolated static func run(_ path: String, _ arguments: [String], timeout: TimeInterval) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice

        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }
        do {
            try process.run()
        } catch {
            return error.localizedDescription
        }
        guard exited.wait(timeout: .now() + timeout) == .success else {
            process.terminate()
            return "Changing the macOS sleep setting timed out."
        }
        return process.terminationStatus == 0
            ? nil
            : "macOS declined the sleep setting change (status \(process.terminationStatus))."
    }
}
