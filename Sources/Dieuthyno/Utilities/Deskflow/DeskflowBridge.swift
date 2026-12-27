import AppKit
import Darwin
import Foundation
import DieuthynoCore

/// Thread-safe bounded ring buffer capturing the trailing stderr output of `deskflow-core`.
private final class StderrTailBuffer: @unchecked Sendable {
    private static let maxBytes = 4096
    private let lock = NSLock()
    private var buffer = Data()

    func append(_ data: Data) {
        guard !data.isEmpty else { return }
        lock.lock()
        buffer.append(data)
        if buffer.count > Self.maxBytes {
            buffer.removeFirst(buffer.count - Self.maxBytes)
        }
        lock.unlock()
    }

    /// Appends whatever is still unread in the pipe, without blocking if a writer is still open.
    func drain(_ descriptor: Int32) {
        let capacity = 4096
        var bytes = [UInt8](repeating: 0, count: capacity)
        var pending = pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0)
        var remainingReads = 64
        while remainingReads > 0, poll(&pending, 1, 0) > 0 {
            let count = read(descriptor, &bytes, capacity)
            guard count > 0 else { break }
            append(Data(bytes[0..<count]))
            remainingReads -= 1
        }
    }

    func lastDiagnosticLine() -> String? {
        lock.lock()
        let copy = buffer
        lock.unlock()
        guard !copy.isEmpty else { return nil }
        // Lossy decoding: trimming to `maxBytes` can cut a multi-byte character in half.
        let text = String(decoding: copy, as: UTF8.self)
        let lines = text
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard let last = lines.last else { return nil }
        return String(last.prefix(240))
    }
}

/// Thread-safe holder for a dieuthyno-managed `deskflow-core` subprocess so both
/// `terminationHandler` (background queue) and `deinit` (`nonisolated`) can access it safely.
private final class ManagedProcessBox: @unchecked Sendable {
    private let lock = NSLock()
    private var process: Process?
    private var lastStderr: String?

    func set(_ newProcess: Process?) {
        lock.lock()
        process = newProcess
        if newProcess != nil {
            lastStderr = nil
        }
        lock.unlock()
    }

    func setLastStderr(_ line: String?) {
        lock.lock()
        lastStderr = line
        lock.unlock()
    }

    var lastStderrLine: String? {
        lock.lock()
        let value = lastStderr
        lock.unlock()
        return value
    }

    func current() -> Process? {
        lock.lock()
        let currentProcess = process
        lock.unlock()
        return currentProcess
    }

    @discardableResult
    func clearIfMatching(_ target: Process) -> Bool {
        lock.lock()
        let matched = (process === target)
        if matched {
            process = nil
        }
        lock.unlock()
        return matched
    }

    var isRunning: Bool {
        lock.lock()
        let running = process?.isRunning ?? false
        lock.unlock()
        return running
    }

    func terminateIfRunning() {
        lock.lock()
        let runningProcess = process
        process = nil
        lock.unlock()

        if let runningProcess, runningProcess.isRunning {
            runningProcess.terminate()
        }
    }
}

/// Handles macOS integration for Deskflow: app & `deskflow-core` binary detection, live process
/// state checks off the main thread, local settings reading, LAN IP discovery, and start/stop control.
@MainActor
public final class DeskflowBridge {
    public static let releasesURL = URL(string: DeskflowConfigParser.releasesURLString)

    /// Invoked on the main actor when a dieuthyno-managed headless `deskflow-core` exits.
    /// Parameters: `(terminationStatus, lastStderrLine)`.
    public var onManagedCoreExited: ((Int32, String?) -> Void)?

    public var lastCoreStderrLine: String? {
        managedProcessBox.lastStderrLine
    }

    private let managedProcessBox = ManagedProcessBox()

    public init() {}

    deinit {
        managedProcessBox.terminateIfRunning()
    }

    // MARK: - Installation & Process Detection

    public func installedApplicationURL() -> URL? {
        let fileManager = FileManager.default
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: DeskflowConfigParser.bundleIdentifier),
           fileManager.fileExists(atPath: url.path) {
            return url
        }

