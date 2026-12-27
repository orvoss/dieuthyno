import AppKit
import CryptoKit
import Foundation
import Observation
import DieuthynoCore
import Security

@MainActor
@Observable
public final class AppUpdateManager {
    public nonisolated static let repository = "orvoss/dieuthyno"
    public nonisolated static let releaseTag = "latest"
    public nonisolated static let manifestBaseURL = "https://github.com/\(repository)/releases/download/\(releaseTag)/release.json"
    public nonisolated static let releasesPageURL = "https://github.com/\(repository)/releases/tag/\(releaseTag)"
    public nonisolated static let automaticCheckInterval: TimeInterval = 6 * 60 * 60
    public nonisolated static let automaticCheckTolerance: TimeInterval = 2 * 60 * 60
    private nonisolated static let backgroundActivityIdentifier = "com.orvoss.dieuthyno.update-check"

    public enum Status: Equatable, Sendable {
        case idle
        case checking
        case upToDate
        case updateAvailable
        case downloading(progress: Double)
        case installing
        case failed(String)
    }

    public private(set) var status: Status = .idle {
        didSet {
            if oldValue != status {
                onStateChanged?()
            }
        }
    }

    public private(set) var latestRelease: AppReleaseManifest?
    public private(set) var lastChecked: Date?
    public private(set) var isBannerVisible: Bool = false

    @ObservationIgnored
    public var onStateChanged: (() -> Void)?

    @ObservationIgnored
    private var updateScheduler: NSBackgroundActivityScheduler?
    @ObservationIgnored
    private var startupCheckTask: Task<Void, Never>?
    @ObservationIgnored
    private var autoDismissTask: Task<Void, Never>?
    @ObservationIgnored
    private var checkTask: Task<Void, Never>?
    @ObservationIgnored
    private var installTask: Task<Void, Never>?
    @ObservationIgnored
    private var activeDownloadTask: URLSessionDownloadTask?
    @ObservationIgnored
    private var dismissedUpdateSHA: String?
    @ObservationIgnored
    private var lastManifestETag: String?
    @ObservationIgnored
    private var lastManifestLastModified: String?

    public nonisolated static var currentArchitecture: String {
        #if arch(arm64)
        return "arm64"
        #elseif arch(x86_64)
        return "x86_64"
        #else
        return "unknown"
        #endif
    }

    public init() {}

    // MARK: - Installed Build Metadata

    public var installedBuild: InstalledBuildInfo {
        Self.parseInstalledBuild(
            infoDictionary: Bundle.main.infoDictionary,
            bundlePath: Bundle.main.bundlePath
        )
    }

