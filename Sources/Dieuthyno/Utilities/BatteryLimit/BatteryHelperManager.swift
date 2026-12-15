import AppKit
import Foundation
import DieuthynoCore

public struct SMCHelperResult: Decodable, Sendable {
    public let ok: Bool
    public let helperVersion: Int?
    public let strategy: String?
    public let inhibited: Bool?
    public let activeLimitPercent: Int?
    public let enforcesHardwareTarget: Bool?
    public let error: String?
    public let errorCode: String?
}

public enum BatteryHelperError: LocalizedError, Sendable {
    case bundledHelperMissing
    case helperNotInstalled
    case authorizationCancelled
    case installFailed(String)
    case commandFailed(String, code: String?)

    public var errorDescription: String? {
        switch self {
        case .bundledHelperMissing:
            return "The bundled dieuthyno-smc helper is missing from this app build."
        case .helperNotInstalled:
            return "Battery control helper is not installed yet."
        case .authorizationCancelled:
            return "Administrator authorization was cancelled."
        case .installFailed(let detail):
            return detail
        case .commandFailed(let detail, _):
            return detail
        }
    }
}

/// Manages installation, removal, and privileged invocation of the root-owned `dieuthyno-smc` helper.
///
/// The helper binary is installed owned by `root:wheel` (`0755`) at
/// `/Library/PrivilegedHelperTools/com.orvoss.dieuthyno-smc` alongside a narrow `visudo`-validated
/// `/etc/sudoers.d/dieuthyno-smc` rule that permits only the whitelisted battery charge-control flags
/// without repeated password prompts.
public final class BatteryHelperManager: Sendable {
    public static let expectedHelperVersion = 2
    public static let installedHelperPath = "/Library/PrivilegedHelperTools/com.orvoss.dieuthyno-smc"
    /// Previous install location, removed on install/uninstall.
    public static let legacyInstalledHelperPath = "/usr/local/libexec/dieuthyno-smc"
    public static let sudoersPath = "/etc/sudoers.d/dieuthyno-smc"
    private static let legacyOrviosCleanupPaths = [
        "/Library/PrivilegedHelperTools/com.orvoss.orvios-smc",
        "/usr/local/libexec/orvios-smc",
        "/etc/sudoers.d/orvios-smc"
    ]

    private struct FileFingerprint: Equatable, Sendable {
        let modificationDate: Date
        let size: UInt64
        let inode: UInt64
    }

    private final class VersionCacheBox: @unchecked Sendable {
        private let lock = NSLock()
        private var cachedFingerprint: FileFingerprint?
        private var cachedVersion: Int?

        func version(for fingerprint: FileFingerprint) -> Int? {
            lock.lock()
            defer { lock.unlock() }
            guard cachedFingerprint == fingerprint else { return nil }
            return cachedVersion
        }

        func store(version: Int, for fingerprint: FileFingerprint) {
            lock.lock()
            defer { lock.unlock() }
            cachedFingerprint = fingerprint
            cachedVersion = version
        }

        func invalidate() {
            lock.lock()
            defer { lock.unlock() }
            cachedFingerprint = nil
            cachedVersion = nil
        }
    }

    private let versionCache = VersionCacheBox()

    public init() {}

    public var bundledHelperURL: URL? {
        let bundled = Bundle.main.bundleURL
            .appendingPathComponent("Contents/Helpers/dieuthyno-smc")
        if FileManager.default.isExecutableFile(atPath: bundled.path) {
            return bundled
        }

        // Local SwiftPM development fallback (`swift run` places sibling executables next to `dieuthyno`).
        if let execDir = Bundle.main.executableURL?.deletingLastPathComponent() {
            let sibling = execDir.appendingPathComponent("dieuthyno-smc")
            if FileManager.default.isExecutableFile(atPath: sibling.path) {
                return sibling
            }
        }
        return nil
    }

    public var isHelperInstalled: Bool {
        let fm = FileManager.default
        guard fm.isExecutableFile(atPath: Self.installedHelperPath),
              fm.fileExists(atPath: Self.sudoersPath)
        else {
            return false
        }

        let attrs: [FileAttributeKey: Any]
        do {
            attrs = try fm.attributesOfItem(atPath: Self.installedHelperPath)
        } catch {
            DieuthynoLog.power.error("Could not verify battery helper ownership: \(error.localizedDescription, privacy: .public)")
            return false
        }
        guard let ownerID = (attrs[.ownerAccountID] as? NSNumber)?.uint32Value,
              let perms = (attrs[.posixPermissions] as? NSNumber)?.intValue
        else {
            return false
        }

        // Verify the binary is root-owned and not writable by group or others.
        return ownerID == 0 && (perms & 0o022) == 0
    }

