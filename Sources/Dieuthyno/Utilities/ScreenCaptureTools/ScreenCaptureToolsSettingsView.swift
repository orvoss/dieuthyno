import DieuthynoCore
import SwiftUI

public struct ScreenCaptureToolsSettingsView: View {
    @Bindable var utility: ScreenCaptureToolsUtility

    public init(utility: ScreenCaptureToolsUtility) {
        self.utility = utility
    }

    public var body: some View {
        Form {
            headerSection
            UtilityMenuBarPinSection(utilityID: utility.id, utilityName: utility.descriptor.name)
            shortcutsSection
            ocrOptionsSection
            colorPickerOptionsSection
            feedbackSection
        }
        .formStyle(.grouped)
        .onAppear {
            utility.refreshPermissions()
        }
    }

    // MARK: - Header

    private var headerSection: some View {
        UtilitySettingsHeader(
            title: utility.descriptor.name,
            subtitle: utility.statusLine,
            symbolName: utility.descriptor.symbolName,
            tint: headerTint,
            isEnabled: $utility.isEnabled
        ) {
            Text("Recognizes screen text completely offline using Apple Vision and picks colors with macOS's native eyedropper without requiring Accessibility access.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - Shortcuts

    private var shortcutsSection: some View {
        SettingsGroup("Global Shortcuts") {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Capture Text (OCR)")
                    Text("Drag a screen region to recognize text and copy it to the clipboard.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                HotkeyRecorderControl(
                    shortcut: $utility.configuration.ocrShortcut,
                    excludingBindingID: utility.settingsShortcuts.first?.id
                )
            }

            if utility.ocrHotkeyRegistrationFailed {
                Text("That OCR shortcut is already in use by another app or macOS.")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }

            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Pick Color")
                    Text("Open the native loupe eyedropper from anywhere on macOS.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                HotkeyRecorderControl(
                    shortcut: $utility.configuration.colorPickerShortcut,
                    excludingBindingID: utility.settingsShortcuts.last?.id
                )
            }

            if let warning = utility.duplicateShortcutWarning {
                Text(warning)
                    .font(.caption)
                    .foregroundStyle(.orange)
            } else if utility.colorPickerHotkeyRegistrationFailed {
                Text("That Color Picker shortcut is already in use by another app or macOS.")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        }
        .disabled(!utility.isEnabled)
    }

    // MARK: - OCR Options

    private var ocrOptionsSection: some View {
        SettingsGroup("OCR Options") {
            Picker("Line Break Handling", selection: $utility.configuration.ocrLineBreakMode) {
                ForEach(OCRLineBreakMode.allCases) { mode in
                    Text(mode.displayName).tag(mode)
                }
            }
            Text(utility.configuration.ocrLineBreakMode.description)
                .font(.caption)
                .foregroundStyle(.secondary)

            Toggle("Use Language Correction", isOn: $utility.configuration.ocrUsesLanguageCorrection)
            Text("Improves accuracy for prose and UI labels. Disable for exact code snippets or serial numbers.")
                .font(.caption)
                .foregroundStyle(.secondary)

            Toggle("Trim Leading & Trailing Whitespace", isOn: $utility.configuration.ocrTrimWhitespace)

            Toggle("Collapse Extra Spaces", isOn: $utility.configuration.ocrNormalizeSpaces)
            Text("Replaces repeated spaces and tabs inside recognized lines with a single space.")
                .font(.caption)
                .foregroundStyle(.secondary)

            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Screen Recording Permission")
                    HStack(spacing: 5) {
                        Image(systemName: utility.hasScreenRecordingPermission ? "checkmark.circle.fill" : "circle.dashed")
                            .font(.system(size: 11))
                            .foregroundStyle(utility.hasScreenRecordingPermission ? .green : .secondary)
                        Text(
                            utility.hasScreenRecordingPermission
                                ? "Granted"
                                : "Not granted yet (requested only when you trigger OCR)"
                        )
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                }

                Spacer()

                if !utility.hasScreenRecordingPermission {
                    Button("Request…") {
                        utility.requestScreenRecordingPermission()
                    }
                    .controlSize(.small)
                }

                Button("Open Settings…") {
                    utility.openScreenRecordingSettings()
                }
                .controlSize(.small)
            }
        }
        .disabled(!utility.isEnabled)
    }

    // MARK: - Color Picker Options

    private var colorPickerOptionsSection: some View {
        SettingsGroup("Color Picker Options") {
            Picker("Default Output Format", selection: $utility.configuration.colorOutputFormat) {
                ForEach(ColorOutputFormat.allCases) { format in
                    Text(format.displayName).tag(format)
                }
            }

            HStack(spacing: 8) {
                let sample = previewColor
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(Color(red: sample.red, green: sample.green, blue: sample.blue, opacity: sample.alpha))
                    .frame(width: 18, height: 18)
                    .overlay(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.18), lineWidth: 1)
                    )

                Text("Preview:")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Text(sample.formatted(as: utility.configuration.colorOutputFormat))
                    .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                    .textSelection(.enabled)

                Spacer()
            }

            Stepper(
                "Saved Color History: \(utility.configuration.maxColorHistoryCount)",
                value: $utility.configuration.maxColorHistoryCount,
                in: ScreenCaptureToolsConfiguration.minColorHistoryCount...ScreenCaptureToolsConfiguration.maxColorHistoryCount
            )

            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Recent Swatches")
                    Text(historySummary)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Button("Clear History", role: .destructive) {
                    utility.clearColorHistory()
                }
                .controlSize(.small)
                .disabled(utility.colorHistory.isEmpty)
            }
        }
        .disabled(!utility.isEnabled)
    }

    // MARK: - Feedback

    private var feedbackSection: some View {
        SettingsGroup("Feedback") {
            Toggle("Show Confirmation Toast", isOn: $utility.configuration.showConfirmationToast)
            Text("Briefly displays a floating confirmation HUD after copying recognized text or a picked color.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .disabled(!utility.isEnabled)
    }

    // MARK: - Helpers

    private var previewColor: PickedColor {
        utility.colorHistory.first ?? .previewSample
    }

    private var historySummary: String {
        let count = utility.colorHistory.count
        if count == 0 {
            return "No saved colors"
        }
        let noun = count == 1 ? "color" : "colors"
        return "\(count) saved \(noun) (keeping up to \(utility.configuration.maxColorHistoryCount))"
    }

    private var headerTint: Color {
        utility.isEnabled ? .accentColor : .secondary
    }
}