    public nonisolated static func parseInstalledBuild(
        infoDictionary info: [String: Any]?,
        bundlePath: String
    ) -> InstalledBuildInfo {
        let shortVersion = (info?["CFBundleShortVersionString"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "0.1.0"
        let commit = (info?["DieuthynoBuildCommit"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let shortCommit = (info?["DieuthynoBuildShortCommit"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let buildDate = (info?["DieuthynoBuildDate"] as? String).flatMap { $0.isEmpty ? nil : $0 }

        var buildNumber: Int?
        if let num = info?["DieuthynoBuildNumber"] as? Int {
            buildNumber = num
        } else if let str = info?["DieuthynoBuildNumber"] as? String, let parsed = Int(str) {
            buildNumber = parsed
        } else if commit != nil, let str = info?["CFBundleVersion"] as? String, let parsed = Int(str) {
            buildNumber = parsed
        }

        let isLocalDev = bundlePath.contains("/DerivedData/")
            || bundlePath.contains("/.build/")
            || !bundlePath.hasSuffix(".app")

        return InstalledBuildInfo(
            shortVersion: shortVersion,
            commit: commit,
            shortCommit: shortCommit,
            buildNumber: buildNumber,
            buildDate: buildDate,
            isLocalDevelopmentBuild: isLocalDev
        )
    }

    public var installedBuildLabel: String {
        installedBuild.displayLabel
    }

    // MARK: - Computed State

    public var hasUpdate: Bool {
        guard let latestRelease else { return false }
        return UpdateComparison.hasUpdate(installed: installedBuild, latest: latestRelease)
    }

    public var isChecking: Bool {
        if case .checking = status { return true }
        return false
    }

    public var isDownloading: Bool {
        if case .downloading = status { return true }
        return false
    }

    public var isInstalling: Bool {
        if case .installing = status { return true }
        return false
    }

    public var isBusy: Bool {
        isDownloading || isInstalling
    }

    public var downloadProgress: Double {
        if case .downloading(let progress) = status { return progress }
        return 0
    }

    public var errorMessage: String? {
        if case .failed(let message) = status { return message }
        return nil
    }

    public var shouldShowMenuBarBanner: Bool {
        switch status {
        case .downloading, .installing:
            return true
        case .updateAvailable:
            return isBannerVisible
        case .checking, .upToDate, .failed:
            return isBannerVisible
        case .idle:
            return false
        }
    }

    // MARK: - Lifecycle

    public func start(autoCheckEnabled: Bool) {
        if autoCheckEnabled {
            startPeriodicChecks()
            startupCheckTask?.cancel()
            startupCheckTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(5))
                guard !Task.isCancelled else { return }
                guard !ProcessInfo.processInfo.isLowPowerModeEnabled else { return }
                self?.checkForUpdates(userInitiated: false)
            }
        }
    }

    public func setAutoCheckEnabled(_ enabled: Bool) {
        if enabled {
            startPeriodicChecks()
            if !ProcessInfo.processInfo.isLowPowerModeEnabled {
                checkForUpdates(userInitiated: false)
            }
        } else {
            stopPeriodicChecks()
        }
    }

    public func stop() {
        stopPeriodicChecks()
        autoDismissTask?.cancel()
        autoDismissTask = nil
        checkTask?.cancel()
        checkTask = nil
    }

    public func startPeriodicChecks() {
        updateScheduler?.invalidate()
        let scheduler = NSBackgroundActivityScheduler(identifier: Self.backgroundActivityIdentifier)
        scheduler.repeats = true
        scheduler.interval = Self.automaticCheckInterval
        scheduler.tolerance = Self.automaticCheckTolerance
        scheduler.qualityOfService = .utility
        scheduler.schedule { [weak self] completion in
            Task { @MainActor [weak self] in
                guard let self else {
                    completion(.finished)
                    return
                }
                if self.updateScheduler?.shouldDefer == true || ProcessInfo.processInfo.isLowPowerModeEnabled {
                    completion(.deferred)
                    return
                }
                if self.isBusy {
                    completion(.finished)
                    return
                }
                self.checkForUpdates(userInitiated: false)
                await self.checkTask?.value
                completion(.finished)
            }
        }
        updateScheduler = scheduler
    }

    public func stopPeriodicChecks() {
        startupCheckTask?.cancel()
        startupCheckTask = nil
        updateScheduler?.invalidate()
        updateScheduler = nil
    }

    // MARK: - User Actions

    public func checkForUpdates(userInitiated: Bool = false) {
        guard !isBusy else { return }
        checkTask?.cancel()
        autoDismissTask?.cancel()
        autoDismissTask = nil

        if userInitiated {
            dismissedUpdateSHA = nil
            isBannerVisible = true
        }
        status = .checking

        let cachedETag = latestRelease != nil ? lastManifestETag : nil
        let cachedLastModified = latestRelease != nil ? lastManifestLastModified : nil

        checkTask = Task { [weak self] in
            guard let self else { return }
            do {
                let result = try await Self.fetchManifest(
                    etag: cachedETag,
                    lastModified: cachedLastModified
                )
                guard !Task.isCancelled else { return }

                switch result {
                case .updated(let manifest, let etag, let lastModified):
                    self.latestRelease = manifest
                    self.lastManifestETag = etag
                    self.lastManifestLastModified = lastModified
                case .notModified:
                    break
                }
                self.lastChecked = Date()

                if self.hasUpdate, let manifest = self.latestRelease {
                    self.status = .updateAvailable
                    if userInitiated || self.dismissedUpdateSHA != manifest.sha {
                        self.isBannerVisible = true
                    }
                } else {
                    self.status = .upToDate
                    if userInitiated {
                        self.isBannerVisible = true
                        self.scheduleUpToDateAutoDismiss()
                    }
                }
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                if userInitiated {
                    self.status = .failed(error.localizedDescription)
                    self.isBannerVisible = true
                } else {
                    self.status = self.hasUpdate ? .updateAvailable : .idle
                }
            }
        }
    }

    private func scheduleUpToDateAutoDismiss() {
        autoDismissTask?.cancel()
        autoDismissTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled, let self else { return }
            if case .upToDate = self.status {
                self.isBannerVisible = false
            }
        }
    }

    public func dismissBanner() {
        autoDismissTask?.cancel()
        autoDismissTask = nil
        if case .updateAvailable = status {
            dismissedUpdateSHA = latestRelease?.sha
        }
        isBannerVisible = false
    }

    public func cancelUpdate() {
        activeDownloadTask?.cancel()
        activeDownloadTask = nil
        installTask?.cancel()
        installTask = nil
        status = hasUpdate ? .updateAvailable : .idle
    }

    public func openReleasePage() {
        let urlString = latestRelease?.releaseURL ?? Self.releasesPageURL
        if let url = URL(string: urlString) {
            NSWorkspace.shared.open(url)
        }
    }

    public func downloadAndInstallUpdate() {
        guard !isBusy, let manifest = latestRelease else { return }

        autoDismissTask?.cancel()
        autoDismissTask = nil
        isBannerVisible = true

        guard UpdateDownloadPolicy.isCompatibleArchitecture(
            manifestArch: manifest.arch,
            currentArch: Self.currentArchitecture
        ) else {
            let releaseArch = manifest.arch ?? "unknown"
            status = .failed("Latest release is built for \(releaseArch), which is incompatible with this Mac (\(Self.currentArchitecture)).")
            return
        }

        let targetAppPath = Bundle.main.bundlePath
        let parentDir = (targetAppPath as NSString).deletingLastPathComponent
        let isParentWritable = FileManager.default.isWritableFile(atPath: parentDir)
        if let locationError = UpdateDownloadPolicy.validateInstallTarget(
            appPath: targetAppPath,
            isParentWritable: isParentWritable
        ) {
            status = .failed(locationError)
            return
        }

        guard let downloadURL = UpdateDownloadPolicy.validatedDownloadURL(
            manifest.downloadURL,
            repository: Self.repository
        ) else {
            status = .failed("Update download URL is not a trusted GitHub release URL.")
            return
        }

        status = .downloading(progress: 0)

        installTask = Task { [weak self] in
            guard let self else { return }
            // Prefer staging alongside the target bundle so `mv` is same-volume atomic.
            let siblingStaging = URL(fileURLWithPath: parentDir, isDirectory: true)
                .appendingPathComponent(".dieuthyno-update-\(UUID().uuidString)", isDirectory: true)
            let stagingDir: URL
            var siblingStagingCreated = false
            do {
                try FileManager.default.createDirectory(at: siblingStaging, withIntermediateDirectories: true)
                siblingStagingCreated = true
            } catch {
                DieuthynoLog.updater.warning("Could not create sibling staging directory, falling back to temp directory: \(error.localizedDescription, privacy: .public)")
            }
            if siblingStagingCreated {
                stagingDir = siblingStaging
            } else {
                stagingDir = FileManager.default.temporaryDirectory
                    .appendingPathComponent("dieuthyno-update-\(UUID().uuidString)", isDirectory: true)
            }
            let zipURL = stagingDir.appendingPathComponent("dieuthyno.app.zip")
            let extractDir = stagingDir.appendingPathComponent("extracted", isDirectory: true)

            do {
                try FileManager.default.createDirectory(at: stagingDir, withIntermediateDirectories: true)
                try FileManager.default.createDirectory(at: extractDir, withIntermediateDirectories: true)

                // 1. Download with live progress
                try await self.downloadFile(from: downloadURL, to: zipURL)
                try Task.checkCancellation()

                // 2. Verify SHA-256 & extract off the main actor
                self.status = .installing
                let expectedBundleID = Bundle.main.bundleIdentifier
                let expectedSHA256 = manifest.sha256
                let expectedSize = manifest.sizeBytes

                let extractWork = Task.detached(priority: .userInitiated) { () throws -> URL in
                    if let expectedSize, expectedSize > 0 {
                        let attrs = try FileManager.default.attributesOfItem(atPath: zipURL.path)
                        let actualSize = (attrs[.size] as? NSNumber)?.int64Value ?? -1
                        guard actualSize == expectedSize else {
                            throw AppUpdateError.sizeMismatch(expected: expectedSize, actual: actualSize)
                        }
                    }

                    let actualHash = try Self.sha256Hex(of: zipURL)
                    guard actualHash.caseInsensitiveCompare(expectedSHA256) == .orderedSame else {
                        throw AppUpdateError.checksumMismatch
                    }

                    try Self.runProcess("/usr/bin/ditto", arguments: ["-x", "-k", zipURL.path, extractDir.path])

                    let contents = try FileManager.default.contentsOfDirectory(
                        at: extractDir,
                        includingPropertiesForKeys: [.isDirectoryKey],
                        options: [.skipsHiddenFiles]
                    )
                    guard let appURL = contents.first(where: { $0.pathExtension == "app" }) else {
                        throw AppUpdateError.missingAppBundle
                    }

                    guard let extractedBundle = Bundle(url: appURL),
                          let execURL = extractedBundle.executableURL,
                          FileManager.default.isExecutableFile(atPath: execURL.path)
                    else {
                        throw AppUpdateError.invalidAppBundle
                    }

                    if let expectedBundleID {
                        guard let extractedBundleID = extractedBundle.bundleIdentifier,
                              extractedBundleID == expectedBundleID
                        else {
                            throw AppUpdateError.bundleIdentifierMismatch(
                                expected: expectedBundleID,
                                actual: extractedBundle.bundleIdentifier ?? "<missing>"
                            )
                        }
                    }

                    // Reject tampered/unsigned bundles and bundles signed by a different identity
                    // than the running app before anything else touches the extracted app.
                    try Self.verifyCodeSignature(
                        of: appURL,
                        runningAppURL: URL(fileURLWithPath: targetAppPath)
                    )

                    // Best-effort clear quarantine attribute on extracted bundle.
                    do {
                        _ = try Self.runProcess("/usr/bin/xattr", arguments: ["-dr", "com.apple.quarantine", appURL.path])
                    } catch {
                        DieuthynoLog.updater.warning("Failed to clear quarantine attribute on extracted bundle: \(error.localizedDescription, privacy: .public)")
                    }
                    return appURL
                }

                let extractedAppURL = try await withTaskCancellationHandler {
                    try await extractWork.value
                } onCancel: {
                    extractWork.cancel()
                }

                try Task.checkCancellation()

                // Record that we just updated so the next launch can offer a helpful hint
                // if macOS TCC requires re-toggling Accessibility for an ad-hoc build.
                let previousMarker = self.installedBuild.commit ?? self.installedBuild.shortVersion
                UserDefaults.standard.set(previousMarker, forKey: AccessibilityPermissionManager.postUpdateMarkerKey)

                // 3. Spawn detached swap-and-relaunch helper, then terminate
                try Self.launchSwapHelper(
                    newAppPath: extractedAppURL.path,
                    targetAppPath: targetAppPath,
                    stagingDirPath: stagingDir.path
                )

                try? await Task.sleep(for: .milliseconds(150))
                NSApplication.shared.terminate(nil)
            } catch let error where error is CancellationError || Task.isCancelled {
                // A cancelled URLSession download surfaces as URLError.cancelled, not CancellationError.
                DieuthynoLog.updater.info("Update install cancelled")
                do {
                    try FileManager.default.removeItem(at: stagingDir)
                } catch {
                    DieuthynoLog.updater.warning("Failed to remove staging directory after cancellation: \(error.localizedDescription, privacy: .public)")
                }
                self.activeDownloadTask = nil
                self.status = self.hasUpdate ? .updateAvailable : .idle
            } catch {
                DieuthynoLog.updater.error("Update install failed: \(error.localizedDescription, privacy: .public)")
                do {
                    try FileManager.default.removeItem(at: stagingDir)
                } catch {
                    DieuthynoLog.updater.warning("Failed to remove staging directory after failure: \(error.localizedDescription, privacy: .public)")
                }
                self.activeDownloadTask = nil
                self.status = .failed(error.localizedDescription)
            }
        }
    }

    // MARK: - Networking & Install Helpers

    private enum ManifestFetchResult: Sendable {
        case updated(manifest: AppReleaseManifest, etag: String?, lastModified: String?)
        case notModified
    }

    private nonisolated static func fetchManifest(
        etag: String?,
        lastModified: String?
    ) async throws -> ManifestFetchResult {
        guard let url = URL(string: manifestBaseURL) else {
            throw AppUpdateError.invalidURL
        }

        var request = URLRequest(
            url: url,
            cachePolicy: .reloadIgnoringLocalCacheData,
            timeoutInterval: 15
        )
        request.setValue("dieuthyno-updater", forHTTPHeaderField: "User-Agent")
        if let etag {
            request.setValue(etag, forHTTPHeaderField: "If-None-Match")
        }
        if let lastModified {
            request.setValue(lastModified, forHTTPHeaderField: "If-Modified-Since")
        }

        let redirectDelegate = TrustedRedirectSessionDelegate(
            conditionalETag: etag,
            conditionalLastModified: lastModified
        )
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 30
        let session = URLSession(configuration: config, delegate: redirectDelegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }

        let (data, response): (Data, URLResponse)
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            if let redirectError = redirectDelegate.redirectError {
                throw redirectError
            }
            throw error
        }

        guard let http = response as? HTTPURLResponse else {
            throw AppUpdateError.networkError("Invalid server response.")
        }
        if http.statusCode == 304 {
            return .notModified
        }
        if http.statusCode == 404 {
            throw AppUpdateError.networkError("No published release found yet.")
        }
        guard (200...299).contains(http.statusCode) else {
            throw AppUpdateError.networkError("HTTP \(http.statusCode)")
        }

        let manifest = try JSONDecoder().decode(AppReleaseManifest.self, from: data)
        return .updated(
            manifest: manifest,
            etag: http.value(forHTTPHeaderField: "ETag"),
            lastModified: http.value(forHTTPHeaderField: "Last-Modified")
        )
    }

    private func downloadFile(from url: URL, to destinationURL: URL) async throws {
        let delegate = UpdateDownloadDelegate(destinationURL: destinationURL) { [weak self] progress in
            Task { @MainActor [weak self] in
                guard let self, self.isDownloading else { return }
                self.status = .downloading(progress: progress)
            }
        }

        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 300
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }

        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData)
        request.setValue("dieuthyno-updater", forHTTPHeaderField: "User-Agent")

        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                delegate.setContinuation(continuation)
                let task = session.downloadTask(with: request)
                Task { @MainActor [weak self] in
                    self?.activeDownloadTask = task
                }
                task.resume()
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.activeDownloadTask?.cancel()
                self?.activeDownloadTask = nil
            }
        }

        activeDownloadTask = nil
    }

    private nonisolated static func sha256Hex(of fileURL: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: fileURL)
        defer {
            do {
                try handle.close()
            } catch {
                DieuthynoLog.updater.debug("Failed to close file handle after hashing: \(error.localizedDescription, privacy: .public)")
            }
        }

        var hasher = SHA256()
        while true {
            let chunk = try handle.read(upToCount: 1024 * 1024)
            guard let chunk, !chunk.isEmpty else { break }
            hasher.update(data: chunk)
        }
        let digest = hasher.finalize()
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    @discardableResult
    private nonisolated static func runProcess(_ launchPath: String, arguments: [String]) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: launchPath)
        process.arguments = arguments

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        let stderrBuffer = LockedDataBuffer()
        let drainGroup = DispatchGroup()
        for (pipe, buffer) in [(stdoutPipe, nil), (stderrPipe, stderrBuffer)] as [(Pipe, LockedDataBuffer?)] {
            drainGroup.enter()
            pipe.fileHandleForReading.readabilityHandler = { handle in
                let data = handle.availableData
                if data.isEmpty {
                    handle.readabilityHandler = nil
                    drainGroup.leave()
                } else {
                    buffer?.append(data)
                }
            }
        }

        let exitSemaphore = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exitSemaphore.signal() }

        do {
            try process.run()
        } catch {
            stdoutPipe.fileHandleForReading.readabilityHandler = nil
            stderrPipe.fileHandleForReading.readabilityHandler = nil
            throw error
        }

        var wasCancelled = false
        while exitSemaphore.wait(timeout: .now() + .milliseconds(100)) == .timedOut {
            if Task.isCancelled, !wasCancelled {
                wasCancelled = true
                process.terminate()
            }
        }

        if drainGroup.wait(timeout: .now() + 2) == .timedOut {
            stdoutPipe.fileHandleForReading.readabilityHandler = nil
            stderrPipe.fileHandleForReading.readabilityHandler = nil
        }

        if wasCancelled || Task.isCancelled {
            throw CancellationError()
        }

        let stderrText = String(data: stderrBuffer.snapshot(), encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        guard process.terminationStatus == 0 else {
            throw AppUpdateError.processFailed(
                command: (launchPath as NSString).lastPathComponent,
                status: process.terminationStatus,
                stderr: stderrText
            )
        }
        return stderrText
    }

    /// Verifies the extracted bundle's code signature is intact and was produced by the same
    /// signing identity as the running app.
    ///
    /// - Running app has a Team ID: the candidate must carry the same Team ID.
    /// - Otherwise, running app has a signing certificate (e.g. a self-signed CI identity): the
    ///   candidate's leaf certificate must have the same SHA-256.
    /// - Otherwise (ad-hoc/unsigned local build): the signature-validity check alone applies.
    private nonisolated static func verifyCodeSignature(
        of extractedAppURL: URL,
        runningAppURL: URL = Bundle.main.bundleURL
    ) throws {
        var candidateRef: SecStaticCode?
        var status = SecStaticCodeCreateWithPath(extractedAppURL as CFURL, SecCSFlags(), &candidateRef)
        guard status == errSecSuccess, let candidateCode = candidateRef else {
            throw AppUpdateError.codeSignatureInvalid(
                "Could not read the update's code signature (\(securityErrorSummary(status)))."
            )
        }

        // Full validation, including bundle resources.
        status = SecStaticCodeCheckValidity(candidateCode, SecCSFlags(), nil)
        guard status == errSecSuccess else {
            throw AppUpdateError.codeSignatureInvalid(
                "The update's code signature is invalid or unsigned (\(securityErrorSummary(status)))."
            )
        }

        let selfStatic = try runningAppStaticCode(bundleURL: runningAppURL)
        let selfIdentity = try signingIdentity(of: selfStatic, allowUnsigned: true)
        let candidateIdentity = try signingIdentity(of: candidateCode)

        try validateSigningIdentity(running: selfIdentity, candidate: candidateIdentity)
    }

    /// Resolves the static code reference for the running app.
    ///
    /// Tries `SecCodeCopySelf` + `SecCodeCopyStaticCode` first, and falls back to inspecting
    /// `bundleURL` directly via `SecStaticCodeCreateWithPath`. On macOS, dynamic `SecCode` lookup
    /// can fail for self-signed or ad-hoc builds, when kernel CS state cannot be mapped back to
    /// disk, or after the app bundle has been moved while running.
    private nonisolated static func runningAppStaticCode(bundleURL: URL) throws -> SecStaticCode {
        var dynamicFailureStatus: OSStatus = errSecSuccess
        var selfRef: SecCode?
        let selfStatus = SecCodeCopySelf(SecCSFlags(), &selfRef)
        if selfStatus == errSecSuccess, let selfCode = selfRef {
            var selfStaticRef: SecStaticCode?
            let staticStatus = SecCodeCopyStaticCode(selfCode, SecCSFlags(), &selfStaticRef)
            if staticStatus == errSecSuccess, let selfStatic = selfStaticRef {
                return selfStatic
            }
            dynamicFailureStatus = staticStatus
        } else {
            dynamicFailureStatus = selfStatus
        }

        DieuthynoLog.updater.warning(
            "Dynamic running-app code signature lookup failed (\(dynamicFailureStatus)); falling back to bundle path \(bundleURL.path, privacy: .public)"
        )

        var pathStaticRef: SecStaticCode?
        let pathStatus = SecStaticCodeCreateWithPath(bundleURL as CFURL, SecCSFlags(), &pathStaticRef)
        guard pathStatus == errSecSuccess, let pathStatic = pathStaticRef else {
            throw AppUpdateError.codeSignatureInvalid(
                "Could not inspect the running app's code signature (dynamic: \(securityErrorSummary(dynamicFailureStatus)), path: \(securityErrorSummary(pathStatus)))."
            )
        }
        return pathStatic
    }

    internal nonisolated static func validateSigningIdentity(
        running: CodeSigningIdentity,
        candidate: CodeSigningIdentity
    ) throws {
        if let selfTeamID = running.teamID, !selfTeamID.isEmpty {
            guard candidate.teamID == selfTeamID else {
                throw AppUpdateError.codeSignatureInvalid(
                    "The update is signed by a different team (expected \(selfTeamID), got \(candidate.teamID ?? "none"))."
                )
            }
        } else if let selfLeafHash = running.leafCertificateSHA256 {
            guard candidate.leafCertificateSHA256 == selfLeafHash else {
                throw AppUpdateError.codeSignatureInvalid(
                    "The update is signed with a different certificate than the running app."
                )
            }
        }
        // Neither: ad-hoc or unsigned running app; SecStaticCodeCheckValidity above is the only check available.
    }

    private nonisolated static func signingIdentity(
        of code: SecStaticCode,
        allowUnsigned: Bool = false
    ) throws -> CodeSigningIdentity {
        var infoRef: CFDictionary?
        let status = SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &infoRef)
        if allowUnsigned, status == OSStatus(errSecCSUnsigned) {
            return CodeSigningIdentity(teamID: nil, leafCertificateSHA256: nil)
        }
        guard status == errSecSuccess, let info = infoRef as? [String: Any] else {
            throw AppUpdateError.codeSignatureInvalid(
                "Could not read signing information (\(securityErrorSummary(status)))."
            )
        }

        let teamID = info[kSecCodeInfoTeamIdentifier as String] as? String

        var leafHash: String?
        if let certificates = info[kSecCodeInfoCertificates as String] as? [SecCertificate],
           let leaf = certificates.first {
            let digest = SHA256.hash(data: SecCertificateCopyData(leaf) as Data)
            leafHash = digest.map { String(format: "%02x", $0) }.joined()
        }
        return CodeSigningIdentity(teamID: teamID, leafCertificateSHA256: leafHash)
    }

    internal nonisolated static func securityErrorSummary(_ status: OSStatus) -> String {
        if let message = SecCopyErrorMessageString(status, nil) as String?, !message.isEmpty {
            return "\(message) (\(status))"
        }
        return "\(status)"
    }

    private nonisolated static func launchSwapHelper(
        newAppPath: String,
        targetAppPath: String,
        stagingDirPath: String
    ) throws {
        let script = """
        #!/bin/sh
        PID="$1"
        NEW_APP="$2"
        TARGET_APP="$3"
        STAGING_DIR="$4"
        BACKUP_APP="${TARGET_APP}.backup-$$"

        i=0
        while kill -0 "$PID" 2>/dev/null && [ "$i" -lt 75 ]; do
          sleep 0.2
          i=$((i + 1))
        done

        # Never swap the bundle out from under a still-running app.
        if kill -0 "$PID" 2>/dev/null; then
          echo "apply_update: old process $PID still running after timeout; aborting update" >&2
          rm -rf "$STAGING_DIR"
          exit 2
        fi

        if [ -e "$TARGET_APP" ]; then
          if ! mv "$TARGET_APP" "$BACKUP_APP"; then
            echo "apply_update: could not move $TARGET_APP aside" >&2
            rm -rf "$STAGING_DIR"
            exit 1
          fi
        fi

        if mv "$NEW_APP" "$TARGET_APP"; then
          rm -rf "$BACKUP_APP"
        else
          echo "apply_update: could not move new app into place; restoring backup" >&2
          if [ -e "$BACKUP_APP" ]; then
            mv "$BACKUP_APP" "$TARGET_APP"
          fi
          rm -rf "$STAGING_DIR"
          exit 1
        fi

        /usr/bin/xattr -dr com.apple.quarantine "$TARGET_APP" 2>/dev/null || true
        /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$TARGET_APP" 2>/dev/null || true
        if [ -d "$TARGET_APP/Contents/PlugIns/DieuthynoFotMobWidget.appex" ]; then
          /usr/bin/pluginkit -a "$TARGET_APP/Contents/PlugIns/DieuthynoFotMobWidget.appex" 2>/dev/null || true
          /usr/bin/pluginkit -e use -i com.orvoss.dieuthyno.fotmob-widget 2>/dev/null || true
        fi
        /usr/bin/open -n "$TARGET_APP"
        rm -rf "$STAGING_DIR"
        """

        let scriptURL = URL(fileURLWithPath: stagingDirPath).appendingPathComponent("apply_update.sh")
        try script.write(to: scriptURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: scriptURL.path)

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = [
            scriptURL.path,
            String(ProcessInfo.processInfo.processIdentifier),
            newAppPath,
            targetAppPath,
            stagingDirPath
        ]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice

        let logURL = FileManager.default.temporaryDirectory.appendingPathComponent("dieuthyno-apply-update.log")
        if !FileManager.default.fileExists(atPath: logURL.path) {
            FileManager.default.createFile(atPath: logURL.path, contents: nil)
        }
        do {
            let logHandle = try FileHandle(forWritingTo: logURL)
            do {
                _ = try logHandle.seekToEnd()
            } catch {
                DieuthynoLog.updater.warning("Failed to seek swap helper log to end: \(error.localizedDescription, privacy: .public)")
            }
            process.standardError = logHandle
        } catch {
            DieuthynoLog.updater.warning("Failed to open swap helper log file, discarding helper stderr: \(error.localizedDescription, privacy: .public)")
            process.standardError = FileHandle.nullDevice
        }

        try process.run()
    }
}