    /// Returns the cached helper version if the installed binary's metadata (mtime, size, inode)
    /// is unchanged, without spawning a subprocess.
    public func cachedInstalledHelperVersion() -> Int? {
        guard isHelperInstalled, let fingerprint = Self.helperFileFingerprint() else {
            versionCache.invalidate()
            return nil
        }
        return versionCache.version(for: fingerprint)
    }

    /// Asynchronously reads the installed helper version off the main actor, caching the result
    /// by the binary's modification time, size, and inode.
    public func fetchInstalledHelperVersion() async -> Int? {
        guard isHelperInstalled, let fingerprint = Self.helperFileFingerprint() else {
            versionCache.invalidate()
            return nil
        }
        if let cached = versionCache.version(for: fingerprint) {
            return cached
        }
        let version = await Task.detached(priority: .utility) {
            Self.readInstalledHelperVersionUncached()
        }.value
        if let version {
            versionCache.store(version: version, for: fingerprint)
        }
        return version
    }

    public func installedHelperVersion() -> Int? {
        guard isHelperInstalled, let fingerprint = Self.helperFileFingerprint() else {
            versionCache.invalidate()
            return nil
        }
        if let cached = versionCache.version(for: fingerprint) {
            return cached
        }
        let version = Self.readInstalledHelperVersionUncached()
        if let version {
            versionCache.store(version: version, for: fingerprint)
        }
        return version
    }

    private static func helperFileFingerprint() -> FileFingerprint? {
        let attrs: [FileAttributeKey: Any]
        do {
            attrs = try FileManager.default.attributesOfItem(atPath: installedHelperPath)
        } catch {
            DieuthynoLog.power.error("Could not read battery helper attributes: \(error.localizedDescription, privacy: .public)")
            return nil
        }
        guard let modDate = attrs[.modificationDate] as? Date,
              let size = (attrs[.size] as? NSNumber)?.uint64Value,
              let inode = (attrs[.systemFileNumber] as? NSNumber)?.uint64Value
        else {
            return nil
        }
        return FileFingerprint(modificationDate: modDate, size: size, inode: inode)
    }

