import AppKit
import CoreFoundation
import CoreWLAN
import Darwin
import Foundation
import DieuthynoCore

/// Platform bridge for reading/writing macOS AirDrop discoverability (`com.apple.sharingd`),
/// inspecting prerequisite radios (Wi-Fi / Bluetooth), opening AirDrop, and dispatching
/// native `NSSharingService(named: .sendViaAirDrop)` transfers.
@MainActor
final class AirDropBridge: NSObject, NSSharingServiceDelegate {
    private nonisolated static let sharingdDomain = "com.apple.sharingd"
    private nonisolated static let discoverableModeKey = "DiscoverableMode"
    private nonisolated static let networkBrowserDomain = "com.apple.NetworkBrowser"
    private nonisolated static let disableAirDropKey = "DisableAirDrop"
    private static let airDropAppPath = "/System/Library/CoreServices/Finder.app/Contents/Applications/AirDrop.app"
    private static let airDropSettingsURL = URL(string: "x-apple.systempreferences:com.apple.AirDrop-Handoff-Settings.extension")!
    private static let sharingServiceFallbackTimeout: Duration = .seconds(180)

    private typealias GetBTControllerPowerStateFunc = @convention(c) () -> Int32

    private final class ActiveShareContext {
        let service: NSSharingService
        let onFinish: (@MainActor @Sendable (Bool, String?) -> Void)?
        var timeoutTask: Task<Void, Never>?

        init(service: NSSharingService, onFinish: (@MainActor @Sendable (Bool, String?) -> Void)?) {
            self.service = service
            self.onFinish = onFinish
        }
    }

    private var activeShares: [ObjectIdentifier: ActiveShareContext] = [:]

    // MARK: - Reading State

    func readStatus(existingRevertDeadline: Date?) -> AirDropStatusSnapshot {
        let mode = Self.readDiscoverableMode()
        let isRestricted = Self.isAirDropRestrictedByPolicy()
        let wifiOn = Self.readWiFiPowerState()
        let bluetoothOn = Self.readBluetoothPowerState()

        return AirDropStatusSnapshot(
            mode: mode,
            isRestrictedByPolicy: isRestricted,
            isWiFiPoweredOn: wifiOn,
            isBluetoothPoweredOn: bluetoothOn,
            everyoneRevertDeadline: mode == .everyone ? existingRevertDeadline : nil,
            lastUpdatedAt: Date()
        )
    }

    nonisolated static func readDiscoverableMode() -> AirDropDiscoverableMode {
        CFPreferencesAppSynchronize(sharingdDomain as CFString)
        let raw = CFPreferencesCopyAppValue(
            discoverableModeKey as CFString,
            sharingdDomain as CFString
        ) as? String
        return AirDropDiscoverableMode.resolve(defaultsValue: raw)
    }

    nonisolated static func isAirDropRestrictedByPolicy() -> Bool {
        CFPreferencesAppSynchronize(networkBrowserDomain as CFString)
        guard let raw = CFPreferencesCopyAppValue(
            disableAirDropKey as CFString,
            networkBrowserDomain as CFString
        ) else {
            return false
        }
        if let boolVal = raw as? Bool {
            return boolVal
        }
        if let numberVal = raw as? NSNumber {
            return numberVal.boolValue
        }
        return false
    }

    nonisolated static func readWiFiPowerState() -> Bool? {
        guard let interface = CWWiFiClient.shared().interface() else {
            return nil
        }
        return interface.powerOn()
    }

    /// Reads Bluetooth controller power state via `IOBluetoothPreferenceGetControllerPowerState`
    /// without triggering a TCC Bluetooth prompt.
    nonisolated static func readBluetoothPowerState() -> Bool? {
        let frameworkPath = "/System/Library/Frameworks/IOBluetooth.framework/Versions/Current/IOBluetooth"
        guard let handle = dlopen(frameworkPath, RTLD_LAZY) else { return nil }
        defer { dlclose(handle) }
        guard let sym = dlsym(handle, "IOBluetoothPreferenceGetControllerPowerState") else { return nil }
        let fn = unsafeBitCast(sym, to: GetBTControllerPowerStateFunc.self)
        let state = fn()
        return state != 0
    }

    // MARK: - Writing Discoverable Mode

    func setDiscoverableMode(_ mode: AirDropDiscoverableMode) async -> Bool {
        let value = mode.defaultsValue
        return await Task.detached(priority: .userInitiated) {
            CFPreferencesSetAppValue(
                Self.discoverableModeKey as CFString,
                value as CFPropertyList,
                Self.sharingdDomain as CFString
            )
            CFPreferencesAppSynchronize(Self.sharingdDomain as CFString)

            let wrote = Self.runProcessSync(
                executablePath: "/usr/bin/defaults",
                arguments: ["write", Self.sharingdDomain, Self.discoverableModeKey, "-string", value],
                timeoutSeconds: 6.0
            )
            CFPreferencesAppSynchronize(Self.sharingdDomain as CFString)

            // Restart sharingd so macOS Control Center, Finder, and nearby devices reflect the new mode immediately.
            _ = Self.runProcessSync(
                executablePath: "/usr/bin/killall",
                arguments: ["sharingd"],
                timeoutSeconds: 4.0
            )

            return wrote
        }.value
    }