private final class LockedDataBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()

    func append(_ chunk: Data) {
        lock.lock()
        data.append(chunk)
        lock.unlock()
    }

    func snapshot() -> Data {
        lock.lock()
        defer { lock.unlock() }
        return data
    }
}

internal struct CodeSigningIdentity: Equatable, Sendable {
    let teamID: String?
    let leafCertificateSHA256: String?
}

private enum AppUpdateError: LocalizedError {
    case invalidURL
    case networkError(String)
    case checksumMismatch
    case sizeMismatch(expected: Int64, actual: Int64)
    case untrustedRedirect(String)
    case missingAppBundle
    case invalidAppBundle
    case bundleIdentifierMismatch(expected: String, actual: String)
    case processFailed(command: String, status: Int32, stderr: String)
    case codeSignatureInvalid(String)

    var errorDescription: String? {
        switch self {
        case .invalidURL:
            return "Invalid update URL."
        case .networkError(let detail):
            return detail
        case .checksumMismatch:
            return "Downloaded update failed SHA-256 verification."
        case .sizeMismatch(let expected, let actual):
            return "Downloaded update size mismatch (expected \(expected) bytes, got \(actual))."
        case .untrustedRedirect(let host):
            return "Update download was redirected to an untrusted host (\(host))."
        case .missingAppBundle:
            return "Update archive did not contain an app bundle."
        case .invalidAppBundle:
            return "Extracted app bundle is missing its executable."
        case .bundleIdentifierMismatch(let expected, let actual):
            return "Bundle ID mismatch (expected \(expected), got \(actual))."
        case .processFailed(let command, let status, let stderr):
            return stderr.isEmpty ? "\(command) exited with status \(status)." : "\(command): \(stderr)"
        case .codeSignatureInvalid(let detail):
            return "Update code signature check failed: \(detail)"
        }
    }
}

