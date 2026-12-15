//
//  MediaKeyInterceptor.swift
//  boringNotch
//
//  Created by Alexander on 2025-11-23.

import Foundation
import AppKit
import ApplicationServices
import Defaults
import AVFoundation
import DieuthynoCore
import OSLog

private typealias NXKeyType = SystemMediaKeyEvent.KeyType

@MainActor
final class MediaKeyInterceptor {
    static let shared = MediaKeyInterceptor()

    private static let handlerID = "dieuthyno.notch.mediaKeyInterceptor"

    private var isRegistered = false
    private let step: Float = 1.0 / 16.0
    private var audioPlayer: AVAudioPlayer?

    private init() {}

    // MARK: - Accessibility (via XPC)

    func requestAccessibilityAuthorization() {
        XPCHelperClient.shared.requestAccessibilityAuthorization()
    }

    func ensureAccessibilityAuthorization(promptIfNeeded: Bool = false) async -> Bool {
        await XPCHelperClient.shared.ensureAccessibilityAuthorization(promptIfNeeded: promptIfNeeded)
    }

    // MARK: - Media Key Registration

    func start(promptIfNeeded: Bool = false) async {
        guard !isRegistered else { return }

        // Ensure HUD replacement is enabled
        guard Defaults[.hudReplacement] else {
            stop()
            return
        }

        // Check accessibility authorization
        let authorized = await XPCHelperClient.shared.isAccessibilityAuthorized()
        if !authorized {
            if promptIfNeeded {
                let granted = await ensureAccessibilityAuthorization(promptIfNeeded: true)
                guard granted else { return }
            } else {
                return
            }
        }

        // Re-check after the suspension points above: another caller may have registered, or
        // HUD replacement may have been switched off while we were waiting.
        guard !isRegistered, Defaults[.hudReplacement] else { return }

        let running = MediaKeyCoordinator.shared.registerHandler(
            id: Self.handlerID,
            priority: .notchHUD,
            prefersHIDTap: true
        ) { [weak self] event in
            self?.handle(event) ?? false
        }
        if running {
            isRegistered = true
        } else {
            // Leave nothing registered so a later start() (e.g. after permissions change) retries.
            MediaKeyCoordinator.shared.unregisterHandler(id: Self.handlerID)
            DieuthynoLog.notch.warning("[MediaKeyInterceptor] Media key event tap could not be started")
        }
    }

    func stop() {
        MediaKeyCoordinator.shared.unregisterHandler(id: Self.handlerID)
        isRegistered = false
    }

    // MARK: - Event Handling

    private func handle(_ event: SystemMediaKeyEvent) -> Bool {
        guard event.isKeyDown else { return false }

        let keyType = event.keyType
        let option = event.option
        let shift = event.shift
        let command = event.command

        // Handle option key action (without shift)
        if option && !shift {
            if handleOptionAction(for: keyType, command: command) {
                return true
            }
        }

        // Handle normal key press
        handleKeyPress(keyType: keyType, option: option, shift: shift, command: command)
        return true
    }

    private func handleOptionAction(for keyType: NXKeyType, command: Bool) -> Bool {
        let action = Defaults[.optionKeyAction]
        
        switch action {
        case .openSettings:
            openSystemSettings(for: keyType, command: command)
            return true
        case .showHUD:
            showHUD(for: keyType, command: command)
            return true
        case .none:
            return true
        }
    }
    
    private func prepareAudioPlayerIfNeeded() {
        guard audioPlayer == nil else { return }

        let defaultPath = "/System/Library/LoginPlugins/BezelServices.loginPlugin/Contents/Resources/volume.aiff"
        if FileManager.default.fileExists(atPath: defaultPath) {
            do {
                audioPlayer = try AVAudioPlayer(contentsOf: URL(fileURLWithPath: defaultPath))
                DieuthynoLog.notch.info("[MediaKeyInterceptor] Loaded default Bezel audio from: \(defaultPath, privacy: .private)")
            } catch {
                DieuthynoLog.notch.error("[MediaKeyInterceptor] Failed to init AVAudioPlayer with default path \(defaultPath, privacy: .private): \(error.localizedDescription, privacy: .public)")
            }
        } else {
            DieuthynoLog.notch.warning("[MediaKeyInterceptor] Default bezel audio not found at: \(defaultPath, privacy: .private)")
        }

        if let player = audioPlayer {
            player.volume = 1.0
            player.numberOfLoops = 0
            player.prepareToPlay()
        }
    }

