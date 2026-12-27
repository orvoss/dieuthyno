//
//  ProtonPassCLIService.swift
//  boringNotch
//

import Darwin
import Foundation

struct ProtonPassVaultFetchResult: Sendable {
    let vaults: [ProtonPassVault]
    let items: [ProtonPassItem]
    let details: [String: ProtonPassItemDetail]
    let partialErrors: [String]
    let accountEmail: String?
}

final class ProtonPassCLIService: @unchecked Sendable {
    static let shared = ProtonPassCLIService()

    private let lock = NSLock()
    private let cliGate = CLISerialGate()
    private var activeLoginProcess: Process?
    private var unsupportedShowSecretsCLIPaths = Set<String>()

    init() {}

    // MARK: - Binary Discovery

    /// A usable CLI is a *regular file* (symlinks are followed) with the execute bit. `isExecutableFile`
    /// alone returns `true` for directories, which would make a folder named `pass-cli` look installed.
    static func isUsableExecutable(atPath path: String, fileManager fm: FileManager = .default) -> Bool {
        var isDirectory: ObjCBool = false
        guard fm.fileExists(atPath: path, isDirectory: &isDirectory), !isDirectory.boolValue else {
            return false
        }
        return fm.isExecutableFile(atPath: path)
    }

    /// Synchronous filesystem probe. Call from a background context (or use `resolveCLIPathCached`).
    static func resolveCLIPath(customPath: String) -> String? {
        let fm = FileManager.default
        let trimmedCustom = customPath
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))

        if !trimmedCustom.isEmpty {
            let expanded = NSString(string: trimmedCustom).expandingTildeInPath
            if isUsableExecutable(atPath: expanded, fileManager: fm) {
                return expanded
            }
        }

        let home = NSHomeDirectory()
        let candidates = [
            "/opt/homebrew/bin/pass-cli",
            "/usr/local/bin/pass-cli",
            "\(home)/.local/bin/pass-cli",
            "\(home)/bin/pass-cli",
            "/usr/bin/pass-cli",
        ]

        for candidate in candidates where isUsableExecutable(atPath: candidate, fileManager: fm) {
            return candidate
        }

        if let pathEnv = ProcessInfo.processInfo.environment["PATH"] {
            for dir in pathEnv.split(separator: ":") {
                let candidate = "\(dir)/pass-cli"
                if isUsableExecutable(atPath: candidate, fileManager: fm) {
                    return candidate
                }
            }
        }

        return nil
    }

    private final class CLIPathCache: @unchecked Sendable {
        private let lock = NSLock()
        private var entries: [String: (path: String?, resolvedAt: Date)] = [:]

        func lookup(_ key: String, now: Date = Date()) -> (hit: Bool, path: String?) {
            lock.lock()
            defer { lock.unlock() }
            guard let entry = entries[key] else { return (false, nil) }
            // Positive results live longer than "not installed" so a fresh install is noticed quickly.
            let ttl: TimeInterval = entry.path == nil ? 5 : 60
            guard now.timeIntervalSince(entry.resolvedAt) < ttl else { return (false, nil) }
            return (true, entry.path)
        }

        func store(_ key: String, path: String?) {
            lock.lock()
            entries[key] = (path, Date())
            lock.unlock()
        }
    }

    private static let pathCache = CLIPathCache()

    /// Resolves the CLI path on a background queue (never blocks the main actor) and caches the result briefly.
    static func resolveCLIPathCached(customPath: String, forceRefresh: Bool = false) async -> String? {
        if !forceRefresh {
            let cached = pathCache.lookup(customPath)
            if cached.hit { return cached.path }
        }
        return await withCheckedContinuation { (continuation: CheckedContinuation<String?, Never>) in
            DispatchQueue.global(qos: .userInitiated).async {
                let resolved = resolveCLIPath(customPath: customPath)
                pathCache.store(customPath, path: resolved)
                continuation.resume(returning: resolved)
            }
        }
    }

    private static func enhancedEnvironment() -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        let home = NSHomeDirectory()
        let existing = env["PATH"] ?? ""
        let extra = [
            "/opt/homebrew/bin",
            "/usr/local/bin",
            "\(home)/.local/bin",
            "\(home)/bin",
            "/usr/bin",
            "/bin",
        ]
        var merged: [String] = []
        for entry in existing.split(separator: ":").map(String.init) + extra {
            if !entry.isEmpty && !merged.contains(entry) {
                merged.append(entry)
            }
        }
        env["PATH"] = merged.joined(separator: ":")
        env["NO_COLOR"] = "1"
        return env
    }

    // MARK: - Login State Guard

    var isLoginInProgress: Bool {
        lock.lock()
        defer { lock.unlock() }
        return activeLoginProcess?.isRunning == true
    }

    func cancelBrowserLogin() {
        lock.lock()
        let proc = activeLoginProcess
        activeLoginProcess = nil
        lock.unlock()

        if let proc {
            Self.terminateWithKillEscalation(proc)
        }
    }

    /// Sends SIGTERM, then SIGKILL after a grace period if the process is still alive.
    private static func terminateWithKillEscalation(_ process: Process, graceSeconds: TimeInterval = 2.0) {
        let pid = process.processIdentifier
        if process.isRunning {
            process.terminate()
        }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + graceSeconds) {
            if process.isRunning && pid > 0 {
                _ = Darwin.kill(pid, SIGKILL)
            }
        }
    }

    private static func closePipes(_ pipes: [Pipe]) {
        for pipe in pipes {
            try? pipe.fileHandleForWriting.close()
            try? pipe.fileHandleForReading.close()
        }
    }

    // MARK: - Core Subprocess Runner (Large-Output Safe)

    private struct CommandOutput {
        let exitCode: Int32
        let stdout: Data
        let stderr: Data
    }

    private func runCLI(
        cliPath: String,
        arguments: [String],
        stdinData: Data? = nil,
        timeoutSeconds: TimeInterval = 45
    ) async throws -> Data {
        if isLoginInProgress {
            throw ProtonPassCLIError.notAuthenticated("Finish signing in in your browser first.")
        }

        guard Self.isUsableExecutable(atPath: cliPath) else {
            throw ProtonPassCLIError.notInstalled("pass-cli not found at \(cliPath).")
        }

        let result = try await executeProcess(
            executablePath: cliPath,
            arguments: arguments,
            stdinData: stdinData,
            timeoutSeconds: timeoutSeconds
        )

        if result.exitCode != 0 {
            throw Self.classifyFailure(
                stderr: result.stderr,
                stdout: result.stdout,
                exitCode: result.exitCode,
                cliPath: cliPath
            )
        }

        return result.stdout
    }

    /// Classifies a failed invocation. Both streams are scanned for keywords (so errors printed on stdout
    /// still map to the right category), but only *sanitized stderr* is ever surfaced as message text:
    /// stdout can carry partial JSON with decrypted secrets and must never reach the UI.
    static func classifyFailure(
        stderr: Data,
        stdout: Data,
        exitCode: Int32,
        cliPath: String
    ) -> ProtonPassCLIError {
        let stderrText = (String(data: stderr, encoding: .utf8) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let stdoutText = (String(data: stdout, encoding: .utf8) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let combined = [stderrText, stdoutText].filter { !$0.isEmpty }.joined(separator: "\n")

        let classified = classifyError(combined, cliPath: cliPath)
        guard case .commandFailed = classified else { return classified }

        let safe = sanitizeErrorText(stderrText)
        return .commandFailed(safe.isEmpty ? "pass-cli exited with status \(exitCode)." : safe)
    }

    /// Redacts obvious secret-bearing fragments and caps the length of text shown to the user.
    static func sanitizeErrorText(_ text: String, limit: Int = 240) -> String {
        var result = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !result.isEmpty else { return "" }

        // Raw JSON on an error path is item data, not a message.
        if result.hasPrefix("{") || result.hasPrefix("[") {
            return "pass-cli returned an unexpected error."
        }

        let redactions: [(pattern: String, template: String)] = [
            (
                #"(?i)(?<![A-Za-z0-9_])("?(?:password|passwd|secret|token|totp_uri|totp|private_key|cvv|verification_number|pin|api_key|apikey|authorization)"?\s*[:=]\s*)("(?:[^"\\]|\\.)*"|\S+)"#,
                "$1\"[redacted]\""
            ),
            (#"(?i)(bearer\s+)\S+"#, "$1[redacted]"),
            (#"(?i)otpauth://\S+"#, "[redacted]"),
        ]
        for redaction in redactions {
            result = result.replacingOccurrences(
                of: redaction.pattern,
                with: redaction.template,
                options: .regularExpression
            )
        }
        return String(result.prefix(limit))
    }

    /// Thread-safe async FIFO gate that ensures at most one `pass-cli` process runs at a time.
    /// Prevents concurrent invocations from racing on the same rotating OAuth refresh token.
    private final class CLISerialGate: @unchecked Sendable {
        private final class Waiter: @unchecked Sendable {
            var continuation: CheckedContinuation<Void, Error>?
            var cancelled = false
            var acquired = false
        }

        private let lock = NSLock()
        private var isHeld = false
        private var waiters: [Waiter] = []

        func acquire() async throws {
            try Task.checkCancellation()

            let acquiredImmediately: Bool = lock.withLock {
                if !isHeld {
                    isHeld = true
                    return true
                }
                return false
            }
            if acquiredImmediately {
                return
            }

            let waiter = Waiter()
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                    enum Action {
                        case acquired
                        case cancelled
                        case queued
                    }
                    let action: Action = lock.withLock {
                        if waiter.cancelled {
                            return .cancelled
                        }
                        if !isHeld {
                            isHeld = true
                            waiter.acquired = true
                            return .acquired
                        }
                        waiter.continuation = continuation
                        waiters.append(waiter)
                        return .queued
                    }
                    switch action {
                    case .acquired:
                        continuation.resume()
                    case .cancelled:
                        continuation.resume(throwing: CancellationError())
                    case .queued:
                        break
                    }
                }
            } onCancel: {
                let cancelledContinuation: CheckedContinuation<Void, Error>? = lock.withLock {
                    waiter.cancelled = true
                    guard !waiter.acquired else {
                        return nil
                    }
                    if let index = waiters.firstIndex(where: { $0 === waiter }) {
                        waiters.remove(at: index)
                        let cont = waiter.continuation
                        waiter.continuation = nil
                        return cont
                    }
                    return nil
                }
                cancelledContinuation?.resume(throwing: CancellationError())
            }
        }

        func release() {
            let nextContinuation: CheckedContinuation<Void, Error>? = lock.withLock {
                while !waiters.isEmpty {
                    let next = waiters.removeFirst()
                    if next.cancelled {
                        continue
                    }
                    if let cont = next.continuation {
                        next.continuation = nil
                        next.acquired = true
                        return cont
                    }
                }
                isHeld = false
                return nil
            }
            nextContinuation?.resume()
        }
    }

    private final class ProcessExecutionState: @unchecked Sendable {
        private let lock = NSLock()
        private var didResume = false
        private var isTaskCancelled = false
        private var didTimeout = false
        private var didLaunch = false
        private var didReleaseGate = false
        private var onReleaseGate: (() -> Void)?
        private var continuation: CheckedContinuation<CommandOutput, Error>?
        private var pendingResult: Result<CommandOutput, Error>?
        private var timeoutWork: DispatchWorkItem?
        var outData = Data()
        var errData = Data()

        init(onReleaseGate: @escaping @Sendable () -> Void) {
            self.onReleaseGate = onReleaseGate
        }

        /// Attaches the continuation. If a result was already produced (e.g. cancellation
        /// arrived before the continuation existed), it is delivered immediately.
        func attach(_ cont: CheckedContinuation<CommandOutput, Error>) {
            lock.lock()
            if let pending = pendingResult {
                pendingResult = nil
                didResume = true
                lock.unlock()
                cont.resume(with: pending)
                return
            }
            continuation = cont
            lock.unlock()
        }

        func resumeOnce(_ result: Result<CommandOutput, Error>) {
            lock.lock()
            guard !didResume else {
                lock.unlock()
                return
            }
            guard let cont = continuation else {
                if pendingResult == nil { pendingResult = result }
                lock.unlock()
                return
            }
            didResume = true
            continuation = nil
            lock.unlock()
            cont.resume(with: result)
        }

        func releaseGateOnce() {
            let release: (() -> Void)? = lock.withLock {
                guard !didReleaseGate else { return nil }
                didReleaseGate = true
                let fn = onReleaseGate
                onReleaseGate = nil
                return fn
            }
            release?()
        }

        func setTimeoutWork(_ work: DispatchWorkItem) {
            lock.lock()
            timeoutWork = work
            lock.unlock()
        }

        func cancelTimeout() {
            lock.lock()
            let work = timeoutWork
            lock.unlock()
            work?.cancel()
        }

        /// Returns false if cancelled or timed out before launch; otherwise records that the launch is going ahead.
        func markLaunching() -> Bool {
            lock.lock()
            defer { lock.unlock() }
            if isTaskCancelled || didTimeout { return false }
            didLaunch = true
            return true
        }

        /// Records caller task cancellation. Returns whether the process launch had already begun.
        func markTaskCancelled() -> Bool {
            lock.lock()
            defer { lock.unlock() }
            isTaskCancelled = true
            return didLaunch
        }

        /// Records a hard timeout. Returns whether the process launch had already begun.
        func markTimedOut() -> Bool {
            lock.lock()
            defer { lock.unlock() }
            didTimeout = true
            return didLaunch
        }

        var wasTimedOut: Bool {
            lock.lock()
            defer { lock.unlock() }
            return didTimeout
        }
    }

    private func executeProcess(
        executablePath: String,
        arguments: [String],
        stdinData: Data?,
        timeoutSeconds: TimeInterval,
        rejectDuringLogin: Bool = true
    ) async throws -> CommandOutput {
        try await cliGate.acquire()

        if Task.isCancelled {
            cliGate.release()
            throw CancellationError()
        }
        if rejectDuringLogin && isLoginInProgress {
            cliGate.release()
            throw ProtonPassCLIError.notAuthenticated("Finish signing in in your browser first.")
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: executablePath)
        process.arguments = arguments
        process.environment = Self.enhancedEnvironment()

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        let stdinPipe = Pipe()
        process.standardInput = stdinPipe

        let gate = self.cliGate
        let state = ProcessExecutionState {
            gate.release()
        }

        let timeoutWork = DispatchWorkItem {
            // Prevent a not-yet-launched process from starting after the timeout fired.
            let launched = state.markTimedOut()
            if launched {
                Self.terminateWithKillEscalation(process)
            }
            state.resumeOnce(.failure(ProtonPassCLIError.timeout("pass-cli timed out. Please try again.")))
        }
        state.setTimeoutWork(timeoutWork)

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<CommandOutput, Error>) in
                state.attach(continuation)

                DispatchQueue.global(qos: .userInitiated).asyncAfter(
                    deadline: .now() + timeoutSeconds,
                    execute: timeoutWork
                )

                DispatchQueue.global(qos: .userInitiated).async {
                    guard state.markLaunching() else {
                        state.cancelTimeout()
                        Self.closePipes([stdinPipe, stdoutPipe, stderrPipe])
                        state.releaseGateOnce()
                        state.resumeOnce(.failure(CancellationError()))
                        return
                    }

                    do {
                        try process.run()
                    } catch {
                        state.cancelTimeout()
                        Self.closePipes([stdinPipe, stdoutPipe, stderrPipe])
                        state.releaseGateOnce()
                        state.resumeOnce(.failure(ProtonPassCLIError.notInstalled(error.localizedDescription)))
                        return
                    }

                    // A timeout may have landed between markLaunching and run().
                    // Caller task cancellation intentionally does NOT kill an already-launched process.
                    if state.wasTimedOut {
                        Self.terminateWithKillEscalation(process)
                    }

                    if let stdinData {
                        try? stdinPipe.fileHandleForWriting.write(contentsOf: stdinData)
                    }
                    try? stdinPipe.fileHandleForWriting.close()

                    // Drain stdout and stderr concurrently to avoid pipe buffer deadlocks on large vaults.
                    let readGroup = DispatchGroup()

                    readGroup.enter()
                    DispatchQueue.global(qos: .userInitiated).async {
                        state.outData = (try? stdoutPipe.fileHandleForReading.readToEnd()) ?? Data()
                        readGroup.leave()
                    }

                    readGroup.enter()
                    DispatchQueue.global(qos: .userInitiated).async {
                        state.errData = (try? stderrPipe.fileHandleForReading.readToEnd()) ?? Data()
                        readGroup.leave()
                    }

                    process.waitUntilExit()
                    readGroup.wait()
                    state.cancelTimeout()
                    state.releaseGateOnce()

                    state.resumeOnce(.success(CommandOutput(
                        exitCode: process.terminationStatus,
                        stdout: state.outData,
                        stderr: state.errData
                    )))
                }
            }
        } onCancel: {
            _ = state.markTaskCancelled()
            // Never kill an already-launched pass-cli process on UI task cancellation: if it already
            // rotated a Proton refresh token on the server, terminating it before it persists the new
            // token to Keychain permanently signs the user out. Resume the caller immediately so the
            // UI stays responsive, while the background worker lets the process finish (still bounded
            // by timeoutWork) and holds the serial gate until it exits.
            state.resumeOnce(.failure(CancellationError()))
        }
    }

    // MARK: - Error Classification

    static func classifyError(_ output: String, cliPath: String) -> ProtonPassCLIError {
        let lower = output.lowercased()

        if lower.contains("not allowed by policy") {
            return .hiddenByPolicy("Viewing this vault's contents is restricted by policy.")
        }
        if lower.contains("session is locked") || lower.contains("reason: sessionlocked") {
            return .sessionLocked("Your Proton Pass CLI session is locked.")
        }
        if lower.contains("cannot get the encryption key") || lower.contains("error creating client features") {
            return .keyringError("pass-cli could not access macOS Keychain. Try running 'pass-cli login' in Terminal.")
        }
        if lower.contains("requires an authenticated client")
            || lower.contains("not authenticated")
            || lower.contains("login required")
            || lower.contains("please login")
            || lower.contains("not logged in")
            || lower.contains("session has been invalidated")
            || lower.contains("no active session")
        {
            return .notAuthenticated("Not signed in to Proton Pass CLI.")
        }
        let unsupportedPhrases = [
            "unrecognized subcommand", "unknown subcommand", "invalid subcommand",
            "unknown command", "no such command", "unexpected argument",
            "unknown flag", "unknown option", "unrecognized option", "unrecognized argument",
        ]
        if unsupportedPhrases.contains(where: { lower.contains($0) }) {
            return .unsupported("This version of pass-cli doesn't support that action. Update pass-cli and try again.")
        }
        let missingBinaryPhrase = lower.contains("no such file")
            || lower.contains("not found")
            || lower.contains("command not found")
        let mentionsCLI = lower.contains(cliPath.lowercased()) || lower.contains("pass-cli")
        let mentionsOtherResource = lower.contains("session")
            || lower.contains("config")
            || lower.contains("vault")
            || lower.contains("keyring")
        if missingBinaryPhrase && mentionsCLI && !mentionsOtherResource {
            return .notInstalled("pass-cli was not found.")
        }
        if lower.contains("network")
            || lower.contains("timed out")
            || lower.contains("timeout")
            || lower.contains("connection refused")
            || lower.contains("dns")
        {
            return .networkError("Network error while reaching Proton Pass.")
        }

        let message = sanitizeErrorText(output)
        return .commandFailed(message.isEmpty ? "pass-cli failed with an unknown error." : message)
    }

    // MARK: - High-Level CLI Operations

    func checkSession(cliPath: String) async throws -> String? {
        let data = try await runCLI(cliPath: cliPath, arguments: ["info", "--output", "json"], timeoutSeconds: 15)
        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let email = json["email"] as? String, !email.isEmpty {
                return email
            }
            if let user = json["user_email"] as? String, !user.isEmpty {
                return user
            }
        }
        return nil
    }

    private struct ItemBatch: Sendable {
        let items: [ProtonPassItem]
        let details: [String: ProtonPassItemDetail]
    }

    private struct FetchJob: Sendable {
        let index: Int
        let shareId: String
        let vaultName: String
        let sharedWithMe: Bool
    }

    private struct FetchJobOutcome: Sendable {
        let job: FetchJob
        let items: [ProtonPassItem]
        let details: [String: ProtonPassItemDetail]
        let failure: Error?
    }

    private static func isGlobalFailure(_ error: Error) -> Bool {
        guard let cliError = error as? ProtonPassCLIError else { return false }
        switch cliError {
        case .notAuthenticated, .sessionLocked, .notInstalled, .keyringError:
            return true
        case .hiddenByPolicy, .networkError, .timeout, .commandFailed, .invalidOutput, .unsupported:
            return false
        }
    }

    private func fetchSharedShareIDsBestEffort(cliPath: String) async -> [String] {
        do {
            let data = try await runCLI(
                cliPath: cliPath,
                arguments: ["share", "list", "--only-items", "true", "--output", "json"],
                timeoutSeconds: 15
            )
            return ProtonPassJSONParser.parseShareIDs(from: data)
        } catch {
            return []
        }
    }

    private func accountEmailIfRequested(_ include: Bool, cliPath: String) async -> String? {
        guard include else { return nil }
        return try? await checkSession(cliPath: cliPath)
    }

    /// Lists vaults and items sequentially so `pass-cli` never runs concurrently against the same
    /// rotating OAuth refresh token.
    func fetchAllVaultsAndItems(
        cliPath: String,
        includeAccountEmail: Bool = false
    ) async throws -> ProtonPassVaultFetchResult {
        let vaultData = try await runCLI(
            cliPath: cliPath,
            arguments: ["vault", "list", "--output", "json"],
            timeoutSeconds: 25
        )
        var vaults = try ProtonPassJSONParser.parseVaults(from: vaultData)
        try Task.checkCancellation()

        let sharedIDs = await fetchSharedShareIDsBestEffort(cliPath: cliPath)
        try Task.checkCancellation()

        let accountEmail = await accountEmailIfRequested(includeAccountEmail, cliPath: cliPath)
        try Task.checkCancellation()

        let vaultShareIDs = Set(vaults.map(\.shareId))
        var jobs: [FetchJob] = vaults.enumerated().map {
            FetchJob(index: $0.offset, shareId: $0.element.shareId, vaultName: $0.element.name, sharedWithMe: false)
        }
        for shareId in sharedIDs where !vaultShareIDs.contains(shareId) {
            jobs.append(FetchJob(index: jobs.count, shareId: shareId, vaultName: "Shared with Me", sharedWithMe: true))
        }

        // One failing vault must not sink the rest; failures of shared shares are best-effort and ignored.
        var outcomes: [FetchJobOutcome] = []
        outcomes.reserveCapacity(jobs.count)
        for job in jobs {
            try Task.checkCancellation()
            do {
                let batch = try await fetchItemsForVault(
                    cliPath: cliPath,
                    shareId: job.shareId,
                    vaultName: job.vaultName,
                    sharedWithMe: job.sharedWithMe
                )
                outcomes.append(FetchJobOutcome(job: job, items: batch.items, details: batch.details, failure: nil))
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                if !job.sharedWithMe && Self.isGlobalFailure(error) { throw error }
                outcomes.append(FetchJobOutcome(job: job, items: [], details: [:], failure: error))
            }
        }

        var allItems: [ProtonPassItem] = []
        var allDetails: [String: ProtonPassItemDetail] = [:]
        var seenKeys = Set<String>()
        var partialErrors: [String] = []
        var succeededVaultCount = 0
        var firstFailure: Error?
        var foundShared = false

        for outcome in outcomes {
            if let failure = outcome.failure {
                if !outcome.job.sharedWithMe {
                    if firstFailure == nil { firstFailure = failure }
                    partialErrors.append("\(outcome.job.vaultName): \(failure.localizedDescription)")
                }
                continue
            }
            if !outcome.job.sharedWithMe { succeededVaultCount += 1 }
            for item in outcome.items where seenKeys.insert(item.id).inserted {
                allItems.append(item)
                if outcome.job.sharedWithMe { foundShared = true }
            }
            for (key, detail) in outcome.details {
                allDetails[key] = detail
            }
        }

        if !vaults.isEmpty && succeededVaultCount == 0, let firstFailure {
            throw firstFailure
        }

        // Fill in vault item counts the CLI did not report.
        var countsByShare: [String: Int] = [:]
        for item in allItems { countsByShare[item.shareId, default: 0] += 1 }
        vaults = vaults.map { vault in
            guard vault.itemCount == nil else { return vault }
            return ProtonPassVault(
                shareId: vault.shareId,
                name: vault.name,
                itemCount: countsByShare[vault.shareId] ?? 0,
                lastUpdated: vault.lastUpdated
            )
        }
        if foundShared {
            let sharedCount = allItems.filter(\.sharedWithMe).count
            vaults.append(ProtonPassVault(shareId: "__shared_with_me__", name: "Shared with Me", itemCount: sharedCount))
        }

        allItems.sort { lhs, rhs in
            if lhs.pinned != rhs.pinned { return lhs.pinned && !rhs.pinned }
            return lhs.title.localizedCaseInsensitiveCompare(rhs.title) == .orderedAscending
        }

        return ProtonPassVaultFetchResult(
            vaults: vaults,
            items: allItems,
            details: allDetails,
            partialErrors: partialErrors,
            accountEmail: accountEmail
        )
    }

    private func isShowSecretsUnsupported(for cliPath: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return unsupportedShowSecretsCLIPaths.contains(cliPath)
    }

    private func markShowSecretsUnsupported(for cliPath: String) {
        lock.lock()
        unsupportedShowSecretsCLIPaths.insert(cliPath)
        lock.unlock()
    }

    /// Lists the items of one vault with `--show-secrets` so every item's detail is hydrated in a single
    /// CLI call per vault (avoiding a slow `pass-cli item view` subprocess on every selection).
    /// Falls back to metadata-only listing if vault policy blocks bulk secrets or the CLI lacks the flag.
    private func fetchItemsForVault(
        cliPath: String,
        shareId: String,
        vaultName: String,
        sharedWithMe: Bool
    ) async throws -> ItemBatch {
        // Use --flag=value because Proton share IDs are base64url and can begin with '-'.
        if !isShowSecretsUnsupported(for: cliPath) {
            do {
                let data = try await runCLI(
                    cliPath: cliPath,
                    arguments: ["item", "list", "--share-id=\(shareId)", "--output", "json", "--show-secrets"],
                    timeoutSeconds: 30
                )
                let parsed = try ProtonPassJSONParser.parseItemList(
                    from: data,
                    vaultName: vaultName,
                    shareIdOverride: shareId,
                    sharedWithMe: sharedWithMe
                )
                return ItemBatch(items: parsed.items, details: parsed.hydratedDetails)
            } catch let error as ProtonPassCLIError {
                switch error {
                case .hiddenByPolicy:
                    break
                case .unsupported:
                    markShowSecretsUnsupported(for: cliPath)
                case .commandFailed(let msg) where msg.lowercased().contains("show-secrets"):
                    markShowSecretsUnsupported(for: cliPath)
                default:
                    throw error
                }
            }
        }

        let fallback = try await runCLI(
            cliPath: cliPath,
            arguments: ["item", "list", "--share-id=\(shareId)", "--output", "json"],
            timeoutSeconds: 30
        )
        let parsed = try ProtonPassJSONParser.parseItemList(
            from: fallback,
            vaultName: vaultName,
            shareIdOverride: shareId,
            sharedWithMe: sharedWithMe
        )
        return ItemBatch(items: parsed.items, details: parsed.hydratedDetails)
    }

    func fetchItemDetail(
        cliPath: String,
        shareId: String,
        itemId: String,
        vaultName: String
    ) async throws -> ProtonPassItemDetail {
        let data = try await runCLI(
            cliPath: cliPath,
            arguments: ["item", "view", "--share-id=\(shareId)", "--item-id=\(itemId)", "--output", "json"],
            timeoutSeconds: 20
        )
        return try ProtonPassJSONParser.parseItemDetail(
            from: data,
            vaultNameOverride: vaultName,
            shareIdOverride: shareId
        )
    }

    func fetchTOTPCodes(cliPath: String, shareId: String, itemId: String) async throws -> [String: String] {
        let data = try await Self.withinOneTOTPWindow {
            try await runCLI(
                cliPath: cliPath,
                arguments: ["item", "totp", "--share-id=\(shareId)", "--item-id=\(itemId)", "--output", "json"],
                timeoutSeconds: 15
            )
        }
        return ProtonPassJSONParser.parseTOTPCodes(from: data)
    }

    /// Callers date a code's expiry from when they receive it, so a call that straddled a 30 s boundary
    /// (and may hold the previous window's code) is repeated.
    static func withinOneTOTPWindow<T>(
        now: () -> Date = { Date() },
        _ operation: () async throws -> T
    ) async rethrows -> T {
        let startWindow = Int(now().timeIntervalSince1970) / 30
        let result = try await operation()
        guard Int(now().timeIntervalSince1970) / 30 != startWindow else { return result }
        return try await operation()
    }

    func unlockSession(cliPath: String, code: String) async throws {
        let payload = Data((code + "\n").utf8)
        do {
            _ = try await runCLI(
                cliPath: cliPath,
                arguments: ["session", "unlock"],
                stdinData: payload,
                timeoutSeconds: 20
            )
            return
        } catch ProtonPassCLIError.commandFailed(let msg) {
            let lower = msg.lowercased()
            let ttyHints = [
                "tty", "terminal", "ioctl", "enxio", "device not configured",
                "read password", "failed to read", "not a tty",
            ]
            guard ttyHints.contains(where: { lower.contains($0) }) else {
                throw ProtonPassCLIError.commandFailed(msg)
            }
        }

        // The CLI wants a TTY for the prompt; retry under a pseudo-terminal via script(1).
        let scriptPath = "/usr/bin/script"
        let fallbackFailure = ProtonPassCLIError.commandFailed(
            "Could not unlock session automatically. Run 'pass-cli session unlock' in Terminal, then click Retry."
        )
        guard FileManager.default.isExecutableFile(atPath: scriptPath) else {
            throw fallbackFailure
        }

        let result: CommandOutput
        do {
            result = try await executeProcess(
                executablePath: scriptPath,
                arguments: ["-q", "/dev/null", cliPath, "session", "unlock"],
                stdinData: payload,
                timeoutSeconds: 20
            )
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw fallbackFailure
        }

        if result.exitCode != 0 {
            let combined = [result.stderr, result.stdout]
                .map { (String(data: $0, encoding: .utf8) ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .joined(separator: "\n")
            let classified = Self.classifyError(combined, cliPath: cliPath)
            if Self.isGlobalFailure(classified) { throw classified }
            throw fallbackFailure
        }
    }

    func logout(cliPath: String, force: Bool = false) async throws {
        let args = force ? ["logout", "--force"] : ["logout"]
        _ = try await runCLI(cliPath: cliPath, arguments: args, timeoutSeconds: 15)
    }

    /// Locks the pass-cli session (the next command needs `session unlock`). Throws `.unsupported`
    /// on a pass-cli build without `session lock`.
    func lockSession(cliPath: String) async throws {
        _ = try await runCLI(cliPath: cliPath, arguments: ["session", "lock"], timeoutSeconds: 10)
    }

    // MARK: - Write Actions
    //
    // Item contents (passwords, notes) are always handed to pass-cli as a JSON template on stdin
    // (`--from-template -`), never as command-line arguments, which any local user can read via `ps`.
    // An older pass-cli without a given subcommand/flag surfaces as `ProtonPassCLIError.unsupported`.

    func createLogin(
        cliPath: String,
        shareId: String,
        title: String,
        username: String,
        email: String,
        password: String,
        url: String
    ) async throws {
        var template: [String: Any] = ["title": title]
        if !username.isEmpty { template["username"] = username }
        if !email.isEmpty { template["email"] = email }
        if !password.isEmpty { template["password"] = password }
        if !url.isEmpty { template["urls"] = [url] }
        let body = try JSONSerialization.data(withJSONObject: template)
        _ = try await runCLI(
            cliPath: cliPath,
            arguments: ["item", "create", "login", "--share-id=\(shareId)", "--from-template", "-"],
            stdinData: body,
            timeoutSeconds: 30
        )
    }

    func createNote(cliPath: String, shareId: String, title: String, note: String) async throws {
        let template: [String: Any] = ["title": title, "note": note]
        let body = try JSONSerialization.data(withJSONObject: template)
        _ = try await runCLI(
            cliPath: cliPath,
            arguments: ["item", "create", "note", "--share-id=\(shareId)", "--from-template", "-"],
            stdinData: body,
            timeoutSeconds: 30
        )
    }

    /// Creates a Hide-My-Email alias and returns its address when pass-cli prints it.
    func createAlias(cliPath: String, shareId: String, prefix: String, title: String?) async throws -> String? {
        var args = ["item", "alias", "create", "--share-id=\(shareId)", "--prefix=\(prefix)", "--output", "json"]
        if let title, !title.isEmpty { args.append("--title=\(title)") }
        let data = try await runCLI(cliPath: cliPath, arguments: args, timeoutSeconds: 40)
        return Self.extractAliasAddress(from: data)
    }

    /// Updates non-secret fields only (title / username / email); secrets are never sent as arguments.
    func updateItemFields(
        cliPath: String,
        shareId: String,
        itemId: String,
        fields: [String: String]
    ) async throws {
        guard !fields.isEmpty else { return }
        var args = ["item", "update", "--share-id=\(shareId)", "--item-id=\(itemId)"]
        for key in fields.keys.sorted() {
            args.append("--field")
            args.append("\(key)=\(fields[key] ?? "")")
        }
        _ = try await runCLI(cliPath: cliPath, arguments: args, timeoutSeconds: 30)
    }

    func setPinned(cliPath: String, shareId: String, itemId: String, pinned: Bool) async throws {
        _ = try await runCLI(
            cliPath: cliPath,
            arguments: ["item", pinned ? "pin" : "unpin", "--share-id=\(shareId)", "--item-id=\(itemId)"],
            timeoutSeconds: 20
        )
    }

    func setFavorite(cliPath: String, shareId: String, itemId: String, favorite: Bool) async throws {
        _ = try await runCLI(
            cliPath: cliPath,
            arguments: ["item", favorite ? "favorite" : "unfavorite", "--share-id=\(shareId)", "--item-id=\(itemId)"],
            timeoutSeconds: 20
        )
    }

    func trashItem(cliPath: String, shareId: String, itemId: String) async throws {
        _ = try await runCLI(
            cliPath: cliPath,
            arguments: ["item", "trash", "--share-id=\(shareId)", "--item-id=\(itemId)"],
            timeoutSeconds: 20
        )
    }

    func deleteItem(cliPath: String, shareId: String, itemId: String) async throws {
        _ = try await runCLI(
            cliPath: cliPath,
            arguments: ["item", "delete", "--share-id=\(shareId)", "--item-id=\(itemId)"],
            timeoutSeconds: 20
        )
    }

    /// Pulls an alias address out of `item alias create` output (JSON object or plain text).
    static func extractAliasAddress(from data: Data) -> String? {
        func firstEmail(in text: String) -> String? {
            guard let range = text.range(
                of: #"[A-Za-z0-9._%+\-]+@[A-Za-z0-9.\-]+\.[A-Za-z]{2,}"#,
                options: .regularExpression
            ) else { return nil }
            return String(text[range])
        }

        if let json = try? JSONSerialization.jsonObject(with: data) {
            func search(_ value: Any) -> String? {
                if let str = value as? String { return firstEmail(in: str) }
                if let dict = value as? [String: Any] {
                    for key in ["alias_email", "aliasEmail", "alias", "email", "address"] {
                        if let found = dict[key].flatMap(search) { return found }
                    }
                    for nested in dict.values {
                        if let found = search(nested) { return found }
                    }
                } else if let array = value as? [Any] {
                    for nested in array {
                        if let found = search(nested) { return found }
                    }
                }
                return nil
            }
            if let found = search(json) { return found }
        }
        return firstEmail(in: String(data: data, encoding: .utf8) ?? "")
    }

    // MARK: - Browser Login Flow (`pass-cli login`)

    private final class LoginStreamState: @unchecked Sendable {
        enum Stream {
            case stdout
            case stderr
        }

        private let lock = NSLock()
        /// Serializes every read of the login pipes (readability handlers and the post-exit drain).
        private let ioQueue = DispatchQueue(label: "com.orvoss.dieuthyno.protonpass.login-io")
        private var accumulated = ""
        private var pendingOut = Data()
        private var pendingErr = Data()
        private var didEmitURL = false
        private var didEmitFinishing = false
        private var didResume = false
        /// Only touched on `ioQueue`.
        private var isDrained = false
        private var continuation: CheckedContinuation<Void, Error>?
        private let outPipe: Pipe
        private let errPipe: Pipe
        private let onLoginURL: @Sendable (String) -> Void
        private let onFinishing: @Sendable () -> Void

        init(
            continuation: CheckedContinuation<Void, Error>,
            outPipe: Pipe,
            errPipe: Pipe,
            onLoginURL: @escaping @Sendable (String) -> Void,
            onFinishing: @escaping @Sendable () -> Void
        ) {
            self.continuation = continuation
            self.outPipe = outPipe
            self.errPipe = errPipe
            self.onLoginURL = onLoginURL
            self.onFinishing = onFinishing
        }

        func resumeOnce(_ result: Result<Void, Error>) {
            lock.lock()
            guard !didResume, let cont = continuation else {
                lock.unlock()
                return
            }
            didResume = true
            continuation = nil
            lock.unlock()

            outPipe.fileHandleForReading.readabilityHandler = nil
            errPipe.fileHandleForReading.readabilityHandler = nil
            cont.resume(with: result)
        }

        /// Starts streaming both pipes. Each read is serialized on `ioQueue`, so it can never race the
        /// final drain performed after the process exits.
        func startReading() {
            install(on: outPipe, stream: .stdout)
            install(on: errPipe, stream: .stderr)
        }

        private func install(on pipe: Pipe, stream: Stream) {
            pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
                guard let self else {
                    handle.readabilityHandler = nil
                    return
                }
                self.ioQueue.sync {
                    guard !self.isDrained else {
                        handle.readabilityHandler = nil
                        return
                    }
                    let data = handle.availableData
                    if data.isEmpty {
                        handle.readabilityHandler = nil
                    } else {
                        self.ingest(data, stream: stream)
                    }
                }
            }
        }

        /// Called after the process exited: stops the handlers first, then reads whatever is left in both
        /// pipes (still on `ioQueue`), flushes partial UTF-8 and finally runs `completion`.
        func drainAfterTermination(_ completion: @escaping @Sendable () -> Void) {
            ioQueue.async { [self] in
                outPipe.fileHandleForReading.readabilityHandler = nil
                errPipe.fileHandleForReading.readabilityHandler = nil
                isDrained = true

                let tailOut = (try? outPipe.fileHandleForReading.readToEnd()) ?? Data()
                let tailErr = (try? errPipe.fileHandleForReading.readToEnd()) ?? Data()
                ingest(tailOut, stream: .stdout)
                ingest(tailErr, stream: .stderr)
                ingest(Data(), stream: .stdout, flush: true)
                ingest(Data(), stream: .stderr, flush: true)
                completion()
            }
        }

        /// Buffers raw bytes per stream and decodes only complete UTF-8 sequences, so a multi-byte
        /// character split across two reads is not dropped.
        private func ingest(_ chunk: Data, stream: Stream, flush: Bool = false) {
            lock.lock()
            let text: String
            switch stream {
            case .stdout:
                text = ProtonPassCLIService.decodeUTF8Chunk(pending: &pendingOut, appending: chunk, flush: flush)
            case .stderr:
                text = ProtonPassCLIService.decodeUTF8Chunk(pending: &pendingErr, appending: chunk, flush: flush)
            }
            guard !text.isEmpty else {
                lock.unlock()
                return
            }
            accumulated += text
            let snapshot = accumulated
            let alreadyURL = didEmitURL
            let alreadyFinishing = didEmitFinishing
            lock.unlock()

            if !alreadyURL, let url = ProtonPassCLIService.extractProtonLoginURL(from: snapshot) {
                lock.lock()
                let shouldEmit = !didEmitURL
                didEmitURL = true
                lock.unlock()
                if shouldEmit {
                    onLoginURL(url)
                }
            }

            if !alreadyFinishing {
                let lower = snapshot.lowercased()
                if lower.contains("web authentication complete") || lower.contains("web authentication succeeded") {
                    lock.lock()
                    let shouldEmit = !didEmitFinishing
                    didEmitFinishing = true
                    lock.unlock()
                    if shouldEmit {
                        onFinishing()
                    }
                }
            }
        }

        func sanitizedFailure() -> String {
            lock.lock()
            let text = accumulated
            lock.unlock()
            return ProtonPassCLIService.sanitizeLoginFailure(text)
        }
    }

    func startBrowserLogin(
        cliPath: String,
        onLoginURL: @escaping @Sendable (String) -> Void,
        onFinishing: @escaping @Sendable () -> Void
    ) async throws {
        guard Self.isUsableExecutable(atPath: cliPath) else {
            throw ProtonPassCLIError.notInstalled("pass-cli not found.")
        }

        cancelBrowserLogin()

        let process = Process()
        process.executableURL = URL(fileURLWithPath: cliPath)
        process.arguments = ["login"]
        process.environment = Self.enhancedEnvironment()

        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe

        lock.withLock {
            activeLoginProcess = process
        }

        defer {
            lock.withLock {
                if activeLoginProcess === process {
                    activeLoginProcess = nil
                }
            }
        }

        try Task.checkCancellation()

        let control = LoginControl()

        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                let state = LoginStreamState(
                    continuation: continuation,
                    outPipe: outPipe,
                    errPipe: errPipe,
                    onLoginURL: onLoginURL,
                    onFinishing: onFinishing
                )

                let timeoutWork = DispatchWorkItem {
                    Self.terminateWithKillEscalation(process)
                    state.resumeOnce(.failure(ProtonPassCLIError.timeout("Browser sign-in timed out. Try again.")))
                }

                guard control.register(state: state, timeoutWork: timeoutWork) else {
                    // Cancelled before the process was started.
                    state.resumeOnce(.failure(CancellationError()))
                    return
                }

                state.startReading()

                DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 300, execute: timeoutWork)

                process.terminationHandler = { proc in
                    timeoutWork.cancel()
                    let status = proc.terminationStatus
                    state.drainAfterTermination {
                        if status == 0 {
                            state.resumeOnce(.success(()))
                        } else {
                            let sanitized = state.sanitizedFailure()
                            state.resumeOnce(.failure(ProtonPassCLIError.commandFailed(
                                sanitized.isEmpty ? "Browser sign-in did not complete." : sanitized
                            )))
                        }
                    }
                }

                do {
                    try process.run()
                } catch {
                    timeoutWork.cancel()
                    state.resumeOnce(.failure(ProtonPassCLIError.notInstalled(error.localizedDescription)))
                    return
                }

                // Cancellation may have arrived while the process was starting.
                if control.markLaunched() {
                    timeoutWork.cancel()
                    Self.terminateWithKillEscalation(process)
                    state.resumeOnce(.failure(CancellationError()))
                }
            }
        } onCancel: {
            let (state, timeoutWork, launched) = control.cancel()
            timeoutWork?.cancel()
            if launched {
                Self.terminateWithKillEscalation(process)
            }
            state?.resumeOnce(.failure(CancellationError()))
        }
    }

    /// Coordinates task cancellation with process launch for the browser login flow.
    private final class LoginControl: @unchecked Sendable {
        private let lock = NSLock()
        private var cancelled = false
        private var launched = false
        private var state: LoginStreamState?
        private var timeoutWork: DispatchWorkItem?

        /// Returns false if cancellation already happened.
        func register(state: LoginStreamState, timeoutWork: DispatchWorkItem) -> Bool {
            lock.lock()
            defer { lock.unlock() }
            if cancelled { return false }
            self.state = state
            self.timeoutWork = timeoutWork
            return true
        }

        /// Marks the process as launched. Returns true if cancellation was requested in the meantime.
        func markLaunched() -> Bool {
            lock.lock()
            defer { lock.unlock() }
            launched = true
            return cancelled
        }

        func cancel() -> (LoginStreamState?, DispatchWorkItem?, Bool) {
            lock.lock()
            defer { lock.unlock() }
            cancelled = true
            return (state, timeoutWork, launched)
        }
    }

    /// Decodes as many complete UTF-8 characters as `pending + chunk` contains and keeps the (at most 3)
    /// trailing bytes of an incomplete multi-byte sequence in `pending` for the next call.
    /// With `flush == true` everything left is decoded (invalid bytes become U+FFFD).
    static func decodeUTF8Chunk(pending: inout Data, appending chunk: Data, flush: Bool) -> String {
        pending.append(chunk)
        guard !pending.isEmpty else { return "" }

        if flush {
            let text = String(decoding: pending, as: UTF8.self)
            pending.removeAll()
            return text
        }

        for held in 0...min(3, pending.count) {
            let end = pending.count - held
            if let text = String(data: pending.prefix(end), encoding: .utf8) {
                pending = Data(pending.suffix(held))
                return text
            }
        }

        // Invalid bytes in the middle of the stream: decode lossily so the stream keeps moving.
        let text = String(decoding: pending, as: UTF8.self)
        pending.removeAll()
        return text
    }

    /// Strips sentence / wrapper punctuation from the end of a URL found in prose, while keeping balanced
    /// brackets (`.../wiki_(page)`) and query strings intact.
    static func stripTrailingURLPunctuation(_ raw: String) -> String {
        let alwaysStripped: Set<Character> = [".", ",", ";", ":", "!", "?", "'", "\"", ">", "*"]
        let closers: [Character: Character] = [")": "(", "]": "[", "}": "{"]

        var url = raw
        while let last = url.last {
            if alwaysStripped.contains(last) {
                url.removeLast()
                continue
            }
            if let opener = closers[last] {
                let closeCount = url.filter { $0 == last }.count
                let openCount = url.filter { $0 == opener }.count
                if closeCount > openCount {
                    url.removeLast()
                    continue
                }
            }
            break
        }
        return url
    }

    /// Finds the Proton sign-in URL in the CLI output. A URL is only returned once it is known to be
    /// complete (followed by whitespace or a later line), so a half-received URL is never opened.
    static func extractProtonLoginURL(from text: String) -> String? {
        let lines = text.components(separatedBy: .newlines)
        for (index, line) in lines.enumerated() {
            guard let range = line.range(of: #"https://account\.proton\.me/\S+"#, options: .regularExpression) else {
                continue
            }
            let isComplete = index < lines.count - 1 || range.upperBound < line.endIndex
            guard isComplete else { continue }

            let candidate = stripTrailingURLPunctuation(String(line[range]))
            if candidate.count > "https://account.proton.me/".count {
                return candidate
            }
        }
        return nil
    }

    private static func sanitizeLoginFailure(_ output: String) -> String {
        let lines = output
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { line in
                guard !line.isEmpty else { return false }
                let lower = line.lowercased()
                if lower.contains("http://") || lower.contains("https://") || lower.contains("payload=") {
                    return false
                }
                if lower.hasPrefix("please open the following url")
                    || lower.hasPrefix("waiting for authentication")
                    || lower.hasPrefix("web authentication")
                {
                    return false
                }
                return true
            }
        return lines.joined(separator: " ")
    }
}
