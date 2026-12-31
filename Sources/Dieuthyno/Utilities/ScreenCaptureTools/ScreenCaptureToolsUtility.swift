import AppKit
import Foundation
import Observation
import DieuthynoCore
import SwiftUI

@MainActor
@Observable
public final class ScreenCaptureToolsUtility: DieuthynoUtility {
    private static let configStorageKey = "dieuthyno.screenCaptureTools.configuration"
    private static let colorHistoryStorageKey = "dieuthyno.screenCaptureTools.colorHistory"

    public let descriptor = UtilityDescriptor(
        id: "screen-capture-tools",
        name: "OCR & Color Picker",
        shortName: "OCR & Color",
        subtitle: "Offline screen text OCR & native color eyedropper",
        symbolName: "text.viewfinder"
    )

    public let requiresAccessibilityPermission = false
    public var onStateChange: (() -> Void)?

    @ObservationIgnored
    public var onHUDEvent: ((DieuthynoBridgeHUDEvent) -> Void)?

    public var configuration: ScreenCaptureToolsConfiguration {
        didSet {
            guard !isRevertingShortcut, configuration != oldValue else { return }

            if configuration.hasDuplicateShortcuts {
                isRevertingShortcut = true
                if configuration.ocrShortcut != oldValue.ocrShortcut {
                    configuration.ocrShortcut = oldValue.ocrShortcut
                } else if configuration.colorPickerShortcut != oldValue.colorPickerShortcut {
                    configuration.colorPickerShortcut = oldValue.colorPickerShortcut
                }
                isRevertingShortcut = false
                duplicateShortcutWarning = "OCR and Color Picker cannot use the same shortcut."
                onStateChange?()
                return
            }

            if configuration.ocrShortcut != oldValue.ocrShortcut
                || configuration.colorPickerShortcut != oldValue.colorPickerShortcut {
                duplicateShortcutWarning = nil
            }

            persistConfiguration()

            if configuration.maxColorHistoryCount != oldValue.maxColorHistoryCount {
                colorHistoryStore.maxCount = configuration.maxColorHistoryCount
                persistColorHistory()
            }

            if configuration.isEnabled != oldValue.isEnabled
                || configuration.ocrShortcut != oldValue.ocrShortcut
                || configuration.colorPickerShortcut != oldValue.colorPickerShortcut {
                reconcileHotkeys()
            }

            if !configuration.isEnabled {
                cancelActiveCapture()
            }

            onStateChange?()
        }
    }

    public private(set) var lastOCRText: String?
    public private(set) var lastErrorMessage: String?
    public private(set) var isCapturing: Bool = false
    public private(set) var hasScreenRecordingPermission: Bool
    public private(set) var ocrHotkeyRegistrationFailed: Bool = false
    public private(set) var colorPickerHotkeyRegistrationFailed: Bool = false
    public private(set) var duplicateShortcutWarning: String?

    private var colorHistoryStore: ColorHistoryStore

    @ObservationIgnored
    private let configurationStore: CodableDefaultsStore<ScreenCaptureToolsConfiguration>
    @ObservationIgnored
    private let colorHistoryPersistence: CodableDefaultsStore<ColorHistoryStore>
    @ObservationIgnored
    private let ocrHotkeyManager = GlobalHotkeyManager(property: "ocrHotkeyManager")
    @ObservationIgnored
    private let colorPickerHotkeyManager = GlobalHotkeyManager(property: "colorPickerHotkeyManager")
    @ObservationIgnored
    private let overlayController = RegionSelectionOverlayController()
    @ObservationIgnored
    private let eyedropperService = ColorEyedropperService()
    @ObservationIgnored
    private let toastController = CaptureToastController()
    @ObservationIgnored
    private var isStarted: Bool = false
    @ObservationIgnored
    private var isRevertingShortcut: Bool = false
    @ObservationIgnored
    private var captureSessionID: UInt64 = 0
    @ObservationIgnored
    private nonisolated(unsafe) var activeTask: Task<Void, Never>?

    public var isEnabled: Bool {
        get { configuration.isEnabled }
        set { configuration.isEnabled = newValue }
    }

    public var colorHistory: [PickedColor] {
        colorHistoryStore.colors
    }

    /// Never surfaces a startup warning badge for Screen Recording since Color Picker works
    /// with zero permissions and OCR checks permission lazily on first use.
    public var healthState: UtilityHealthState {
        configuration.isEnabled ? .active : .disabled
    }

    public var statusLine: String {
        guard configuration.isEnabled else {
            return "OCR & Color Picker off"
        }
        if isCapturing {
            return "Capturing…"
        }
        if let latestColor = colorHistoryStore.latest {
            return "Last: \(latestColor.formatted(as: configuration.colorOutputFormat))"
        }
        if lastOCRText != nil {
            return "Text copied to clipboard"
        }
        return "Ready · Offline OCR & eyedropper"
    }

