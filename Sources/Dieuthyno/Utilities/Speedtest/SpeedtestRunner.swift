import Foundation
import DieuthynoCore

/// Runs one speed test at a time: an optional latency probe followed by a streamed download.
///
/// The runner owns no network resources while idle. Every `URLSession` is created when a test
/// starts and invalidated as soon as it finishes or is cancelled.
@MainActor
final class SpeedtestRunner {
    struct Request: Sendable {
        let downloadURL: URL
        let latencyURL: URL?
        let latencyUsesHead: Bool
        let targetBytes: Int64
        let measureLatency: Bool
    }

    /// Longest the download stage may run; slow connections finish with what was measured by then.
    nonisolated static let maximumDownloadSeconds: Double = 20
    nonisolated static let requestTimeoutSeconds: Double = 25

    private var currentRunID: UUID?
    private nonisolated(unsafe) var runTask: Task<Void, Never>?
    private nonisolated(unsafe) var activeSession: URLSession?
    private nonisolated(unsafe) var activeDelegate: SpeedtestDownloadDelegate?

    deinit {
        runTask?.cancel()
        activeDelegate?.markUserCancelled()
        activeSession?.invalidateAndCancel()
    }

    var isRunning: Bool {
        currentRunID != nil
    }

    /// Starts a test, cancelling any run still in flight. `onPhase` receives
    /// `.measuringLatency`, repeated `.downloading`, then `.completed` or `.failed`,
    /// or `.idle` if the system cancelled the transfer. A user `cancel()` produces no callbacks.
    func start(
        request: Request,
        onLatencyMeasured: (@MainActor (Double?) -> Void)? = nil,
        onPhase: @escaping @MainActor (SpeedtestPhase) -> Void
    ) {
        cancel()
        let runID = UUID()
        currentRunID = runID
        runTask = Task { [weak self] in
            await self?.execute(
                request,
                runID: runID,
                onLatencyMeasured: onLatencyMeasured,
                onPhase: onPhase
            )
        }
    }

    /// Cancels the active run, if any, without emitting a phase.
    func cancel() {
        currentRunID = nil
        runTask?.cancel()
        runTask = nil
        activeDelegate?.markUserCancelled()
        activeDelegate = nil
        activeSession?.invalidateAndCancel()
        activeSession = nil
    }

    // MARK: - Run

