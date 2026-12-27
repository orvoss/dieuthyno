//
//  NowPlayingController.swift
//  boringNotch
//
//  Created by Alexander on 2025-03-29.
//

import AppKit
import Combine
import Defaults
import Foundation
import OSLog
import DieuthynoCore

enum NowPlayingMediaPriority {
    static let browserBundleIdentifiers: Set<String> = [
        "com.apple.Safari",
        "com.apple.SafariTechnologyPreview",
        "com.google.Chrome",
        "com.google.Chrome.canary",
        "com.google.Chrome.beta",
        "com.google.Chrome.dev",
        "org.chromium.Chromium",
        "com.brave.Browser",
        "com.brave.Browser.beta",
        "com.brave.Browser.nightly",
        "company.thebrowser.Browser", // Arc
        "company.thebrowser.dia",     // Dia
        "org.mozilla.firefox",
        "org.mozilla.firefoxdeveloperedition",
        "org.mozilla.nightly",
        "app.zen-browser.zen",        // Zen
        "com.microsoft.edgemac",
        "com.microsoft.edgemac.Beta",
        "com.microsoft.edgemac.Dev",
        "com.microsoft.edgemac.Canary",
        "com.operasoftware.Opera",
        "com.operasoftware.OperaGX",
        "com.vivaldi.Vivaldi",
        "com.kagi.kagimacOS",         // Orion
        "net.imput.helium",           // Helium
        "com.sigmaos.sigmaos.macos"   // SigmaOS
    ]

    static let dedicatedMusicAppBundleIdentifiers: [String] = [
        "com.spotify.client",
        "com.apple.Music"
    ]

    static func isBrowser(_ bundleIdentifier: String) -> Bool {
        if browserBundleIdentifiers.contains(bundleIdentifier) {
            return true
        }
        return bundleIdentifier.hasPrefix("com.apple.WebKit.")
    }

    static func isDedicatedMusicApp(_ bundleIdentifier: String) -> Bool {
        dedicatedMusicAppBundleIdentifiers.contains(bundleIdentifier)
    }
}

enum NowPlayingMetadataCleaner {
    private static let genericBrowserArtists: Set<String> = [
        "youtube",
        "youtube music",
        "youtube.com",
        "www.youtube.com",
        "music.youtube.com"
    ]

    private static let titleSuffixesToStrip: [String] = [
        " - YouTube Music",
        " - YouTube"
    ]

    private static let titleArtistSeparators: [String] = [
        " - ",
        " – ",
        " — "
    ]