    private static func readInstalledHelperVersionUncached() -> Int? {
        let output: (status: Int32, stdout: String, stderr: String)
        do {
            output = try Self.runProcess(
                launchPath: Self.installedHelperPath,
                arguments: ["--version"]
            )
        } catch {
            DieuthynoLog.power.error("Battery helper --version failed: \(error.localizedDescription, privacy: .public)")
            return nil
        }
        guard output.status == 0 else {
            DieuthynoLog.power.error("Battery helper --version exited with status \(output.status)")
            return nil
        }
        return Int(output.stdout.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// Probes hardware SMC key support (read-only; runs the installed or bundled helper without elevation).
    public func probeHardware() async throws -> SMCHelperResult {
        let binaryPath: String
        if isHelperInstalled {
            binaryPath = Self.installedHelperPath
        } else if let bundled = bundledHelperURL {
            binaryPath = bundled.path
        } else {
            throw BatteryHelperError.bundledHelperMissing
        }

        return try await Task.detached(priority: .utility) {
            try Self.executeHelperCommand(
                useSudo: false,
                binaryPath: binaryPath,
                arguments: ["--probe"]
            )
        }.value
    }

    public func readStatus() async throws -> SMCHelperResult {
        guard isHelperInstalled else {
            throw BatteryHelperError.helperNotInstalled
        }
        return try await Task.detached(priority: .utility) {
            try Self.executeHelperCommand(
                useSudo: true,
                binaryPath: Self.installedHelperPath,
                arguments: ["--status"]
            )
        }.value
    }

    public func inhibitCharging(limitPercent: Int) async throws -> SMCHelperResult {
        guard isHelperInstalled else {
            throw BatteryHelperError.helperNotInstalled
        }
        let clamped = BatteryLimitConfiguration.clampLimit(limitPercent)
        return try await Task.detached(priority: .userInitiated) {
            try Self.executeHelperCommand(
                useSudo: true,
                binaryPath: Self.installedHelperPath,
                arguments: ["--limit", "\(clamped)"]
            )
        }.value
    }

    public func allowCharging() async throws -> SMCHelperResult {
        guard isHelperInstalled else {
            throw BatteryHelperError.helperNotInstalled
        }
        return try await Task.detached(priority: .userInitiated) {
            try Self.executeHelperCommand(
                useSudo: true,
                binaryPath: Self.installedHelperPath,
                arguments: ["--allow"]
            )
        }.value
    }

    /// Best-effort synchronous restore used during `applicationWillTerminate`.
    /// Bounded to 2.5 seconds with `/dev/null` stdio so app termination can never hang.
    public func allowChargingSynchronously() {
        guard isHelperInstalled else { return }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sudo")
        process.arguments = ["-n", Self.installedHelperPath, "--allow"]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice

        let finished = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in
            finished.signal()
        }

        do {
            try process.run()
        } catch {
            process.terminationHandler = nil
            DieuthynoLog.power.error("Could not restore charging on termination: \(error.localizedDescription, privacy: .public)")
            return
        }

        if finished.wait(timeout: .now() + .milliseconds(2500)) == .timedOut {
            if process.isRunning {
                process.terminate()
            }
        }
    }

    /// Installs the root-owned helper and narrow `sudoers.d` rule using macOS's standard
    /// administrator authorization prompt (Touch ID / password).
    @MainActor
    public func installHelper() async throws {
        guard let bundledURL = bundledHelperURL else {
            throw BatteryHelperError.bundledHelperMissing
        }

        let sourcePath = PrivilegedScriptRunner.shellSingleQuoted(bundledURL.path)
        let helperDest = PrivilegedScriptRunner.shellSingleQuoted(Self.installedHelperPath)
        let sudoersDest = PrivilegedScriptRunner.shellSingleQuoted(Self.sudoersPath)
        let legacyDest = PrivilegedScriptRunner.shellSingleQuoted(Self.legacyInstalledHelperPath)
        let legacyOrviosCleanup = Self.legacyOrviosCleanupPaths
            .map(PrivilegedScriptRunner.shellSingleQuoted)
            .joined(separator: " ")
        let helperDir = PrivilegedScriptRunner.shellSingleQuoted(
            (Self.installedHelperPath as NSString).deletingLastPathComponent
        )

        let sudoersRule =
            "%admin ALL=(root) NOPASSWD: " +
            "\(Self.installedHelperPath) --inhibit, " +
            "\(Self.installedHelperPath) --allow, " +
            "\(Self.installedHelperPath) --status, " +
            "\(Self.installedHelperPath) --probe, " +
            "\(Self.installedHelperPath) --version, " +
            "\(Self.installedHelperPath) --limit [5-9][0-9], " +
            "\(Self.installedHelperPath) --limit 100"
        let sudoersRuleQuoted = PrivilegedScriptRunner.shellSingleQuoted(sudoersRule)

        let scriptLines = [
            "set -e",
            // The parent of the helper directory must already be root-owned and not group/other writable.
            "[ \"$(/usr/bin/stat -f '%u' /Library)\" = '0' ]",
            "/bin/mkdir -p \(helperDir) /etc/sudoers.d",
            "/usr/sbin/chown root:wheel \(helperDir)",
            "/bin/chmod 755 \(helperDir)",
            "umask 077",
            "helper_tmp=''",
            "sudoers_tmp=''",
            "cleanup() { if [ -n \"$helper_tmp\" ]; then /bin/rm -f \"$helper_tmp\"; fi; if [ -n \"$sudoers_tmp\" ]; then /bin/rm -f \"$sudoers_tmp\"; fi; }",
            "trap cleanup EXIT",
            "helper_tmp=$(/usr/bin/mktemp \(helperDir)/.dieuthyno-smc.XXXXXX)",
            "sudoers_tmp=$(/usr/bin/mktemp /etc/sudoers.d/.dieuthyno-smc.XXXXXX)",
            "/bin/cp \(sourcePath) \"$helper_tmp\"",
            "/usr/sbin/chown root:wheel \"$helper_tmp\"",
            "/bin/chmod 755 \"$helper_tmp\"",
            "/usr/bin/printf '%s\\n' \(sudoersRuleQuoted) > \"$sudoers_tmp\"",
            "/usr/sbin/chown root:wheel \"$sudoers_tmp\"",
            "/bin/chmod 440 \"$sudoers_tmp\"",
            "/usr/sbin/visudo -cf \"$sudoers_tmp\" >/dev/null",
            "/bin/mv -f \"$helper_tmp\" \(helperDest)",
            "helper_tmp=''",
            "/bin/mv -f \"$sudoers_tmp\" \(sudoersDest)",
            "sudoers_tmp=''",
            "/bin/rm -f \(legacyDest) \(legacyOrviosCleanup)"
        ]
        let script = scriptLines.joined(separator: "\n")

        try await runPrivilegedShellScript(script)
        versionCache.invalidate()
    }

    /// Restores normal charging and removes the root-owned helper and `sudoers.d` rule.
    @MainActor
    public func uninstallHelper() async throws {
        let helperDest = PrivilegedScriptRunner.shellSingleQuoted(Self.installedHelperPath)
        let legacyDest = PrivilegedScriptRunner.shellSingleQuoted(Self.legacyInstalledHelperPath)
        let legacyOrviosCleanup = Self.legacyOrviosCleanupPaths
            .map(PrivilegedScriptRunner.shellSingleQuoted)
            .joined(separator: " ")
        let sudoersDest = PrivilegedScriptRunner.shellSingleQuoted(Self.sudoersPath)

        let script = "( [ ! -x \(helperDest) ] || \(helperDest) --allow >/dev/null 2>&1 || true ) && " +
            "/bin/rm -f \(sudoersDest) \(helperDest) \(legacyDest) \(legacyOrviosCleanup)"

        try await runPrivilegedShellScript(script)
        versionCache.invalidate()
    }

    // MARK: - Execution Helpers

    /// Runs `shellScript` through the shared `PrivilegedScriptRunner`, mapping its errors onto `BatteryHelperError`.
    private func runPrivilegedShellScript(_ shellScript: String) async throws {
        do {
            try await PrivilegedScriptRunner.runPrivilegedShellScript(shellScript)
        } catch PrivilegedScriptError.authorizationCancelled {
            throw BatteryHelperError.authorizationCancelled
        } catch PrivilegedScriptError.failed(let message) {
            DieuthynoLog.power.error("Privileged battery helper script failed: \(message, privacy: .public)")
            throw BatteryHelperError.installFailed(message)
        }
    }

    private static func executeHelperCommand(
        useSudo: Bool,
        binaryPath: String,
        arguments: [String]
    ) throws -> SMCHelperResult {
        let launchPath = useSudo ? "/usr/bin/sudo" : binaryPath
        let fullArgs = useSudo ? (["-n", binaryPath] + arguments) : arguments

        let output = try runProcess(launchPath: launchPath, arguments: fullArgs)
        let trimmedOut = output.stdout.trimmingCharacters(in: .whitespacesAndNewlines)

        if let data = trimmedOut.data(using: .utf8), !data.isEmpty {
            do {
                let decoded = try JSONDecoder().decode(SMCHelperResult.self, from: data)
                if decoded.ok {
                    return decoded
                }
                throw BatteryHelperError.commandFailed(
                    decoded.error ?? "Battery helper returned an error.",
                    code: decoded.errorCode
                )
            } catch let error as BatteryHelperError {
                throw error
            } catch {
                DieuthynoLog.power.error("Battery helper output was not valid JSON: \(error.localizedDescription, privacy: .public)")
            }
        }

        let stderrText = output.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        if stderrText.localizedCaseInsensitiveContains("password is required")
            || stderrText.localizedCaseInsensitiveContains("not allowed") {
            throw BatteryHelperError.helperNotInstalled
        }
        throw BatteryHelperError.commandFailed(
            stderrText.isEmpty ? "Battery helper exited with status \(output.status)." : stderrText,
            code: nil
        )
    }

    private static func runProcess(
        launchPath: String,
        arguments: [String]
    ) throws -> (status: Int32, stdout: String, stderr: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: launchPath)
        process.arguments = arguments

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe
        process.standardInput = FileHandle.nullDevice

        // Set before `run()` so a fast exit can never be missed.
        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in
            exited.signal()
        }