    private func execute(
        _ request: Request,
        runID: UUID,
        onLatencyMeasured: (@MainActor (Double?) -> Void)?,
        onPhase: @escaping @MainActor (SpeedtestPhase) -> Void
    ) async {
        func isCurrent() -> Bool {
            currentRunID == runID && !Task.isCancelled
        }

        let (stream, continuation) = AsyncStream<SpeedtestDownloadDelegate.Event>.makeStream()
        let delegate = SpeedtestDownloadDelegate(
            targetBytes: request.targetBytes,
            maximumDuration: Self.maximumDownloadSeconds,
            continuation: continuation
        )
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        queue.qualityOfService = .userInitiated
        let session = URLSession(configuration: Self.makeConfiguration(), delegate: delegate, delegateQueue: queue)
        activeSession = session
        activeDelegate = delegate

        var latencyMilliseconds: Double?
        if request.measureLatency, let latencyURL = request.latencyURL {
            onPhase(.measuringLatency)
            latencyMilliseconds = await Self.measureLatency(
                using: session,
                url: latencyURL,
                usesHead: request.latencyUsesHead
            )
            guard isCurrent() else { return }
            onLatencyMeasured?(latencyMilliseconds)
        }

        onPhase(.downloading(progress: 0, currentBitsPerSecond: 0))

        var urlRequest = Self.makeURLRequest(url: request.downloadURL)
        urlRequest.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        let downloadTask = session.dataTask(with: urlRequest)
        delegate.beginDownload(
            task: downloadTask,
            at: ProcessInfo.processInfo.systemUptime
        )
        downloadTask.resume()

        // Periodic ticker enforces `maximumDownloadSeconds` even if the transfer stalls completely,
        // and emits stall-decay speed updates so live throughput does not freeze on a stale peak.
        let tickerTask = Task.detached(priority: .utility) {
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(250))
                if Task.isCancelled { break }
                let keepRunning = delegate.tick(at: ProcessInfo.processInfo.systemUptime)
                if !keepRunning { break }
            }
        }
        defer { tickerTask.cancel() }

        var outcome: SpeedtestDownloadDelegate.Outcome?
        for await event in stream {
            guard isCurrent() else { break }
            switch event {
            case .progress(let progress, let bitsPerSecond):
                onPhase(.downloading(progress: progress, currentBitsPerSecond: bitsPerSecond))
            case .finished(let finished):
                outcome = finished
            }
        }
        tickerTask.cancel()

        guard isCurrent() else { return }
        finishRun()

        switch outcome {
        case .completed(let summary):
            let result = SpeedtestResult(
                timestamp: Date(),
                downloadBitsPerSecond: summary.averageBitsPerSecond,
                peakBitsPerSecond: summary.peakBitsPerSecond,
                latencyMilliseconds: latencyMilliseconds,
                bytesTransferred: summary.bytes,
                durationSeconds: summary.durationSeconds
            )
            onPhase(.completed(result))
        case .failed(let message):
            onPhase(.failed(message))
        case .cancelled:
            // Cancelled outside our control (not by the user): return to idle without an error banner.
            onPhase(.idle)
        case nil:
            onPhase(.failed("The speed test ended unexpectedly."))
        }
    }

    /// Releases the session once a run has ended on its own.
    private func finishRun() {
        currentRunID = nil
        runTask = nil
        activeDelegate = nil
        activeSession?.invalidateAndCancel()
        activeSession = nil
    }

    // MARK: - Latency

    /// Round-trip time in milliseconds, or `nil` if it could not be measured.
    /// Uses the shared `URLSession` so the warmed DNS/TCP/TLS connection carries straight into
    /// the download stage. The first request warms the connection and is discarded; the fastest
    /// of the remaining HTTP 2xx probes is reported.
    private nonisolated static func measureLatency(
        using session: URLSession,
        url: URL,
        usesHead: Bool
    ) async -> Double? {
        var samples: [Double] = []
        for attempt in 0..<3 {
            if Task.isCancelled { return nil }
            var request = makeURLRequest(url: url, timeout: 5)
            request.httpMethod = usesHead ? "HEAD" : "GET"
            let start = ProcessInfo.processInfo.systemUptime
            do {
                let (_, response) = try await session.data(for: request)
                if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                    break
                }
            } catch {
                break
            }
            let elapsedMilliseconds = (ProcessInfo.processInfo.systemUptime - start) * 1_000
            if attempt > 0 {
                samples.append(elapsedMilliseconds)
            }
        }
        return samples.min()
    }

    // MARK: - Configuration

    private nonisolated static func makeConfiguration() -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        configuration.urlCache = nil
        configuration.waitsForConnectivity = false
        configuration.timeoutIntervalForRequest = requestTimeoutSeconds
        configuration.timeoutIntervalForResource = maximumDownloadSeconds + requestTimeoutSeconds
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        return configuration
    }

    private nonisolated static func makeURLRequest(url: URL, timeout: Double = requestTimeoutSeconds) -> URLRequest {
        var request = URLRequest(
            url: url,
            cachePolicy: .reloadIgnoringLocalAndRemoteCacheData,
            timeoutInterval: timeout
        )
        request.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
        return request
    }
}

// MARK: - Download delegate

struct SpeedtestDownloadSummary: Sendable {
    let bytes: Int64
    let durationSeconds: Double
    let averageBitsPerSecond: Double
    let peakBitsPerSecond: Double
}

