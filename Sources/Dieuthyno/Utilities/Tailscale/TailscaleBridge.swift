import AppKit
import Foundation
import DieuthynoCore

struct TailscaleCommandResult: Sendable {
    let exitCode: Int32
    let stdout: Data
    let stderr: String
    let timedOut: Bool

    var stdoutText: String {
        String(data: stdout, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    var errorSummary: String {
        if timedOut {
            return "Tailscale command timed out"
        }
        let cleanedErr = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanedErr.isEmpty {
            return cleanedErr.components(separatedBy: .newlines).first ?? cleanedErr
        }
        let cleanedOut = stdoutText
        if !cleanedOut.isEmpty {
            return cleanedOut.components(separatedBy: .newlines).first ?? cleanedOut
        }
        return "Tailscale exited with status \(exitCode)"
    }
}

/// Discovers the local Tailscale CLI / app bundle and executes `tailscale` commands asynchronously
/// off the main actor without pipe deadlocks.
final class TailscaleBridge: Sendable {
    static let adminConsoleURL = URL(string: "https://login.tailscale.com/admin/machines")!
    static let downloadURL = URL(string: "https://tailscale.com/download/mac")!

    private static let appBundleIdentifiers = [
        "io.tailscale.ipn.macsys",
        "io.tailscale.ipn.macos"
    ]

    private static let defaultCLICandidates: [String] = [
        "/Applications/Tailscale.app/Contents/MacOS/Tailscale",
        "\(NSHomeDirectory())/Applications/Tailscale.app/Contents/MacOS/Tailscale",
        "/opt/homebrew/bin/tailscale",
        "/usr/local/bin/tailscale"
    ]

    // MARK: - Discovery

    func resolveCLIPath(customPath: String?) -> String? {
        let fileManager = FileManager()
        if let custom = TailscaleConfiguration.normalizedPath(customPath),
           fileManager.isExecutableFile(atPath: custom)
        {
            return custom
        }
        for candidate in Self.defaultCLICandidates {
            if fileManager.isExecutableFile(atPath: candidate) {
                return candidate
            }
        }
        if let appPath = resolveAppPath() {
            let embeddedCLI = URL(fileURLWithPath: appPath)
                .appendingPathComponent("Contents/MacOS/Tailscale")
                .path
            if fileManager.isExecutableFile(atPath: embeddedCLI) {
                return embeddedCLI
            }
        }
        return nil
    }

    func resolveAppPath() -> String? {
        let fileManager = FileManager()
        for bundleID in Self.appBundleIdentifiers {
            if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID),
               fileManager.fileExists(atPath: url.path)
            {
                return url.path
            }
        }
        let fallbackPaths = [
            "/Applications/Tailscale.app",
            "\(NSHomeDirectory())/Applications/Tailscale.app"
        ]
        for path in fallbackPaths where fileManager.fileExists(atPath: path) {
            return path
        }
        return nil
    }

    // MARK: - Status & Commands

    func fetchStatus(customCLIPath: String?) async -> TailscaleStatusSnapshot {
        let cliPath = resolveCLIPath(customPath: customCLIPath)
        let appPath = resolveAppPath()

        guard let cliPath else {
            return TailscaleStatusSnapshot(
                cliPath: nil,
                appPath: appPath,
                backendState: .unknown,
                daemonReachable: false,
                lastError: appPath == nil ? "Tailscale is not installed" : "Tailscale CLI not found",
                refreshedAt: Date()
            )
        }

        let result = await runCLI(
            executablePath: cliPath,
            arguments: ["status", "--json"],
            timeoutSeconds: 8
        )

        if result.timedOut {
            return TailscaleStatusSnapshot(
                cliPath: cliPath,
                appPath: appPath,
                backendState: .unknown,
                daemonReachable: false,
                lastError: "Timed out waiting for Tailscale",
                refreshedAt: Date()
            )
        }

        // `tailscale status --json` can return valid JSON even with non-zero exit code
        // (for example when `BackendState` is `Stopped` or `NeedsLogin`).
        if !result.stdout.isEmpty,
           let parsed = try? TailscaleStatusParser.parseStatusJSON(
               result.stdout,
               cliPath: cliPath,
               appPath: appPath,
               now: Date()
           )
        {
            return parsed
        }

        let errorText = result.errorSummary
        let lowerError = errorText.lowercased()
        let isDaemonStopped = lowerError.contains("failed to connect")
            || lowerError.contains("not running")
            || lowerError.contains("tailscaled")
            || lowerError.contains("no such file or directory")

        return TailscaleStatusSnapshot(
            cliPath: cliPath,
            appPath: appPath,
            backendState: isDaemonStopped ? .noState : .unknown,
            daemonReachable: false,
            lastError: isDaemonStopped ? "Tailscale is not running" : errorText,
            refreshedAt: Date()
        )
    }

    func connect(customCLIPath: String?) async -> Result<Void, Error> {
        guard let cliPath = resolveCLIPath(customPath: customCLIPath) else {
            return .failure(TailscaleBridgeError.cliNotFound)
        }
        let result = await runCLI(
            executablePath: cliPath,
            arguments: TailscaleStatusParser.connectArguments,
            timeoutSeconds: 15
        )
        if result.exitCode == 0 && !result.timedOut {
            return .success(())
        }
        return .failure(TailscaleBridgeError.commandFailed(result.errorSummary))
    }

    func disconnect(customCLIPath: String?) async -> Result<Void, Error> {
        guard let cliPath = resolveCLIPath(customPath: customCLIPath) else {
            return .failure(TailscaleBridgeError.cliNotFound)
        }
        let result = await runCLI(
            executablePath: cliPath,
            arguments: ["down"],
            timeoutSeconds: 10
        )
        if result.exitCode == 0 && !result.timedOut {
            return .success(())
        }
        return .failure(TailscaleBridgeError.commandFailed(result.errorSummary))
    }

    func setExitNode(
        target: String?,
        allowLANAccess: Bool,
        customCLIPath: String?
    ) async -> Result<Void, Error> {
        guard let cliPath = resolveCLIPath(customPath: customCLIPath) else {
            return .failure(TailscaleBridgeError.cliNotFound)
        }
        let arguments = TailscaleStatusParser.exitNodeArguments(
            target: target,
            allowLANAccess: allowLANAccess
        )
        let result = await runCLI(
            executablePath: cliPath,
            arguments: arguments,
            timeoutSeconds: 12
        )
        if result.exitCode == 0 && !result.timedOut {
            return .success(())
        }
        return .failure(TailscaleBridgeError.commandFailed(result.errorSummary))
    }

    func sendFilesViaTaildrop(
        fileURLs: [URL],
        toPeer target: String,
        customCLIPath: String?
    ) async -> Result<Void, Error> {
        guard let cliPath = resolveCLIPath(customPath: customCLIPath) else {
            return .failure(TailscaleBridgeError.cliNotFound)
        }
        guard let arguments = TailscaleStatusParser.taildropArguments(
            filePaths: fileURLs.map(\.path),
            peerTarget: target
        ) else {
            return .failure(TailscaleBridgeError.commandFailed("No files selected for Taildrop"))
        }
        // No time limit: the upload takes as long as the files need. Cancelling the task stops it.
        let result = await runCancellableCLI(executablePath: cliPath, arguments: arguments)
        if result.exitCode == 0 && !result.timedOut {
            return .success(())
        }
        return .failure(TailscaleBridgeError.commandFailed(result.errorSummary))
    }

    @MainActor
    @discardableResult
    func launchTailscaleApp() -> Bool {
        guard let appPath = resolveAppPath() else { return false }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = false
        NSWorkspace.shared.openApplication(
            at: URL(fileURLWithPath: appPath),
            configuration: config,
            completionHandler: nil
        )
        return true
    }

    // MARK: - Deadlock-Free Subprocess Runner

    private func runCLI(
        executablePath: String,
        arguments: [String],
        timeoutSeconds: TimeInterval
    ) async -> TailscaleCommandResult {
        await Task.detached(priority: .utility) {
            Self.runCLISynchronously(
                executablePath: executablePath,
                arguments: arguments,
                timeoutSeconds: timeoutSeconds
            )
        }.value
    }

    private func runCancellableCLI(
        executablePath: String,
        arguments: [String]
    ) async -> TailscaleCommandResult {
        let canceller = ProcessCanceller()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                // A GCD queue, so an hours-long wait does not occupy a Swift concurrency thread.
                DispatchQueue.global(qos: .utility).async {
                    continuation.resume(returning: Self.runCLISynchronously(
                        executablePath: executablePath,
                        arguments: arguments,
                        timeoutSeconds: nil,
                        canceller: canceller
                    ))
                }
            }
        } onCancel: {
            canceller.cancel()
        }
    }

    private static func runCLISynchronously(
        executablePath: String,
        arguments: [String],
        timeoutSeconds: TimeInterval?,
        canceller: ProcessCanceller? = nil
    ) -> TailscaleCommandResult {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executablePath)
        process.arguments = arguments

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe
        process.standardInput = FileHandle.nullDevice

        // Install the termination handler before launching so a fast exit can't be missed.
        let exitSemaphore = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in
            exitSemaphore.signal()
        }

        do {
            try process.run()
        } catch {
            process.terminationHandler = nil
            return TailscaleCommandResult(
                exitCode: -1,
                stdout: Data(),
                stderr: error.localizedDescription,
                timedOut: false
            )
        }
        canceller?.attach(process)

        final class PipeCollector: @unchecked Sendable {
            private let lock = NSLock()
            private var stdoutData = Data()
            private var stderrData = Data()

            func setStdout(_ data: Data) {
                lock.lock()
                stdoutData = data
                lock.unlock()
            }

            func setStderr(_ data: Data) {
                lock.lock()
                stderrData = data
                lock.unlock()
            }

            func snapshot() -> (Data, Data) {
                lock.lock()
                defer { lock.unlock() }
                return (stdoutData, stderrData)
            }
        }
        let collector = PipeCollector()
        let readGroup = DispatchGroup()

        readGroup.enter()
        DispatchQueue.global(qos: .utility).async {
            collector.setStdout(stdoutPipe.fileHandleForReading.readDataToEndOfFile())
            readGroup.leave()
        }

        readGroup.enter()
        DispatchQueue.global(qos: .utility).async {
            collector.setStderr(stderrPipe.fileHandleForReading.readDataToEndOfFile())
            readGroup.leave()
        }

        var timedOut = false
        if let timeoutSeconds {
            timedOut = exitSemaphore.wait(timeout: .now() + timeoutSeconds) == .timedOut
        } else {
            exitSemaphore.wait()
        }
        if timedOut && process.isRunning {
            process.terminate()
            _ = exitSemaphore.wait(timeout: .now() + 1.0)
        }

        _ = readGroup.wait(timeout: .now() + 2.0)
        let (stdoutData, stderrData) = collector.snapshot()
        let stderrText = String(data: stderrData, encoding: .utf8) ?? ""

        return TailscaleCommandResult(
            exitCode: timedOut ? -1 : process.terminationStatus,
            stdout: stdoutData,
            stderr: stderrText,
            timedOut: timedOut
        )
    }
}

/// Lets task cancellation terminate a running child process, including one cancelled before launch.
private final class ProcessCanceller: @unchecked Sendable {
    private let lock = NSLock()
    private var process: Process?
    private var isCancelled = false

    /// Call only after `run()` succeeded.
    func attach(_ launched: Process) {
        lock.lock()
        process = launched
        let cancelled = isCancelled
        lock.unlock()
        if cancelled && launched.isRunning {
            launched.terminate()
        }
    }

    func cancel() {
        lock.lock()
        isCancelled = true
        let running = process
        lock.unlock()
        if let running, running.isRunning {
            running.terminate()
        }
    }
}

enum TailscaleBridgeError: LocalizedError {
    case cliNotFound
    case commandFailed(String)

    var errorDescription: String? {
        switch self {
        case .cliNotFound:
            return "Tailscale CLI not found"
        case .commandFailed(let message):
            return message
        }
    }
}