        try process.run()

        // Drain both pipes concurrently so neither can fill and block the child.
        let collector = PipeOutputCollector()
        let readGroup = DispatchGroup()
        let stdoutHandle = stdoutPipe.fileHandleForReading
        let stderrHandle = stderrPipe.fileHandleForReading

        readGroup.enter()
        DispatchQueue.global(qos: .utility).async {
            let data = stdoutHandle.readDataToEndOfFile()
            collector.setStdout(data)
            readGroup.leave()
        }
        readGroup.enter()
        DispatchQueue.global(qos: .utility).async {
            let data = stderrHandle.readDataToEndOfFile()
            collector.setStderr(data)
            readGroup.leave()
        }

        if exited.wait(timeout: .now() + .seconds(10)) == .timedOut {
            if process.isRunning {
                process.terminate()
            }
            throw BatteryHelperError.commandFailed("Battery helper timed out.", code: nil)
        }

        // Pipes reach EOF once the child exits; bound the wait in case a grandchild holds them open.
        _ = readGroup.wait(timeout: .now() + .seconds(2))

        let (stdoutData, stderrData) = collector.snapshot()
        let stdout = String(data: stdoutData, encoding: .utf8) ?? ""
        let stderr = String(data: stderrData, encoding: .utf8) ?? ""
        return (process.terminationStatus, stdout, stderr)
    }

    /// Lock-protected storage for the concurrently drained stdout/stderr of a child process.
    private final class PipeOutputCollector: @unchecked Sendable {
        private let lock = NSLock()
        private var stdout = Data()
        private var stderr = Data()

        func setStdout(_ data: Data) {
            lock.lock()
            defer { lock.unlock() }
            stdout = data
        }

        func setStderr(_ data: Data) {
            lock.lock()
            defer { lock.unlock() }
            stderr = data
        }

        func snapshot() -> (Data, Data) {
            lock.lock()
            defer { lock.unlock() }
            return (stdout, stderr)
        }
    }
}