private final class UpdateDownloadDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let destinationURL: URL
    private let onProgress: @Sendable (Double) -> Void
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, Error>?
    private var didMoveFile = false
    private var moveError: Error?
    private var lastReportedFraction: Double = -1
    private var lastReportedAt: Date = .distantPast
    private var _redirectError: Error?

    private var redirectError: Error? {
        get { lock.lock(); defer { lock.unlock() }; return _redirectError }
        set { lock.lock(); _redirectError = newValue; lock.unlock() }
    }

    init(destinationURL: URL, onProgress: @escaping @Sendable (Double) -> Void) {
        self.destinationURL = destinationURL
        self.onProgress = onProgress
    }

    func setContinuation(_ continuation: CheckedContinuation<Void, Error>) {
        lock.lock()
        self.continuation = continuation
        lock.unlock()
    }

    private func finish(with result: Result<Void, Error>) {
        lock.lock()
        let cont = continuation
        continuation = nil
        lock.unlock()

        switch result {
        case .success:
            cont?.resume()
        case .failure(let error):
            cont?.resume(throwing: error)
        }
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        guard totalBytesExpectedToWrite > 0 else { return }
        let fraction = min(1.0, max(0.0, Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)))
        let isComplete = totalBytesWritten >= totalBytesExpectedToWrite

        let now = Date()
        lock.lock()
        let shouldReport = isComplete
            || fraction - lastReportedFraction >= 0.01
            || now.timeIntervalSince(lastReportedAt) >= 0.1
        if shouldReport {
            lastReportedFraction = fraction
            lastReportedAt = now
        }
        lock.unlock()

        if shouldReport {
            onProgress(fraction)
        }
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        guard let url = request.url, UpdateDownloadPolicy.isTrustedRedirectTarget(url) else {
            redirectError = AppUpdateError.untrustedRedirect(request.url?.host ?? "unknown")
            completionHandler(nil)
            task.cancel()
            return
        }
        completionHandler(request)
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        do {
            if FileManager.default.fileExists(atPath: destinationURL.path) {
                try FileManager.default.removeItem(at: destinationURL)
            }
            try FileManager.default.moveItem(at: location, to: destinationURL)
            lock.lock()
            didMoveFile = true
            lock.unlock()
        } catch {
            lock.lock()
            moveError = error
            lock.unlock()
        }
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didCompleteWithError error: Error?
    ) {
        if let redirectError {
            finish(with: .failure(redirectError))
            return
        }

        if let error {
            finish(with: .failure(error))
            return
        }

        if let http = task.response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            finish(with: .failure(AppUpdateError.networkError("Download failed (HTTP \(http.statusCode)).")))
            return
        }

        lock.lock()
        let moved = didMoveFile
        let moveErr = moveError
        lock.unlock()

        if let moveErr {
            finish(with: .failure(moveErr))
        } else if moved {
            onProgress(1.0)
            finish(with: .success(()))
        } else {
            finish(with: .failure(AppUpdateError.networkError("Download did not produce a file.")))
        }
    }
}