        let candidates = [
            URL(fileURLWithPath: "/Applications/Deskflow.app", isDirectory: true),
            fileManager.homeDirectoryForCurrentUser
                .appendingPathComponent("Applications", isDirectory: true)
                .appendingPathComponent("Deskflow.app", isDirectory: true)
        ]
        return candidates.first { fileManager.fileExists(atPath: $0.path) }
    }

    public func coreBinaryURL(in applicationURL: URL?) -> URL? {
        guard let applicationURL else { return nil }
        let candidate = applicationURL
            .appendingPathComponent("Contents", isDirectory: true)
            .appendingPathComponent("MacOS", isDirectory: true)
            .appendingPathComponent(DeskflowConfigParser.coreExecutableName, isDirectory: false)
        return FileManager.default.isExecutableFile(atPath: candidate.path) ? candidate : nil
    }

    public func runningApplication() -> NSRunningApplication? {
        NSRunningApplication
            .runningApplications(withBundleIdentifier: DeskflowConfigParser.bundleIdentifier)
            .first { !$0.isTerminated }
    }

    public var isAppRunning: Bool {
        runningApplication() != nil
    }

    public var isManagedCoreRunning: Bool {
        managedProcessBox.isRunning
    }

    /// Fast synchronous initial snapshot used during `DeskflowUtility.init` (avoids spawning
    /// subprocesses on the main thread; full daemon/settings refresh runs asynchronously in `start()`).
    public func initialSnapshot() -> DeskflowStatusSnapshot {
        let appURL = installedApplicationURL()
        let coreURL = coreBinaryURL(in: appURL)
        let appRunning = isAppRunning
        let managedRunning = isManagedCoreRunning
        let runState = DeskflowRunState.resolve(
            isAppRunning: appRunning,
            isCoreDaemonRunning: managedRunning,
            isManagedCoreRunning: managedRunning
        )
        return DeskflowStatusSnapshot(
            isInstalled: appURL != nil,
            applicationPath: appURL?.path,
            coreBinaryPath: coreURL?.path,
            runState: runState,
            isCoreDaemonActive: managedRunning,
            settings: DeskflowParsedSettings(),
            preferencesAccess: .unavailable,
            settingsSourcePaths: [],
            detectedServerConfigPath: nil,
            networkInfo: Self.currentNetworkInfo()
        )
    }

    /// Performs a full, non-blocking refresh of installation, running processes, settings files,
    /// and local LAN IP/hostname off the main thread.
    public func refreshSnapshot() async -> DeskflowStatusSnapshot {
        let backgroundResult = await Task.detached(priority: .utility) { () -> BackgroundProbeResult in
            let externalCoreRunning = Self.detectCoreDaemonRunningSync()
            let settingsRead = Self.readLocalSettingsSync()
            let networkInfo = Self.currentNetworkInfo()
            return BackgroundProbeResult(
                isCoreDaemonRunning: externalCoreRunning,
                settingsRead: settingsRead,
                networkInfo: networkInfo
            )
        }.value

        let appURL = installedApplicationURL()
        let coreURL = coreBinaryURL(in: appURL)
        let currentAppRunning = isAppRunning
        let currentManagedRunning = isManagedCoreRunning
        let coreActive = currentManagedRunning || backgroundResult.isCoreDaemonRunning
        let runState = DeskflowRunState.resolve(
            isAppRunning: currentAppRunning,
            isCoreDaemonRunning: backgroundResult.isCoreDaemonRunning,
            isManagedCoreRunning: currentManagedRunning
        )

        return DeskflowStatusSnapshot(
            isInstalled: appURL != nil,
            applicationPath: appURL?.path,
            coreBinaryPath: coreURL?.path,
            runState: runState,
            isCoreDaemonActive: coreActive,
            settings: backgroundResult.settingsRead.settings,
            preferencesAccess: backgroundResult.settingsRead.access,
            settingsSourcePaths: backgroundResult.settingsRead.sourcePaths,
            detectedServerConfigPath: backgroundResult.settingsRead.detectedServerConfigPath,
            networkInfo: backgroundResult.networkInfo
        )
    }

    // MARK: - App Control

    @discardableResult
    public func launchApp(activate: Bool = false) async -> Bool {
        guard let url = installedApplicationURL() else { return false }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = activate
        do {
            _ = try await NSWorkspace.shared.openApplication(at: url, configuration: configuration)
            return true
        } catch {
            return false
        }
    }

    @discardableResult
    public func openDeskflowApp() async -> Bool {
        await launchApp(activate: true)
    }

    @discardableResult
    public func terminateApp() async -> Bool {
        guard let app = runningApplication() else { return true }
        app.terminate()
        var waited = 0
        while !app.isTerminated && waited < 30 {
            try? await Task.sleep(for: .milliseconds(100))
            waited += 1
        }
        return app.isTerminated
    }

    // MARK: - Headless deskflow-core Control

    public struct LaunchError: Error, Sendable {
        public let message: String
    }

    public func startHeadlessCore(binaryURL: URL, arguments: [String]) -> Result<Void, LaunchError> {
        managedProcessBox.terminateIfRunning()

        let process = Process()
        process.executableURL = binaryURL
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice

        let stderrPipe = Pipe()
        let stderrBuffer = StderrTailBuffer()
        process.standardError = stderrPipe
        stderrPipe.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            if chunk.isEmpty {
                handle.readabilityHandler = nil
            } else {
                stderrBuffer.append(chunk)
            }
        }

        let box = managedProcessBox
        process.terminationHandler = { [weak self] terminatedProcess in
            stderrPipe.fileHandleForReading.readabilityHandler = nil
            stderrBuffer.drain(stderrPipe.fileHandleForReading.fileDescriptor)
            let tail = stderrBuffer.lastDiagnosticLine()
            try? stderrPipe.fileHandleForReading.close()
            box.setLastStderr(tail)
            let wasManaged = box.clearIfMatching(terminatedProcess)
            guard wasManaged else { return }
            let status = terminatedProcess.terminationStatus
            Task { @MainActor [weak self] in
                self?.onManagedCoreExited?(status, tail)
            }
        }

        // Register before `run()` so an immediate exit cannot race ahead of `managedProcessBox.set`.
        managedProcessBox.set(process)
        do {
            try process.run()
            try? stderrPipe.fileHandleForWriting.close()
            return .success(())
        } catch {
            stderrPipe.fileHandleForReading.readabilityHandler = nil
            try? stderrPipe.fileHandleForReading.close()
            try? stderrPipe.fileHandleForWriting.close()
            managedProcessBox.clearIfMatching(process)
            return .failure(LaunchError(message: "Could not launch deskflow-core: \(error.localizedDescription)"))
        }
    }

    @discardableResult
    public func stopHeadlessCore() async -> Bool {
        if let managed = managedProcessBox.current() {
            managedProcessBox.set(nil)
            if managed.isRunning {
                managed.terminate()
                var waited = 0
                while managed.isRunning && waited < 20 {
                    try? await Task.sleep(for: .milliseconds(100))
                    waited += 1
                }
                if managed.isRunning {
                    kill(managed.processIdentifier, SIGKILL)
                }
            }
            return true
        }

        // If an external headless deskflow-core is running without Deskflow.app, send SIGTERM off main thread.
        guard !isAppRunning else { return false }
        let stoppedExternal = await Task.detached(priority: .userInitiated) {
            Self.terminateExternalCoreDaemonSync()
        }.value
        if stoppedExternal {
            try? await Task.sleep(for: .milliseconds(200))
        }
        return stoppedExternal
    }

    public func terminateManagedCoreSynchronously() {
        managedProcessBox.terminateIfRunning()
    }

    // MARK: - Links & Pasteboard

    public func openReleasesPage() {
        guard let url = Self.releasesURL else { return }
        NSWorkspace.shared.open(url)
    }

    public func copyToPasteboard(_ text: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    // MARK: - Background Process & Settings Helpers

    private struct SettingsReadResult: Sendable {
        let settings: DeskflowParsedSettings
        let access: DeskflowPreferencesAccess
        let sourcePaths: [String]
        let detectedServerConfigPath: String?
    }

    private struct BackgroundProbeResult: Sendable {
        let isCoreDaemonRunning: Bool
        let settingsRead: SettingsReadResult
        let networkInfo: DeskflowNetworkInfo
    }

    private nonisolated static func detectCoreDaemonRunningSync() -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
        process.arguments = ["-u", String(getuid()), "-x", DeskflowConfigParser.coreExecutableName]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice

        do {
            try process.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            try? pipe.fileHandleForReading.close()
            guard process.terminationStatus == 0 else { return false }
            let output = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return !output.isEmpty
        } catch {
            try? pipe.fileHandleForReading.close()
            return false
        }
    }

    private nonisolated static func terminateExternalCoreDaemonSync() -> Bool {
        guard detectCoreDaemonRunningSync() else { return false }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/pkill")
        process.arguments = ["-TERM", "-u", String(getuid()), "-x", DeskflowConfigParser.coreExecutableName]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice

        do {
            try process.run()
            process.waitUntilExit()
            return process.terminationStatus == 0
        } catch {
            return false
        }
    }

    private nonisolated static func readLocalSettingsSync() -> SettingsReadResult {
        let fileManager = FileManager.default
        let home = fileManager.homeDirectoryForCurrentUser

        let plistURL = home
            .appendingPathComponent("Library/Preferences", isDirectory: true)
            .appendingPathComponent("\(DeskflowConfigParser.bundleIdentifier).plist", isDirectory: false)

        let confCandidates = [
            home.appendingPathComponent("Library/Deskflow/Deskflow.conf", isDirectory: false),
            home.appendingPathComponent("Library/Application Support/Deskflow/Deskflow.conf", isDirectory: false)
        ]

        var sawPermissionDenied = false
        var sourcePaths: [String] = []
        var plistSettings: DeskflowParsedSettings?
        var confSettings: DeskflowParsedSettings?
        var detectedServerConfigPath: String?

        // 1. Read ~/Library/Preferences/org.deskflow.deskflow.plist
        if fileManager.fileExists(atPath: plistURL.path) {
            do {
                let data = try Data(contentsOf: plistURL)
                if let parsed = DeskflowConfigParser.parse(plistData: data) {
                    plistSettings = parsed
                    sourcePaths.append(plistURL.path)
                }
            } catch {
                if DeskflowConfigParser.isPermissionDeniedError(error) {
                    sawPermissionDenied = true
                }
            }
        }

        // 2. Read ~/Library/Deskflow/Deskflow.conf (first existing candidate)
        for confURL in confCandidates where fileManager.fileExists(atPath: confURL.path) {
            do {
                let text = try String(contentsOf: confURL, encoding: .utf8)
                let parsed = DeskflowConfigParser.parseConf(text)
                confSettings = parsed
                sourcePaths.append(confURL.path)
                if !parsed.layout.isEmpty {
                    detectedServerConfigPath = confURL.path
                }
                break
            } catch {
                if DeskflowConfigParser.isPermissionDeniedError(error) {
                    sawPermissionDenied = true
                }
            }
        }

        // 3. Fallback to persistent domain if plist was not found and not permission-denied
        if plistSettings == nil && !sawPermissionDenied,
           let domain = UserDefaults.standard.persistentDomain(forName: DeskflowConfigParser.bundleIdentifier) {
            let parsed = DeskflowConfigParser.parse(plistDictionary: domain)
            if parsed != DeskflowParsedSettings() {
                plistSettings = parsed
            }
        }

        // 4. Optional external/separate server layout config
        var serverLayoutSettings: DeskflowParsedSettings?
        let preliminary = DeskflowConfigParser.merge(plist: plistSettings, conf: confSettings)
        var serverConfigCandidates: [URL] = []

        if let expanded = DeskflowConfigParser.enabledExternalConfigPath(in: preliminary) {
            serverConfigCandidates.append(URL(fileURLWithPath: expanded, isDirectory: false))
        }
        serverConfigCandidates.append(
            home.appendingPathComponent("Library/Deskflow/Deskflow-server.conf", isDirectory: false)
        )
        serverConfigCandidates.append(
            home.appendingPathComponent("Library/Deskflow/deskflow-server.conf", isDirectory: false)
        )

        for candidate in serverConfigCandidates where fileManager.fileExists(atPath: candidate.path) {
            if sourcePaths.contains(candidate.path) { continue }
            do {
                let text = try String(contentsOf: candidate, encoding: .utf8)
                let parsed = DeskflowConfigParser.parseConf(text)
                if !parsed.layout.isEmpty {
                    serverLayoutSettings = parsed
                    detectedServerConfigPath = candidate.path
                    sourcePaths.append(candidate.path)
                    break
                }
            } catch {
                if DeskflowConfigParser.isPermissionDeniedError(error) {
                    sawPermissionDenied = true
                }
            }
        }

        let merged = DeskflowConfigParser.merge(
            plist: plistSettings,
            conf: confSettings,
            serverLayoutConf: serverLayoutSettings
        )

        let access: DeskflowPreferencesAccess
        if !sourcePaths.isEmpty {
            access = .readable
        } else if sawPermissionDenied {
            access = .permissionDenied
        } else {
            access = .unavailable
        }

        return SettingsReadResult(
            settings: merged,
            access: access,
            sourcePaths: sourcePaths,
            detectedServerConfigPath: detectedServerConfigPath
        )
    }

    // MARK: - Local Hostname & Primary LAN IPv4

    public nonisolated static func currentNetworkInfo() -> DeskflowNetworkInfo {
        let hostName = ProcessInfo.processInfo.hostName
        let ip = primaryLocalIPv4Address()
        return DeskflowNetworkInfo(hostName: hostName, primaryIPv4: ip)
    }

    /// Extracts the primary non-loopback IPv4 LAN address via `getifaddrs`, preferring `en0`,
    /// then other `en*` interfaces, then any remaining non-link-local IPv4 interface.
    public nonisolated static func primaryLocalIPv4Address() -> String? {
        var ifaddrPointer: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddrPointer) == 0, let firstAddr = ifaddrPointer else {
            return nil
        }
        defer { freeifaddrs(ifaddrPointer) }

        var lanCandidates: [(name: String, address: String)] = []
        var linkLocalCandidates: [(name: String, address: String)] = []

        var pointer: UnsafeMutablePointer<ifaddrs>? = firstAddr
        while let current = pointer {
            let interface = current.pointee
            let flags = Int32(truncatingIfNeeded: interface.ifa_flags)
            let isUp = (flags & IFF_UP) != 0
            let isRunning = (flags & IFF_RUNNING) != 0
            let isLoopback = (flags & IFF_LOOPBACK) != 0

            if isUp && isRunning && !isLoopback,
               let addrPtr = interface.ifa_addr,
               addrPtr.pointee.sa_family == sa_family_t(AF_INET),
               let namePtr = interface.ifa_name {
                let name = String(cString: namePtr)
                var sinAddr = UnsafeRawPointer(addrPtr).loadUnaligned(as: sockaddr_in.self).sin_addr
                var buffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
                if inet_ntop(AF_INET, &sinAddr, &buffer, socklen_t(INET_ADDRSTRLEN)) != nil {
                    let ip = String(cString: buffer)
                    if ip.hasPrefix("169.254.") {
                        linkLocalCandidates.append((name: name, address: ip))
                    } else {
                        lanCandidates.append((name: name, address: ip))
                    }
                }
            }

            pointer = interface.ifa_next
        }

        if let en0 = lanCandidates.first(where: { $0.name == "en0" }) {
            return en0.address
        }
        if let enOther = lanCandidates.first(where: { $0.name.hasPrefix("en") }) {
            return enOther.address
        }
        if let anyLan = lanCandidates.first {
            return anyLan.address
        }
        if let enLinkLocal = linkLocalCandidates.first(where: { $0.name.hasPrefix("en") }) {
            return enLinkLocal.address
        }
        return linkLocalCandidates.first?.address
    }
}