    // MARK: - Clipboard & Sharing

    func inspectClipboardKind() -> AirDropClipboardKind {
        let pasteboard = NSPasteboard.general
        let fileURLs = (pasteboard.readObjects(
            forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]
        ) as? [URL] ?? []).filter { FileManager.default.fileExists(atPath: $0.path) }

        let fileNames = fileURLs.map(\.lastPathComponent)
        let hasImage = fileNames.isEmpty && (pasteboard.canReadObject(forClasses: [NSImage.self], options: nil))
        let plainText = (fileNames.isEmpty && !hasImage) ? pasteboard.string(forType: .string) : nil

        return AirDropStateMachine.classifyClipboard(
            fileNames: fileNames,
            hasImage: hasImage,
            plainText: plainText
        )
    }

    func clipboardShareItems() -> [Any] {
        let pasteboard = NSPasteboard.general
        let fileURLs = (pasteboard.readObjects(
            forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]
        ) as? [URL] ?? []).filter { FileManager.default.fileExists(atPath: $0.path) }

        if !fileURLs.isEmpty {
            return fileURLs
        }

        if let images = pasteboard.readObjects(forClasses: [NSImage.self], options: nil) as? [NSImage],
           let first = images.first
        {
            return [first]
        }

        if let text = pasteboard.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines),
           !text.isEmpty
        {
            if let url = AirDropStateMachine.parseShareableWebURL(from: text) {
                return [url]
            }
            return [text]
        }

        return []
    }

    @discardableResult
    func sendViaAirDrop(
        items: [Any],
        onFinish: (@MainActor @Sendable (Bool, String?) -> Void)? = nil
    ) -> Bool {
        guard !items.isEmpty else {
            onFinish?(false, "Nothing to share via AirDrop")
            return false
        }
        guard let service = NSSharingService(named: .sendViaAirDrop),
              service.canPerform(withItems: items)
        else {
            onFinish?(false, "AirDrop sharing service unavailable for these items")
            return false
        }

        service.delegate = self
        let key = ObjectIdentifier(service)
        let context = ActiveShareContext(service: service, onFinish: onFinish)
        context.timeoutTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: Self.sharingServiceFallbackTimeout)
            guard !Task.isCancelled else { return }
            // No callback means the outcome is unknown, so report neither success nor failure.
            self?.completeShare(forKey: key, succeeded: false, errorMessage: nil)
        }
        activeShares[key] = context

        NSApp.activate(ignoringOtherApps: true)
        service.perform(withItems: items)
        return true
    }

    @discardableResult
    func openFinderAirDropWindow() -> Bool {
        let fileManager = FileManager.default
        if fileManager.fileExists(atPath: Self.airDropAppPath) {
            let appURL = URL(fileURLWithPath: Self.airDropAppPath)
            let config = NSWorkspace.OpenConfiguration()
            config.activates = true
            NSWorkspace.shared.openApplication(at: appURL, configuration: config, completionHandler: nil)
            return true
        }
        return false
    }

    func openAirDropSettings() {
        NSWorkspace.shared.open(Self.airDropSettingsURL)
    }

    // MARK: - NSSharingServiceDelegate

    func sharingService(_ sharingService: NSSharingService, didShareItems items: [Any]) {
        completeShare(forKey: ObjectIdentifier(sharingService), succeeded: true, errorMessage: nil)
    }

    func sharingService(_ sharingService: NSSharingService, didFailToShareItems items: [Any], error: Error) {
        let nsError = error as NSError
        // NSUserCancelledError (3072) is a normal user dismissal, not an error.
        if nsError.domain == NSCocoaErrorDomain && nsError.code == NSUserCancelledError {
            completeShare(forKey: ObjectIdentifier(sharingService), succeeded: false, errorMessage: nil)
        } else {
            completeShare(
                forKey: ObjectIdentifier(sharingService),
                succeeded: false,
                errorMessage: error.localizedDescription
            )
        }
    }

    private func completeShare(forKey key: ObjectIdentifier, succeeded: Bool, errorMessage: String?) {
        guard let context = activeShares.removeValue(forKey: key) else { return }
        context.timeoutTask?.cancel()
        context.service.delegate = nil
        context.onFinish?(succeeded, errorMessage)
    }

    // MARK: - Subprocess Helper

    private nonisolated static func runProcessSync(
        executablePath: String,
        arguments: [String],
        timeoutSeconds: TimeInterval
    ) -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executablePath)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice

        let exitSemaphore = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in
            exitSemaphore.signal()
        }

        do {
            try process.run()
        } catch {
            process.terminationHandler = nil
            return false
        }

        let waitResult = exitSemaphore.wait(timeout: .now() + max(0.5, timeoutSeconds))
        if waitResult == .timedOut {
            if process.isRunning {
                process.terminate()
                _ = exitSemaphore.wait(timeout: .now() + 1.0)
            }
            return false
        }

        return process.terminationReason == .exit && process.terminationStatus == 0
    }
}