    public var directActionLabel: String? {
        isEnabled ? "OCR" : nil
    }

    public var isBusy: Bool {
        isCapturing
    }

    public init(defaults: UserDefaults = .standard) {
        let configurationStore = CodableDefaultsStore<ScreenCaptureToolsConfiguration>(
            key: Self.configStorageKey,
            defaults: defaults,
            category: "ScreenCaptureTools"
        )
        let colorHistoryPersistence = CodableDefaultsStore<ColorHistoryStore>(
            key: Self.colorHistoryStorageKey,
            defaults: defaults,
            category: "ScreenCaptureTools"
        )
        self.configurationStore = configurationStore
        self.colorHistoryPersistence = colorHistoryPersistence

        let loadedConfig = configurationStore.load(default: ScreenCaptureToolsConfiguration())
        self.configuration = loadedConfig
        var loadedHistory = colorHistoryPersistence.load(
            default: ColorHistoryStore(maxCount: loadedConfig.maxColorHistoryCount)
        )
        loadedHistory.maxCount = loadedConfig.maxColorHistoryCount
        self.colorHistoryStore = loadedHistory
        self.hasScreenRecordingPermission = ScreenOCRService.hasScreenRecordingPermission

        self.ocrHotkeyManager.onHotKeyPressed = { [weak self] in
            self?.triggerRegionOCR()
        }
        self.colorPickerHotkeyManager.onHotKeyPressed = { [weak self] in
            self?.triggerColorPicker()
        }
    }

    deinit {
        activeTask?.cancel()
    }

    // MARK: - DieuthynoUtility

    public func start() {
        guard !isStarted else { return }
        isStarted = true
        hasScreenRecordingPermission = ScreenOCRService.hasScreenRecordingPermission
        reconcileHotkeys()
        onStateChange?()
    }

    public func stop() {
        isStarted = false
        cancelActiveCapture()
        toastController.dismiss()
        ocrHotkeyManager.unregister()
        colorPickerHotkeyManager.unregister()
        ocrHotkeyRegistrationFailed = false
        colorPickerHotkeyRegistrationFailed = false
    }

    public func refreshPermissions() {
        let granted = ScreenOCRService.hasScreenRecordingPermission
        if hasScreenRecordingPermission != granted {
            hasScreenRecordingPermission = granted
            if granted && lastErrorMessage == ScreenOCRError.permissionDenied.localizedDescription {
                lastErrorMessage = nil
            }
            onStateChange?()
        }
    }

    public func performBridgeDirectAction() {
        triggerRegionOCR()
    }

    public func makePopoverView(openSettings: @escaping () -> Void) -> AnyView {
        AnyView(
            ScreenCaptureToolsPopoverView(utility: self, openSettings: openSettings)
        )
    }

    public func makeSettingsView() -> AnyView {
        AnyView(
            ScreenCaptureToolsSettingsView(utility: self)
        )
    }

    // MARK: - Actions

    /// Dismisses any open popover, lazily verifies Screen Recording permission, presents
    /// the cross-display selection overlay, runs offline Vision OCR, and copies recognized text.
    public func triggerRegionOCR() {
        guard configuration.isEnabled, !isCapturing else { return }

        lastErrorMessage = nil
        NotificationCenter.default.post(name: .dieuthynoRequestDismissPopover, object: nil)

        let permitted = ScreenOCRService.hasScreenRecordingPermission
        hasScreenRecordingPermission = permitted
        if !permitted {
            let granted = ScreenOCRService.requestScreenRecordingPermission()
                || ScreenOCRService.hasScreenRecordingPermission
            hasScreenRecordingPermission = granted
            if !granted {
                lastErrorMessage = ScreenOCRError.permissionDenied.localizedDescription
                openScreenRecordingSettings()
                if configuration.showConfirmationToast {
                    toastController.show(
                        .text(
                            title: "Screen Recording Required",
                            subtitle: "Enable dieuthyno in System Settings to capture text",
                            symbolName: "lock.shield",
                            tint: .orange
                        )
                    )
                }
                onStateChange?()
                return
            }
        }

        captureSessionID &+= 1
        let sessionID = captureSessionID
        isCapturing = true
        onStateChange?()

        activeTask?.cancel()
        activeTask = Task { @MainActor [weak self] in
            // Allow the menu bar popover to finish closing before displaying the capture overlay.
            try? await Task.sleep(for: .milliseconds(80))
            guard !Task.isCancelled,
                  let self,
                  self.configuration.isEnabled,
                  self.captureSessionID == sessionID
            else {
                self?.finishCaptureStateIfCurrent(sessionID: sessionID)
                return
            }

            self.overlayController.beginSelection { [weak self] selection in
                guard let self,
                      self.configuration.isEnabled,
                      self.captureSessionID == sessionID
                else { return }
                guard let selection else {
                    self.finishCaptureStateIfCurrent(sessionID: sessionID)
                    return
                }
                self.runOCR(for: selection, sessionID: sessionID)
            }
        }
    }