    static func clean(_ state: PlaybackState) -> PlaybackState {
        guard NowPlayingMediaPriority.isBrowser(state.bundleIdentifier) else {
            return state
        }

        var cleaned = state
        var title = state.title.trimmingCharacters(in: .whitespacesAndNewlines)
        var artist = state.artist.trimmingCharacters(in: .whitespacesAndNewlines)

        // Strip leading unread tab notification badge like "(3) Song Title"
        if title.hasPrefix("("),
           let closeParen = title.firstIndex(of: ")"),
           closeParen > title.index(after: title.startIndex) {
            let inside = title[title.index(after: title.startIndex)..<closeParen]
            if inside.allSatisfy(\.isNumber) {
                let afterParen = title.index(after: closeParen)
                let remainder = title[afterParen...].trimmingCharacters(in: .whitespaces)
                if !remainder.isEmpty {
                    title = remainder
                }
            }
        }

        // Strip trailing " - YouTube" / " - YouTube Music"
        for suffix in titleSuffixesToStrip {
            if title.count > suffix.count,
               title.lowercased().hasSuffix(suffix.lowercased()) {
                title = String(title.dropLast(suffix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                break
            }
        }

        // Strip YouTube auto-generated " - Topic" channel suffix
        let topicSuffix = " - Topic"
        if artist.count > topicSuffix.count,
           artist.lowercased().hasSuffix(topicSuffix.lowercased()) {
            artist = String(artist.dropLast(topicSuffix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
        }

        // Clear generic site-name artist values
        if genericBrowserArtists.contains(artist.lowercased()) {
            artist = ""
        }

        // If artist is empty and title looks like "Artist - Song", split them cleanly
        if artist.isEmpty {
            for separator in titleArtistSeparators {
                if let range = title.range(of: separator) {
                    let parsedArtist = String(title[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
                    let parsedTitle = String(title[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !parsedArtist.isEmpty && !parsedTitle.isEmpty {
                        artist = parsedArtist
                        title = parsedTitle
                        break
                    }
                }
            }
        }

        cleaned.title = title
        cleaned.artist = artist
        return cleaned
    }
}

final class NowPlayingController: ObservableObject, MediaControllerProtocol {
    func updatePlaybackInfo() async {
        if let pinned = await MainActor.run(body: { self.pinnedController }) {
            await pinned.updatePlaybackInfo()
            return
        }
        await fetchFavoriteStateIfSupported()
    }

    // MARK: - Properties
    @Published private(set) var playbackState: PlaybackState = .init(
        bundleIdentifier: "com.apple.Music"
    )

    var playbackStatePublisher: AnyPublisher<PlaybackState, Never> {
        $playbackState.eraseToAnyPublisher()
    }

    var supportsVolumeControl: Bool {
        if let pinned = pinnedController {
            return pinned.supportsVolumeControl
        }
        let bundleID = playbackState.bundleIdentifier
        return bundleID == "com.apple.Music" || bundleID == "com.spotify.client"
    }

    var supportsFavorite: Bool {
        if let pinned = pinnedController {
            return pinned.supportsFavorite
        }
        let bundleID = playbackState.bundleIdentifier
        return bundleID == "com.apple.Music"
    }

    func setFavorite(_ favorite: Bool) async {
        if let pinned = await MainActor.run(body: { self.pinnedController }) {
            await pinned.setFavorite(favorite)
            return
        }
        let bundleID = playbackState.bundleIdentifier
        
        if bundleID == "com.apple.Music" {
            let runningApps = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.Music")
            if !runningApps.isEmpty {
                let script = """
                tell application "Music"
                    try
                        set favorited of current track to \(favorite ? "true" : "false")
                    end try
                end tell
                """
                try? await AppleScriptHelper.executeVoid(script)
            }
        }
        
        // Update the favorite state locally and fetch updated info
        try? await Task.sleep(for: .milliseconds(150))
        await updatePlaybackInfo()
    }

    private var lastMusicItem:
        (title: String, artist: String, album: String, duration: TimeInterval, artworkData: Data?)?

    /// Tracks the exact diff-merged state from MediaRemote independently of any pinned music app.
    private var rawMediaRemoteState = PlaybackState(bundleIdentifier: "")
    private var pinnedController: (any MediaControllerProtocol)?
    private var pinnedBundleIdentifier: String?
    private var pinnedPlaybackState: PlaybackState?
    private var pinnedCancellable: AnyCancellable?
    private var preferenceCancellable: AnyCancellable?
    private var workspaceTerminationObserver: NSObjectProtocol?

    // MARK: - Media Remote Functions
    private let mediaRemoteBundle: CFBundle
    private let MRMediaRemoteSendCommandFunction: @convention(c) (Int, AnyObject?) -> Void
    private let MRMediaRemoteSetElapsedTimeFunction: @convention(c) (Double) -> Void
    private let MRMediaRemoteSetShuffleModeFunction: @convention(c) (Int) -> Void
    private let MRMediaRemoteSetRepeatModeFunction: @convention(c) (Int) -> Void

    private var process: Process?
    private var pipeHandler: JSONLinesPipeHandler?
    private var streamTask: Task<Void, Never>?

    // MARK: - Initialization
    init?() {
        guard
            let bundle = CFBundleCreate(
                kCFAllocatorDefault,
                NSURL(fileURLWithPath: "/System/Library/PrivateFrameworks/MediaRemote.framework")),
            let MRMediaRemoteSendCommandPointer = CFBundleGetFunctionPointerForName(
                bundle, "MRMediaRemoteSendCommand" as CFString),
            let MRMediaRemoteSetElapsedTimePointer = CFBundleGetFunctionPointerForName(
                bundle, "MRMediaRemoteSetElapsedTime" as CFString),
            let MRMediaRemoteSetShuffleModePointer = CFBundleGetFunctionPointerForName(
                bundle, "MRMediaRemoteSetShuffleMode" as CFString),
            let MRMediaRemoteSetRepeatModePointer = CFBundleGetFunctionPointerForName(
                bundle, "MRMediaRemoteSetRepeatMode" as CFString)
            
        else { return nil }

        mediaRemoteBundle = bundle
        MRMediaRemoteSendCommandFunction = unsafeBitCast(
            MRMediaRemoteSendCommandPointer, to: (@convention(c) (Int, AnyObject?) -> Void).self)
        MRMediaRemoteSetElapsedTimeFunction = unsafeBitCast(
            MRMediaRemoteSetElapsedTimePointer, to: (@convention(c) (Double) -> Void).self)
        MRMediaRemoteSetShuffleModeFunction = unsafeBitCast(
            MRMediaRemoteSetShuffleModePointer, to: (@convention(c) (Int) -> Void).self)
        MRMediaRemoteSetRepeatModeFunction = unsafeBitCast(
            MRMediaRemoteSetRepeatModePointer, to: (@convention(c) (Int) -> Void).self)

        preferenceCancellable = Defaults.publisher(.prioritizeMusicAppsOverBrowsers)
            .dropFirst()
            .sink { [weak self] change in
                guard !change.newValue else { return }
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.unpinDedicatedController()
                    self.publishMediaRemoteState(self.rawMediaRemoteState)
                }
            }

        workspaceTerminationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  let terminatedBundleID = app.bundleIdentifier else { return }
            Task { @MainActor [weak self] in
                self?.handleAppTerminated(bundleIdentifier: terminatedBundleID)
            }
        }

        Task { await setupNowPlayingObserver() }
    }

    deinit {
        streamTask?.cancel()
        pinnedCancellable?.cancel()
        preferenceCancellable?.cancel()
        if let observer = workspaceTerminationObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
        pinnedController = nil

        let pipeHandler = self.pipeHandler
        let process = self.process
        self.process = nil
        self.pipeHandler = nil

        if let pipeHandler {
            Task { await pipeHandler.close() }
        }

        // Never block the deallocating thread (often the main thread): ask the
        // helper to terminate, then reap it on a background queue, escalating
        // to SIGKILL if it ignores SIGTERM.
        if let process, process.isRunning {
            process.terminate()
            DispatchQueue.global(qos: .utility).async {
                let deadline = Date().addingTimeInterval(2)
                while process.isRunning && Date() < deadline {
                    Thread.sleep(forTimeInterval: 0.05)
                }
                if process.isRunning {
                    kill(process.processIdentifier, SIGKILL)
                }
                process.waitUntilExit()
            }
        }
    }

    // MARK: - Protocol Implementation
    func play() async {
        if let pinned = await MainActor.run(body: { self.pinnedController }) {
            await pinned.play()
            return
        }
        MRMediaRemoteSendCommandFunction(0, nil)
    }

    func pause() async {
        if let pinned = await MainActor.run(body: { self.pinnedController }) {
            await pinned.pause()
            return
        }
        MRMediaRemoteSendCommandFunction(1, nil)
    }

    func togglePlay() async {
        if let pinned = await MainActor.run(body: { self.pinnedController }) {
            await pinned.togglePlay()
            return
        }
        MRMediaRemoteSendCommandFunction(2, nil)
    }

    func nextTrack() async {
        if let pinned = await MainActor.run(body: { self.pinnedController }) {
            await pinned.nextTrack()
            return
        }
        MRMediaRemoteSendCommandFunction(4, nil)
    }

    func previousTrack() async {
        if let pinned = await MainActor.run(body: { self.pinnedController }) {
            await pinned.previousTrack()
            return
        }
        MRMediaRemoteSendCommandFunction(5, nil)
    }

    func seek(to time: Double) async {
        if let pinned = await MainActor.run(body: { self.pinnedController }) {
            await pinned.seek(to: time)
            return
        }
        MRMediaRemoteSetElapsedTimeFunction(time)
    }

    func isActive() -> Bool {
        return true
    }
    
    func toggleShuffle() async {
        if let pinned = await MainActor.run(body: { self.pinnedController }) {
            await pinned.toggleShuffle()
            return
        }
        // MRMediaRemoteSendCommandFunction(6, nil)
        MRMediaRemoteSetShuffleModeFunction(playbackState.isShuffled ? 1 : 3)
        await MainActor.run {
            playbackState.isShuffled.toggle()
        }
    }
    
    func toggleRepeat() async {
        if let pinned = await MainActor.run(body: { self.pinnedController }) {
            await pinned.toggleRepeat()
            return
        }
        // MRMediaRemoteSendCommandFunction(7, nil)
        let newRepeatMode = await MainActor.run { () -> Int in
            let mode = (playbackState.repeatMode == .off) ? 3 : (playbackState.repeatMode.rawValue - 1)
            playbackState.repeatMode = RepeatMode(rawValue: mode) ?? .off
            return mode
        }
        MRMediaRemoteSetRepeatModeFunction(newRepeatMode)
    }
    
    func setVolume(_ level: Double) async {
        if let pinned = await MainActor.run(body: { self.pinnedController }) {
            await pinned.setVolume(level)
            return
        }
        // MediaRemote framework doesn't provide direct volume control for the active audio session
        // As a workaround, try to control the currently active music app directly
        let clampedLevel = max(0.0, min(1.0, level))
        let volumePercentage = Int(clampedLevel * 100)
        
        let bundleID = await MainActor.run { playbackState.bundleIdentifier }
        if !bundleID.isEmpty {
            if bundleID == "com.apple.Music" {
                let runningApps = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.Music")
                if !runningApps.isEmpty {
                    let script = "tell application \"Music\" to set sound volume to \(volumePercentage)"
                    try? await AppleScriptHelper.executeVoid(script)
                }
            } else if bundleID == "com.spotify.client" {
                let runningApps = NSRunningApplication.runningApplications(withBundleIdentifier: "com.spotify.client")
                if !runningApps.isEmpty {
                    let script = "tell application \"Spotify\" to set sound volume to \(volumePercentage)"
                    try? await AppleScriptHelper.executeVoid(script)
                }
            }
        }
        
        await MainActor.run {
            playbackState.volume = clampedLevel
            // MediaRemote reports no volume, so later updates must carry this value forward.
            rawMediaRemoteState.volume = clampedLevel
        }
    }
    
    // MARK: - Setup Methods
    private func setupNowPlayingObserver() async {
        let process = Process()
        guard
            let scriptURL = Bundle.main.url(forResource: "mediaremote-adapter", withExtension: "pl"),
            let frameworkPath = Bundle.main.privateFrameworksPath?.appending("/MediaRemoteAdapter.framework")
        else {
            assertionFailure("Could not find mediaremote-adapter.pl script or framework path")
            return
        }
        
        process.executableURL = URL(fileURLWithPath: "/usr/bin/perl")
        process.arguments = [scriptURL.path, frameworkPath, "stream"]
        
        let pipeHandler = JSONLinesPipeHandler()
        process.standardOutput = await pipeHandler.getPipe()
        
        self.process = process
        self.pipeHandler = pipeHandler

        do {
            try process.run()
            // The read loop must not hold `self`, or deinit (which ends the helper) never runs.
            streamTask = Task { [weak self] in
                await pipeHandler.readJSONLines(as: NowPlayingUpdate.self) { [weak self] update in
                    await self?.handleAdapterUpdate(update)
                }
            }
        } catch {
            assertionFailure("Failed to launch mediaremote-adapter.pl: \(error)")
        }
    }

    // MARK: - Update Methods
    private func handleAdapterUpdate(_ update: NowPlayingUpdate) async {
        let payload = update.payload
        let diff = update.diff ?? false

        let mergedMediaRemoteState: PlaybackState = await MainActor.run {
            let previous = self.rawMediaRemoteState
            var newState = PlaybackState(bundleIdentifier: previous.bundleIdentifier)

            newState.title = payload.title ?? (diff ? previous.title : "")
            newState.artist = payload.artist ?? (diff ? previous.artist : "")
            newState.album = payload.album ?? (diff ? previous.album : "")
            newState.duration = payload.duration ?? (diff ? previous.duration : 0)

            if let elapsedTime = payload.elapsedTime {
                newState.currentTime = elapsedTime
            } else if diff {
                if payload.playing == false {
                    let timeSinceLastUpdate = Date().timeIntervalSince(previous.lastUpdated)
                    newState.currentTime = previous.currentTime + (previous.playbackRate * timeSinceLastUpdate)
                } else {
                    newState.currentTime = previous.currentTime
                }
            } else {
                newState.currentTime = 0
            }

            if let shuffleMode = payload.shuffleMode {
                newState.isShuffled = shuffleMode != 1
            } else if !diff {
                newState.isShuffled = false
            } else {
                newState.isShuffled = previous.isShuffled
            }

            if let repeatModeValue = payload.repeatMode {
                newState.repeatMode = RepeatMode(rawValue: repeatModeValue) ?? .off
            } else if !diff {
                newState.repeatMode = .off
            } else {
                newState.repeatMode = previous.repeatMode
            }

            if let artworkDataString = payload.artworkData {
                // An explicit (possibly empty) artwork payload replaces the current artwork.
                let trimmed = artworkDataString.trimmingCharacters(in: .whitespacesAndNewlines)
                newState.artwork = trimmed.isEmpty ? nil : Data(base64Encoded: trimmed)
            } else if !diff {
                newState.artwork = nil
            } else {
                // Diff payload without artwork: keep the existing artwork unless the track itself changed.
                let trackChanged = newState.title != previous.title
                    || newState.artist != previous.artist
                    || newState.album != previous.album
                newState.artwork = trackChanged ? nil : previous.artwork
            }

            if let dateString = payload.timestamp,
               let date = ISO8601DateFormatter().date(from: dateString) {
                newState.lastUpdated = date
            } else if !diff {
                newState.lastUpdated = Date()
            } else {
                newState.lastUpdated = previous.lastUpdated
            }

            newState.playbackRate = payload.playbackRate ?? (diff ? previous.playbackRate : 1.0)
            newState.isPlaying = payload.playing ?? (diff ? previous.isPlaying : false)
            newState.bundleIdentifier = (
                payload.parentApplicationBundleIdentifier ??
                payload.bundleIdentifier ??
                (diff ? previous.bundleIdentifier : "")
            )
            newState.volume = payload.volume
                ?? (newState.bundleIdentifier == previous.bundleIdentifier ? previous.volume : 0.5)

            self.rawMediaRemoteState = newState
            return newState
        }

        // If prioritization is disabled, always follow MediaRemote directly.
        guard Defaults[.prioritizeMusicAppsOverBrowsers] else {
            await MainActor.run {
                self.unpinDedicatedController()
                self.publishMediaRemoteState(mergedMediaRemoteState)
            }
            return
        }

        // Non-browser app took MediaRemote focus (e.g. Spotify, Apple Music, VLC):
        // unpin any fallback controller and follow MediaRemote natively.
        guard NowPlayingMediaPriority.isBrowser(mergedMediaRemoteState.bundleIdentifier) else {
            await MainActor.run {
                self.unpinDedicatedController()
                self.publishMediaRemoteState(mergedMediaRemoteState)
            }
            return
        }

        // Incoming update is from a browser. Check whether a dedicated music app is playing
        // (e.g. Spotify playing while a Twitter/X video autoplays in Chrome/Safari).
        let (currentPinnedBundleID, pinnedIsPlaying, currentPublishedBundleID) = await MainActor.run {
            (self.pinnedBundleIdentifier, self.pinnedPlaybackState?.isPlaying ?? false, self.playbackState.bundleIdentifier)
        }

        if let pinnedBundleID = currentPinnedBundleID, isAppRunning(pinnedBundleID) {
            if pinnedIsPlaying {
                return
            }
            if await isDedicatedAppPlaying(pinnedBundleID) {
                return
            }
            // Pinned music app is paused and browser isn't playing either (e.g. Twitter video ended):
            // keep showing the paused music app rather than jumping to an idle browser video.
            if !mergedMediaRemoteState.isPlaying {
                return
            }
        }

        // Check dedicated music apps, preferring whichever one was most recently displayed.
        var candidates = NowPlayingMediaPriority.dedicatedMusicAppBundleIdentifiers
        if NowPlayingMediaPriority.isDedicatedMusicApp(currentPublishedBundleID),
           let idx = candidates.firstIndex(of: currentPublishedBundleID), idx != 0 {
            candidates.swapAt(0, idx)
        }

        for candidate in candidates {
            if await isDedicatedAppPlaying(candidate) {
                await MainActor.run {
                    self.pinDedicatedController(for: candidate)
                }
                return
            }
        }

        // No dedicated music app is playing — allow the browser (e.g. YouTube) to take over.
        await MainActor.run {
            self.unpinDedicatedController()
            self.publishMediaRemoteState(mergedMediaRemoteState)
        }
    }

    @MainActor
    private func publishMediaRemoteState(_ state: PlaybackState) {
        let next = NowPlayingMetadataCleaner.clean(state).carryingFavorite(from: playbackState)
        let trackChanged = !next.isSameTrack(as: playbackState)
        playbackState = next
        if trackChanged {
            Task { [weak self] in await self?.fetchFavoriteStateIfSupported() }
        }
    }

    // MARK: - Dedicated Music App Priority Helpers

    private func isAppRunning(_ bundleIdentifier: String) -> Bool {
        NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier)
            .contains { !$0.isTerminated }
    }

    private func isDedicatedAppPlaying(_ bundleIdentifier: String) async -> Bool {
        guard isAppRunning(bundleIdentifier) else { return false }

        let appName: String
        switch bundleIdentifier {
        case "com.spotify.client":
            appName = "Spotify"
        case "com.apple.Music":
            appName = "Music"
        default:
            return false
        }

        let script = """
        tell application "\(appName)"
            if it is running then
                try
                    return player state is playing
                on error
                    return false
                end try
            else
                return false
            end if
        end tell
        """

        guard let result = try? await AppleScriptHelper.execute(script) else {
            return false
        }
        return result.booleanValue
    }

    @MainActor
    private func pinDedicatedController(for bundleIdentifier: String) {
        if pinnedBundleIdentifier == bundleIdentifier, pinnedController != nil {
            return
        }

        unpinDedicatedController()

        let controller: (any MediaControllerProtocol)?
        switch bundleIdentifier {
        case "com.spotify.client":
            controller = SpotifyController()
        case "com.apple.Music":
            controller = AppleMusicController()
        default:
            controller = nil
        }

        guard let controller else { return }

        pinnedController = controller
        pinnedBundleIdentifier = bundleIdentifier

        // Drop the initial placeholder PlaybackState emitted before the first AppleScript fetch.
        pinnedCancellable = controller.playbackStatePublisher
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] incomingState in
                guard let self, self.pinnedBundleIdentifier == bundleIdentifier else { return }
                guard !incomingState.title.isEmpty, incomingState.title != "Not Playing" else { return }

                var merged = incomingState
                // Preserve existing artwork while SpotifyController fetches artwork asynchronously
                // for the same track, avoiding a flash to the app icon.
                if merged.artwork == nil,
                   merged.bundleIdentifier == self.playbackState.bundleIdentifier,
                   merged.title == self.playbackState.title,
                   merged.artist == self.playbackState.artist,
                   merged.album == self.playbackState.album {
                    merged.artwork = self.playbackState.artwork
                }

                self.pinnedPlaybackState = merged
                self.playbackState = merged
            }
    }

    @MainActor
    private func unpinDedicatedController() {
        pinnedCancellable?.cancel()
        pinnedCancellable = nil
        pinnedController = nil
        pinnedBundleIdentifier = nil
        pinnedPlaybackState = nil
    }

    @MainActor
    private func handleAppTerminated(bundleIdentifier: String) {
        guard pinnedBundleIdentifier == bundleIdentifier else { return }
        unpinDedicatedController()
        if rawMediaRemoteState.isPlaying {
            publishMediaRemoteState(rawMediaRemoteState)
        } else {
            var stopped = playbackState
            stopped.isPlaying = false
            playbackState = stopped
        }
    }
    
     @MainActor
     private func fetchFavoriteStateIfSupported() async {
         let track = playbackState
         let bundleID = track.bundleIdentifier
        
         if bundleID == "com.apple.Music" {
             let runningApps = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.Music")
             guard !runningApps.isEmpty else { return }
             
             let script = """
             tell application "Music"
                 try
                     return favorited of current track
                 on error
                     return false
                 end try
             end tell
             """
             if let result = try? await AppleScriptHelper.execute(script),
                playbackState.isSameTrack(as: track) {
                 var updated = self.playbackState
                 updated.isFavorite = result.booleanValue
                 self.playbackState = updated
             }
         }
     }
    
}

struct NowPlayingUpdate: Codable {
    let payload: NowPlayingPayload
    let diff: Bool?
}

struct NowPlayingPayload: Codable {
    let title: String?
    let artist: String?
    let album: String?
    let duration: Double?
    let elapsedTime: Double?
    let shuffleMode: Int?
    let repeatMode: Int?
    let artworkData: String?
    let timestamp: String?
    let playbackRate: Double?
    let playing: Bool?
    let parentApplicationBundleIdentifier: String?
    let bundleIdentifier: String?
    let volume: Double?
}

actor JSONLinesPipeHandler {
    private let pipe: Pipe
    private let fileHandle: FileHandle
    private var buffer = Data()
    private var pendingContinuation: CheckedContinuation<Data, Error>?
    private var isClosed = false

    init() {
        self.pipe = Pipe()
        self.fileHandle = pipe.fileHandleForReading
    }
    
    func getPipe() -> Pipe {
        return pipe
    }
    
    func readJSONLines<T: Decodable>(as type: T.Type, onLine: @escaping (T) async -> Void) async {
        do {
            try await self.processLines(as: type) { decodedObject in
                await onLine(decodedObject)
            }
        } catch {
            DieuthynoLog.notch.error("Error processing JSON stream: \(error.localizedDescription, privacy: .public)")
        }
    }
    
    private func processLines<T: Decodable>(as type: T.Type, onLine: @escaping (T) async -> Void) async throws {
        while true {
            let data = try await readData()
            guard !data.isEmpty else { break }

            // Accumulate raw bytes and split on the newline byte *before* decoding,
            // so multi-byte UTF-8 sequences split across pipe reads stay intact.
            buffer.append(data)

            while let newlineIndex = buffer.firstIndex(of: 0x0A) {
                let line = Data(buffer[buffer.startIndex..<newlineIndex])
                buffer.removeSubrange(buffer.startIndex...newlineIndex)

                if !line.isEmpty {
                    await processJSONLine(line, as: type, onLine: onLine)
                }
            }
        }
    }

    private func processJSONLine<T: Decodable>(_ lineData: Data, as type: T.Type, onLine: @escaping (T) async -> Void) async {
        do {
            let decodedObject = try JSONDecoder().decode(T.self, from: lineData)
            await onLine(decodedObject)
        } catch {
            // Ignore lines that can't be decoded
        }
    }

    private func readData() async throws -> Data {
        if isClosed { return Data() }
        return try await withCheckedThrowingContinuation { continuation in
            pendingContinuation = continuation

            fileHandle.readabilityHandler = { [weak self] handle in
                let data = handle.availableData
                handle.readabilityHandler = nil
                Task { await self?.resumePending(with: data) }
            }
        }
    }

    /// Resumes the outstanding read (if any) exactly once.
    private func resumePending(with data: Data) {
        guard let continuation = pendingContinuation else { return }
        pendingContinuation = nil
        continuation.resume(returning: data)
    }

    func close() async {
        guard !isClosed else { return }
        isClosed = true
        fileHandle.readabilityHandler = nil
        // Unblock any reader still waiting so its continuation is never leaked.
        resumePending(with: Data())
        do {
            try fileHandle.close()
            try pipe.fileHandleForWriting.close()
        } catch {
            DieuthynoLog.notch.error("Error closing pipe handler: \(error.localizedDescription, privacy: .public)")
        }
    }
}