private final class TrustedRedirectSessionDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var _redirectError: Error?
    private let conditionalETag: String?
    private let conditionalLastModified: String?

    init(conditionalETag: String? = nil, conditionalLastModified: String? = nil) {
        self.conditionalETag = conditionalETag
        self.conditionalLastModified = conditionalLastModified
    }

    var redirectError: Error? {
        get { lock.lock(); defer { lock.unlock() }; return _redirectError }
        set { lock.lock(); _redirectError = newValue; lock.unlock() }
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        guard let url = request.url, UpdateDownloadPolicy.isTrustedRedirectTarget(url) else {
            redirectError = AppUpdateError.untrustedRedirect(request.url?.host ?? "unknown")
            completionHandler(nil)
            task.cancel()
            return
        }
        var updatedRequest = request
        if let conditionalETag, updatedRequest.value(forHTTPHeaderField: "If-None-Match") == nil {
            updatedRequest.setValue(conditionalETag, forHTTPHeaderField: "If-None-Match")
        }
        if let conditionalLastModified, updatedRequest.value(forHTTPHeaderField: "If-Modified-Since") == nil {
            updatedRequest.setValue(conditionalLastModified, forHTTPHeaderField: "If-Modified-Since")
        }
        completionHandler(updatedRequest)
    }
}