    /// Dismisses any open popover and launches macOS's native `NSColorSampler` eyedropper.
    public func triggerColorPicker() {
        guard configuration.isEnabled, !isCapturing else { return }

        lastErrorMessage = nil
        NotificationCenter.default.post(name: .dieuthynoRequestDismissPopover, object: nil)

        captureSessionID &+= 1
        let sessionID = captureSessionID
        isCapturing = true
        onStateChange?()

        activeTask?.cancel()
        activeTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(80))
            guard !Task.isCancelled,
                  let self,
                  self.configuration.isEnabled,
                  self.captureSessionID == sessionID
            else {
                self?.finishCaptureStateIfCurrent(sessionID: sessionID)
                return
            }

            self.eyedropperService.pickColor { [weak self] pickedColor in
                guard let self,
                      self.configuration.isEnabled,
                      self.captureSessionID == sessionID
                else { return }
                self.activeTask = nil
                self.isCapturing = false

                if let pickedColor {
                    self.colorHistoryStore.record(pickedColor)
                    self.persistColorHistory()
                    self.copyColor(pickedColor)
                }
                self.onStateChange?()
            }
        }
    }

    /// Formats `color` (using `format` or the configured output format), copies it to the clipboard,
    /// displays the confirmation HUD when enabled, and emits a bridge HUD event.
    public func copyColor(_ color: PickedColor, format: ColorOutputFormat? = nil) {
        let activeFormat = format ?? configuration.colorOutputFormat
        let formatted = color.formatted(as: activeFormat)
        writeToPasteboard(formatted)

        if configuration.showConfirmationToast {
            toastController.show(
                .color(color, formattedValue: formatted, formatLabel: activeFormat.shortLabel)
            )
        }
        emitClipboardCopiedHUD(title: "Color Copied", subtitle: formatted, symbolName: "eyedropper")
    }

    /// Copies the most recently recognized OCR text back to the clipboard.
    public func recopyLastOCRText() {
        guard let text = lastOCRText, !text.isEmpty else { return }
        writeToPasteboard(text)

        let snippet = Self.previewSnippet(for: text)
        if configuration.showConfirmationToast {
            toastController.show(
                .text(
                    title: "Text Copied",
                    subtitle: snippet,
                    symbolName: "text.viewfinder",
                    tint: .accentColor
                )
            )
        }
        emitClipboardCopiedHUD(title: "Text Copied", subtitle: snippet, symbolName: "text.viewfinder")
    }

    public func clearColorHistory() {
        colorHistoryStore.clear()
        persistColorHistory()
        onStateChange?()
    }

    public func removeColor(id: UUID) {
        colorHistoryStore.remove(id: id)
        persistColorHistory()
        onStateChange?()
    }

    public func dismissError() {
        guard lastErrorMessage != nil else { return }
        lastErrorMessage = nil
        onStateChange?()
    }

    public func requestScreenRecordingPermission() {
        let granted = ScreenOCRService.requestScreenRecordingPermission()
            || ScreenOCRService.hasScreenRecordingPermission
        hasScreenRecordingPermission = granted
        if granted {
            if lastErrorMessage == ScreenOCRError.permissionDenied.localizedDescription {
                lastErrorMessage = nil
            }
        } else {
            openScreenRecordingSettings()
        }
        onStateChange?()
    }

    public func openScreenRecordingSettings() {
        ScreenOCRService.openScreenRecordingSettings()
    }

    // MARK: - Private

    private func runOCR(for selection: ScreenRegionSelection, sessionID: UInt64) {
        let configSnapshot = configuration
        activeTask?.cancel()
        activeTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if self.captureSessionID == sessionID {
                    self.activeTask = nil
                    self.finishCaptureStateIfCurrent(sessionID: sessionID)
                }
            }

            do {
                let rawLines = try await ScreenOCRService.captureAndRecognize(
                    selection: selection,
                    usesLanguageCorrection: configSnapshot.ocrUsesLanguageCorrection
                )
                guard !Task.isCancelled,
                      self.configuration.isEnabled,
                      self.captureSessionID == sessionID
                else { return }

                let processed = OCRTextPostProcessor.process(
                    lines: rawLines,
                    mode: configSnapshot.ocrLineBreakMode,
                    trimWhitespace: configSnapshot.ocrTrimWhitespace,
                    normalizeSpaces: configSnapshot.ocrNormalizeSpaces
                )

                guard !processed.isEmpty else {
                    self.lastErrorMessage = ScreenOCRError.noTextFound.localizedDescription
                    if self.configuration.showConfirmationToast {
                        self.toastController.show(
                            .text(
                                title: "No Text Detected",
                                subtitle: "Try selecting a clearer region",
                                symbolName: "text.viewfinder",
                                tint: .orange
                            )
                        )
                    }
                    return
                }

                self.lastOCRText = processed
                self.lastErrorMessage = nil
                self.writeToPasteboard(processed)

                let snippet = Self.previewSnippet(for: processed)
                if self.configuration.showConfirmationToast {
                    self.toastController.show(
                        .text(
                            title: "Text Copied",
                            subtitle: snippet,
                            symbolName: "text.viewfinder",
                            tint: .accentColor
                        )
                    )
                }
                self.emitClipboardCopiedHUD(title: "Text Copied", subtitle: snippet, symbolName: "text.viewfinder")
            } catch {
                guard !Task.isCancelled,
                      self.configuration.isEnabled,
                      self.captureSessionID == sessionID
                else { return }
                self.hasScreenRecordingPermission = ScreenOCRService.hasScreenRecordingPermission
                let message = error.localizedDescription
                self.lastErrorMessage = message
                if self.configuration.showConfirmationToast {
                    self.toastController.show(
                        .text(
                            title: "OCR Failed",
                            subtitle: message,
                            symbolName: "exclamationmark.triangle.fill",
                            tint: .orange
                        )
                    )
                }
            }
        }
    }

    private func cancelActiveCapture() {
        captureSessionID &+= 1
        activeTask?.cancel()
        activeTask = nil
        overlayController.cancel()
        eyedropperService.cancel()
        if isCapturing {
            isCapturing = false
        }
    }

    private func finishCaptureStateIfCurrent(sessionID: UInt64) {
        guard captureSessionID == sessionID else { return }
        isCapturing = false
        onStateChange?()
    }

    private func writeToPasteboard(_ string: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(string, forType: .string)
    }

    private func reconcileHotkeys() {
        guard isStarted else { return }

        let ocrShortcut = configuration.isEnabled ? configuration.ocrShortcut : nil
        let ocrSucceeded = ocrHotkeyManager.register(ocrShortcut)
        ocrHotkeyRegistrationFailed = !ocrSucceeded && ocrShortcut != nil

        let colorShortcut = configuration.isEnabled ? configuration.colorPickerShortcut : nil
        if let ocrShortcut, let colorShortcut, ocrShortcut == colorShortcut {
            colorPickerHotkeyManager.unregister()
            colorPickerHotkeyRegistrationFailed = true
            duplicateShortcutWarning = "OCR and Color Picker cannot use the same shortcut."
        } else {
            let colorSucceeded = colorPickerHotkeyManager.register(colorShortcut)
            colorPickerHotkeyRegistrationFailed = !colorSucceeded && colorShortcut != nil
        }
    }

    private func persistConfiguration() {
        configurationStore.save(configuration)
    }

    private func persistColorHistory() {
        colorHistoryPersistence.save(colorHistoryStore)
    }

    private func emitClipboardCopiedHUD(title: String, subtitle: String?, symbolName: String) {
        onHUDEvent?(
            DieuthynoBridgeHUDEvent(
                utilityID: id,
                title: title,
                subtitle: subtitle ?? "",
                symbolName: symbolName,
                accent: .green,
                duration: 1.8
            )
        )
    }

    private static func previewSnippet(for text: String) -> String {
        let collapsed = text
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if collapsed.count <= 48 {
            return collapsed
        }
        return String(collapsed.prefix(48)) + "…"
    }
}

// MARK: - Shortcuts

public extension ScreenCaptureToolsUtility {
    var settingsShortcuts: [UtilityShortcut] {
        [
            UtilityShortcut(
                id: ocrHotkeyManager.bindingID,
                title: "Capture Text (OCR)",
                shortcut: Binding(
                    get: { self.configuration.ocrShortcut },
                    set: { self.configuration.ocrShortcut = $0 }
                ),
                registrationFailed: ocrHotkeyRegistrationFailed
            ),
            UtilityShortcut(
                id: colorPickerHotkeyManager.bindingID,
                title: "Pick Color",
                shortcut: Binding(
                    get: { self.configuration.colorPickerShortcut },
                    set: { self.configuration.colorPickerShortcut = $0 }
                ),
                registrationFailed: colorPickerHotkeyRegistrationFailed
            )
        ]
    }
}