/// Receives the streamed body on the session's serial delegate queue and turns it into
/// throttled progress events. All mutable state is guarded by `lock`.
final class SpeedtestDownloadDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    enum Outcome: Sendable {
        case completed(SpeedtestDownloadSummary)
        case failed(String)
        case cancelled
    }

    enum Event: Sendable {
        case progress(progress: Double, bitsPerSecond: Double)
        case finished(Outcome)
    }

    /// Progress is reported at most this often (about 8 times per second).
    private static let reportIntervalSeconds = 0.12
    /// Minimum silent gap before a periodic tick emits a stall-decay progress update.
    private static let stallTickIntervalSeconds = 0.25

    private struct State {
        var calculator = SpeedtestThroughputCalculator()
        var downloadTaskIdentifier: Int?
        weak var downloadTask: URLSessionDataTask?
        var totalBytes: Int64 = 0
        var effectiveTargetBytes: Int64
        var requestStartTime: Double
        var firstByteTime: Double?
        var lastReportTime: Double = 0
        var pendingFailure: String?
        var reachedLimit = false
        var userCancelled = false
        var finished = false
    }

    private let lock = NSLock()
    private var state: State
    private let maximumDuration: Double
    private let continuation: AsyncStream<Event>.Continuation

    init(
        targetBytes: Int64,
        maximumDuration: Double,
        continuation: AsyncStream<Event>.Continuation
    ) {
        self.state = State(
            effectiveTargetBytes: max(1, targetBytes),
            requestStartTime: ProcessInfo.processInfo.systemUptime
        )
        self.maximumDuration = maximumDuration
        self.continuation = continuation
        super.init()
    }

    /// Records which task carries the streamed download and resets the download start clock
    /// so latency probe duration is not counted against the download timeout.
    func beginDownload(task: URLSessionDataTask, at now: Double) {
        lock.lock()
        state.downloadTaskIdentifier = task.taskIdentifier
        state.downloadTask = task
        state.requestStartTime = now
        lock.unlock()
    }

    /// Periodic watchdog tick: enforces `maximumDuration` on stalled transfers and emits
    /// stall-decay progress events when chunks stop arriving. Returns `false` once finished.
    func tick(at now: Double) -> Bool {
        var event: Event?
        var taskToCancel: URLSessionDataTask?
        var keepRunning = true

        lock.lock()
        if state.finished || state.reachedLimit {
            keepRunning = false
        } else if let firstByteTime = state.firstByteTime {
            if now - firstByteTime >= maximumDuration {
                state.reachedLimit = true
                state.calculator.record(bytesReceived: state.totalBytes, at: now)
                taskToCancel = state.downloadTask
                keepRunning = false
            } else if now - state.lastReportTime >= Self.stallTickIntervalSeconds {
                state.lastReportTime = now
                state.calculator.record(bytesReceived: state.totalBytes, at: now)
                event = .progress(
                    progress: state.calculator.progress(targetBytes: state.effectiveTargetBytes),
                    bitsPerSecond: state.calculator.currentBitsPerSecond
                )
            }
        } else if now - state.requestStartTime >= SpeedtestRunner.requestTimeoutSeconds {
            state.pendingFailure = "The speed test timed out."
            taskToCancel = state.downloadTask
            keepRunning = false
        }
        lock.unlock()

        if let event {
            continuation.yield(event)
        }
        taskToCancel?.cancel()
        return keepRunning
    }

    /// Called from the main actor when the user cancels. Ends the stream without an outcome.
    func markUserCancelled() {
        lock.lock()
        state.userCancelled = true
        state.finished = true
        lock.unlock()
        continuation.finish()
    }

    // MARK: URLSessionDataDelegate

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        var disposition = URLSession.ResponseDisposition.allow
        lock.lock()
        let matchesDownload = state.downloadTaskIdentifier == dataTask.taskIdentifier
        if matchesDownload {
            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                state.pendingFailure = "The test server responded with HTTP \(http.statusCode)."
                disposition = .cancel
            } else if response.expectedContentLength > 0 {
                state.effectiveTargetBytes = max(1, min(state.effectiveTargetBytes, response.expectedContentLength))
            }
        }
        lock.unlock()
        completionHandler(disposition)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let now = ProcessInfo.processInfo.systemUptime
        var event: Event?
        var shouldStop = false

        lock.lock()
        let matchesDownload = state.downloadTaskIdentifier == dataTask.taskIdentifier
        if matchesDownload && !state.finished && !state.reachedLimit {
            state.totalBytes += Int64(data.count)

            if state.firstByteTime == nil {
                // The first chunk is the baseline: connection setup is excluded from the measurement.
                state.firstByteTime = now
                state.lastReportTime = now
                state.calculator.record(bytesReceived: state.totalBytes, at: now)
            } else if let firstByteTime = state.firstByteTime {
                let reachedTarget = state.totalBytes >= state.effectiveTargetBytes
                let reachedTimeLimit = now - firstByteTime >= maximumDuration

                if reachedTarget || reachedTimeLimit {
                    state.reachedLimit = true
                    shouldStop = true
                    state.calculator.record(bytesReceived: state.totalBytes, at: now)
                } else if now - state.lastReportTime >= Self.reportIntervalSeconds {
                    state.lastReportTime = now
                    state.calculator.record(bytesReceived: state.totalBytes, at: now)
                    event = .progress(
                        progress: state.calculator.progress(targetBytes: state.effectiveTargetBytes),
                        bitsPerSecond: state.calculator.currentBitsPerSecond
                    )
                }
            }
        }
        lock.unlock()

        if let event {
            continuation.yield(event)
        }
        if shouldStop {
            dataTask.cancel()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let now = ProcessInfo.processInfo.systemUptime
        let outcome: Outcome?

        lock.lock()
        let matchesDownload = state.downloadTaskIdentifier == task.taskIdentifier
        if !matchesDownload || state.finished {
            outcome = nil
        } else {
            state.finished = true
            if let failure = state.pendingFailure {
                outcome = .failed(failure)
            } else if state.userCancelled {
                outcome = .cancelled
            } else if state.reachedLimit {
                outcome = .completed(makeSummary(now: now))
            } else if let error {
                if (error as? URLError)?.code == .cancelled {
                    outcome = .cancelled
                } else {
                    outcome = .failed(Self.message(for: error))
                }
            } else if state.totalBytes > 0 {
                if state.firstByteTime != nil {
                    state.calculator.record(bytesReceived: state.totalBytes, at: now)
                }
                outcome = .completed(makeSummary(now: now))
            } else {
                outcome = .failed("The test server sent no data.")
            }
        }
        lock.unlock()

        if let outcome {
            continuation.yield(.finished(outcome))
        }
        continuation.finish()
    }

    func urlSession(_ session: URLSession, didBecomeInvalidWithError error: Error?) {
        continuation.finish()
    }

    // MARK: Private

    /// Must be called with `lock` held.
    private func makeSummary(now: Double) -> SpeedtestDownloadSummary {
        let calculator = state.calculator
        var average = calculator.averageBitsPerSecond
        var duration = calculator.elapsedSeconds
        let reportedBytes: Int64
        if average <= 0 {
            // Everything arrived in one burst: fall back to the whole request time and total bytes.
            duration = max(0.001, now - state.requestStartTime)
            reportedBytes = state.totalBytes
            average = Double(reportedBytes) * 8 / duration
        } else {
            // Align reported bytes with the measured post-baseline window so bytes * 8 / duration == average.
            reportedBytes = calculator.measuredBytes
        }
        return SpeedtestDownloadSummary(
            bytes: reportedBytes,
            durationSeconds: duration,
            averageBitsPerSecond: average,
            peakBitsPerSecond: max(calculator.peakBitsPerSecond, average)
        )
    }

    private static func message(for error: Error) -> String {
        guard let urlError = error as? URLError else {
            return error.localizedDescription
        }
        switch urlError.code {
        case .notConnectedToInternet, .dataNotAllowed, .internationalRoamingOff:
            return "No internet connection."
        case .timedOut:
            return "The speed test timed out."
        case .networkConnectionLost:
            return "The connection dropped during the test."
        case .cannotFindHost, .dnsLookupFailed:
            return "Couldn't find the test server."
        case .cannotConnectToHost:
            return "Couldn't connect to the test server."
        case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate,
             .serverCertificateHasUnknownRoot, .serverCertificateNotYetValid:
            return "Couldn't establish a secure connection to the test server."
        case .appTransportSecurityRequiresSecureConnection:
            return "The custom test URL must use HTTPS."
        default:
            return urlError.localizedDescription
        }
    }
}