    private func playFeedbackSound() {
        guard let feedback = UserDefaults.standard.persistentDomain(forName: "NSGlobalDomain")?["com.apple.sound.beep.feedback"] as? Int,
              feedback == 1 else { return }

        prepareAudioPlayerIfNeeded()
        guard let player = audioPlayer else {
            DieuthynoLog.notch.warning("[MediaKeyInterceptor] No audio player available to play feedback sound")
            return
        }
        if let url = player.url {
            DieuthynoLog.notch.debug("[MediaKeyInterceptor] Playing feedback sound from: \(url.path, privacy: .private)")
        } else {
            DieuthynoLog.notch.debug("[MediaKeyInterceptor] Playing feedback sound (no url available for AVAudioPlayer)")
        }
        if player.isPlaying {
            player.stop()
            player.currentTime = 0
        }
        player.play()
    }

    private func handleKeyPress(keyType: NXKeyType, option: Bool, shift: Bool, command: Bool) {
        let stepDivisor: Float = (option && shift) ? 4.0 : 1.0
        
        switch keyType {
        case .soundUp:
            Task { @MainActor in
                self.playFeedbackSound()
                VolumeManager.shared.increase(stepDivisor: stepDivisor)
            }
        case .soundDown:
            Task { @MainActor in
                self.playFeedbackSound()
                VolumeManager.shared.decrease(stepDivisor: stepDivisor)
            }
        case .mute:
            Task { @MainActor in
                VolumeManager.shared.toggleMuteAction()
            }
        case .brightnessUp, .keyboardBrightnessUp:
            let delta = step / stepDivisor
            adjustBrightness(delta: delta, keyboard: keyType == .keyboardBrightnessUp || command)
        case .brightnessDown, .keyboardBrightnessDown:
            let delta = -(step / stepDivisor)
            adjustBrightness(delta: delta, keyboard: keyType == .keyboardBrightnessDown || command)
        }
    }
    
    private func adjustBrightness(delta: Float, keyboard: Bool) {
        Task { @MainActor in
            if keyboard {
                KeyboardBacklightManager.shared.setRelative(delta: delta)
            } else {
                BrightnessManager.shared.setRelative(delta: delta)
            }
        }
    }
    
    private func showHUD(for keyType: NXKeyType, command: Bool) {
        Task { @MainActor in
            switch keyType {
            case .soundUp, .soundDown, .mute:
                let v = VolumeManager.shared.rawVolume
                BoringViewCoordinator.shared.toggleSneakPeek(status: true, type: .volume, value: CGFloat(v))
            case .brightnessUp, .brightnessDown:
                if command {
                    let v = KeyboardBacklightManager.shared.rawBrightness
                    BoringViewCoordinator.shared.toggleSneakPeek(status: true, type: .backlight, value: CGFloat(v))
                } else {
                    let v = BrightnessManager.shared.rawBrightness
                    BoringViewCoordinator.shared.toggleSneakPeek(status: true, type: .brightness, value: CGFloat(v))
                }
            case .keyboardBrightnessUp, .keyboardBrightnessDown:
                let v = KeyboardBacklightManager.shared.rawBrightness
                BoringViewCoordinator.shared.toggleSneakPeek(status: true, type: .backlight, value: CGFloat(v))
            }
        }
    }
    
    private func openSystemSettings(for keyType: NXKeyType, command: Bool) {
        let urlString: String
        
        switch keyType {
        case .soundUp, .soundDown, .mute:
            urlString = "x-apple.systempreferences:com.apple.preference.sound"
        case .brightnessUp, .brightnessDown:
            if command {
                urlString = "x-apple.systempreferences:com.apple.preference.keyboard"
            } else {
                urlString = "x-apple.systempreferences:com.apple.preference.displays"
            }
        case .keyboardBrightnessUp, .keyboardBrightnessDown:
            urlString = "x-apple.systempreferences:com.apple.preference.keyboard"
        }
        
        guard let url = URL(string: urlString) else { return }
        NSWorkspace.shared.open(url)
    }
}
