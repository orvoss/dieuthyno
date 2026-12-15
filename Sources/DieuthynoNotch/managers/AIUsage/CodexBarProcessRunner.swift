//
//  CodexBarProcessRunner.swift
//  boringNotch
//
//  codexbar path cache and subprocess runner used by `AIUsageManager`.
//

import Foundation

// MARK: - codexbar Path Cache

/// Caches the resolved `codexbar` path so refreshes don't re-scan the filesystem. Keyed by the
/// custom path setting (changing it invalidates the cache); negative results expire quickly so a
/// fresh install is picked up.
final class CodexBarPathCache: @unchecked Sendable {
    private let lock = NSLock()
    private var cachedCustomPath: String?
    private var cachedResult: String?
    private var expires = Date.distantPast

    func resolve(customPath: String) -> String? {
        lock.lock()
        defer { lock.unlock() }
        if cachedCustomPath == customPath, expires > Date() {
            if let path = cachedResult {
                if FileManager.default.isExecutableFile(atPath: path) { return path }
            } else {
                return nil
            }
        }
        let resolved = AIUsageManager.resolveCLIPath(customPath: customPath)
        cachedCustomPath = customPath
        cachedResult = resolved
        expires = Date().addingTimeInterval(resolved == nil ? 30 : 300)
        return resolved
    }
}

// MARK: - codexbar Process Runner

/// Runs `codexbar` with: task-cancellation support, SIGTERM→SIGKILL escalation, a timeout, and
/// stdout/stderr drained via readability handlers. If a grandchild keeps a pipe open after the
/// child exits we stop waiting after a short grace period instead of hanging forever.
final class CodexBarProcessRunner: @unchecked Sendable {
    struct Output {
        var stdout = Data()
        var stderr = Data()
        var status: Int32 = 0
        var uncaughtSignal = false
        var timedOut = false
        var cancelled = false
    }

    enum Outcome {
        case launchFailed(String)
        case finished(Output)
    }

    private static let maxCaptureBytes = 8 * 1024 * 1024
    private static let killGrace: TimeInterval = 1.5
    private static let drainGrace: TimeInterval = 0.5

    private let executablePath: String
    private let arguments: [String]
    private let environment: [String: String]
    private let timeout: TimeInterval

    private let process = Process()
    private let stdoutPipe = Pipe()
    private let stderrPipe = Pipe()
    private let queue = DispatchQueue(label: "com.orvoss.dieuthyno.codexbar.runner", qos: .utility)

    private let lock = NSLock()
    private var continuation: CheckedContinuation<Outcome, Never>?
    private var stdoutData = Data()
    private var stderrData = Data()
    private var stdoutClosed = false
    private var stderrClosed = false
    private var processExited = false
    private var exitStatus: Int32 = 0
    private var exitedBySignal = false
    private var launched = false
    private var cancelRequested = false
    private var timedOut = false
    private var completed = false

    init(executablePath: String, arguments: [String], environment: [String: String], timeout: TimeInterval) {
        self.executablePath = executablePath
        self.arguments = arguments
        self.environment = environment
        self.timeout = timeout
    }

    func run() async -> Outcome {
        await withCheckedContinuation { (cont: CheckedContinuation<Outcome, Never>) in
            lock.lock()
            if cancelRequested {
                completed = true
                lock.unlock()
                var output = Output()
                output.cancelled = true
                cont.resume(returning: .finished(output))
                return
            }
            continuation = cont
            lock.unlock()
            launch()
        }
    }

    /// Safe to call from any thread, before, during or after `run()`.
    func cancel() {
        lock.lock()
        cancelRequested = true
        let shouldTerminate = launched && !completed
        lock.unlock()
        if shouldTerminate {
            terminateEscalating()
        }
    }

    // MARK: Private

    private func launch() {
        process.executableURL = URL(fileURLWithPath: executablePath)
        process.arguments = arguments
        process.environment = environment
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        stdoutPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            self?.handleReadable(handle, isStdout: true)
        }
        stderrPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            self?.handleReadable(handle, isStdout: false)
        }
        process.terminationHandler = { [weak self] proc in
            self?.handleTermination(proc)
        }

        do {
            try process.run()
        } catch {
            stdoutPipe.fileHandleForReading.readabilityHandler = nil
            stderrPipe.fileHandleForReading.readabilityHandler = nil
            process.terminationHandler = nil
            lock.lock()
            completed = true
            let cont = continuation
            continuation = nil
            lock.unlock()
            cont?.resume(returning: .launchFailed(error.localizedDescription))
            return
        }

        // Drop our copies of the write ends so EOF is delivered once the child (and any
        // grandchildren) close theirs.
        try? stdoutPipe.fileHandleForWriting.close()
        try? stderrPipe.fileHandleForWriting.close()

        lock.lock()
        launched = true
        let cancelNow = cancelRequested
        lock.unlock()

        queue.asyncAfter(deadline: .now() + timeout) { [weak self] in
            self?.handleTimeout()
        }
        if cancelNow {
            terminateEscalating()
        }
    }

    private func handleReadable(_ handle: FileHandle, isStdout: Bool) {
        let data = handle.availableData
        if data.isEmpty {
            handle.readabilityHandler = nil
            lock.lock()
            if isStdout { stdoutClosed = true } else { stderrClosed = true }
            lock.unlock()
            tryComplete(force: false)
            return
        }
        lock.lock()
        if isStdout {
            if stdoutData.count < Self.maxCaptureBytes { stdoutData.append(data) }
        } else {
            if stderrData.count < Self.maxCaptureBytes { stderrData.append(data) }
        }
        lock.unlock()
    }

    private func handleTermination(_ proc: Process) {
        lock.lock()
        processExited = true
        exitStatus = proc.terminationStatus
        exitedBySignal = proc.terminationReason == .uncaughtSignal
        lock.unlock()

        // Normally EOF on both pipes arrives right away. If a grandchild inherited them it never
        // will, so stop waiting after a short grace period.
        queue.asyncAfter(deadline: .now() + Self.drainGrace) { [weak self] in
            self?.tryComplete(force: true)
        }
        tryComplete(force: false)
    }

    private func handleTimeout() {
        lock.lock()
        let alreadyDone = completed
        if !alreadyDone { timedOut = true }
        lock.unlock()
        guard !alreadyDone else { return }
        terminateEscalating()
    }

    /// SIGTERM now, SIGKILL after a grace period if it is still alive.
    private func terminateEscalating() {
        guard process.isRunning else { return }
        let pid = process.processIdentifier
        process.terminate()
        queue.asyncAfter(deadline: .now() + Self.killGrace) { [weak self] in
            guard let self, self.process.isRunning else { return }
            kill(pid, SIGKILL)
        }
    }

    private func tryComplete(force: Bool) {
        lock.lock()
        guard !completed, processExited, force || (stdoutClosed && stderrClosed) else {
            lock.unlock()
            return
        }
        completed = true
        var output = Output()
        output.stdout = stdoutData
        output.stderr = stderrData
        output.status = exitStatus
        output.uncaughtSignal = exitedBySignal
        output.timedOut = timedOut
        output.cancelled = cancelRequested
        let cont = continuation
        continuation = nil
        lock.unlock()

        // Detach handlers; the Pipe (and its read handles) are released with the runner.
        stdoutPipe.fileHandleForReading.readabilityHandler = nil
        stderrPipe.fileHandleForReading.readabilityHandler = nil
        process.terminationHandler = nil
        cont?.resume(returning: .finished(output))
    }
}
