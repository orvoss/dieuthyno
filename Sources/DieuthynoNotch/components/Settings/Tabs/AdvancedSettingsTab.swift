//
//  AdvancedSettingsTab.swift
//  boringNotch
//

import Defaults
import DieuthynoCore
import SwiftUI

struct Advanced: View {
    @Default(.useCustomAccentColor) var useCustomAccentColor
    @Default(.customAccentColorData) var customAccentColorData
    @Default(.extendHoverArea) var extendHoverArea
    @Default(.showOnLockScreen) var showOnLockScreen
    @Default(.hideFromScreenRecording) var hideFromScreenRecording

    @ObservedObject var upstreamManager = UpstreamUpdateManager.shared
    @State private var customAccentColor: Color = .accentColor
    @State private var selectedPresetColor: PresetAccentColor? = nil
    @State private var copiedMergePrompt: Bool = false

    // macOS accent colors
    enum PresetAccentColor: String, CaseIterable, Identifiable {
        case blue = "Blue"
        case purple = "Purple"
        case pink = "Pink"
        case red = "Red"
        case orange = "Orange"
        case yellow = "Yellow"
        case green = "Green"
        case graphite = "Graphite"

        var id: String { self.rawValue }

        var color: Color {
            switch self {
            case .blue: return Color(red: 0.0, green: 0.478, blue: 1.0)
            case .purple: return Color(red: 0.686, green: 0.322, blue: 0.871)
            case .pink: return Color(red: 1.0, green: 0.176, blue: 0.333)
            case .red: return Color(red: 1.0, green: 0.271, blue: 0.227)
            case .orange: return Color(red: 1.0, green: 0.584, blue: 0.0)
            case .yellow: return Color(red: 1.0, green: 0.8, blue: 0.0)
            case .green: return Color(red: 0.4, green: 0.824, blue: 0.176)
            case .graphite: return Color(red: 0.557, green: 0.557, blue: 0.576)
            }
        }
    }

    var body: some View {
        Form {
            Section {
                VStack(alignment: .leading, spacing: 16) {
                    // Toggle between system and custom
                    Picker("Accent Color", selection: $useCustomAccentColor) {
                        Text("System").tag(false)
                        Text("Custom").tag(true)
                    }
                    .pickerStyle(.segmented)

                    if !useCustomAccentColor {
                        // System accent info
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(spacing: 12) {
                                AccentCircleButton(
                                    isSelected: true,
                                    color: .accentColor,
                                    isSystemDefault: true
                                ) {}

                                VStack(alignment: .leading, spacing: 2) {
                                    Text("Using System Accent")
                                        .font(.body)
                                    Text("Your macOS system accent color")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                            }
                        }
                    } else {
                        // Custom color options
                        VStack(alignment: .leading, spacing: 12) {
                            Text("Color Presets")
                                .font(.caption)
                                .fontWeight(.semibold)
                                .foregroundStyle(.secondary)

                            HStack(spacing: 12) {
                                ForEach(PresetAccentColor.allCases) { preset in
                                    AccentCircleButton(
                                        isSelected: selectedPresetColor == preset,
                                        color: preset.color,
                                        isMulticolor: false
                                    ) {
                                        selectedPresetColor = preset
                                        customAccentColor = preset.color
                                        saveCustomColor(preset.color)
                                    }
                                }
                                Spacer()
                            }

                            Divider()
                                .padding(.vertical, 4)

                            // Custom color picker
                            HStack(spacing: 12) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("Pick a Color")
                                        .font(.body)
                                    Text("Choose any color")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }

                                Spacer()

                                ColorPicker(selection: Binding(
                                    get: { customAccentColor },
                                    set: { newColor in
                                        customAccentColor = newColor
                                        selectedPresetColor = nil
                                        saveCustomColor(newColor)
                                    }
                                ), supportsOpacity: false) {
                                    ZStack {
                                        Circle()
                                            .fill(customAccentColor)
                                            .frame(width: 32, height: 32)

                                        if selectedPresetColor == nil {
                                            Circle()
                                                .strokeBorder(.primary.opacity(0.3), lineWidth: 2)
                                                .frame(width: 32, height: 32)
                                        }
                                    }
                                }
                                .labelsHidden()
                            }
                        }
                    }
                }
                .padding(.vertical, 4)
            } header: {
                SettingsSectionTitle("Accent Color")
            } footer: {
                Text("Applies to the notch overlay only. Use your system accent color or pick your own.")
                    .multilineTextAlignment(.trailing)
                    .foregroundStyle(.secondary)
                    .font(.caption)
            }
            .onAppear {
                initializeAccentColorState()
            }

            Section {
                Defaults.Toggle(key: .enableShadow) {
                    Text("Enable Window Shadow")
                }
                Defaults.Toggle(key: .cornerRadiusScaling) {
                    Text("Corner Radius Scaling")
                }
            } header: {
                SettingsSectionTitle("Window Appearance")
            }

            Section {
                Defaults.Toggle(key: .extendHoverArea) {
                    Text("Extend Hover Area")
                }
                Defaults.Toggle(key: .hideTitleBar) {
                    Text("Hide Title Bar")
                }
                Defaults.Toggle(key: .showOnLockScreen) {
                    Text("Show Notch on Lock Screen")
                }
                Defaults.Toggle(key: .hideFromScreenRecording) {
                    Text("Hide from Screen Recording")
                }
            } header: {
                SettingsSectionTitle("Window Behavior")
            }

            Section {
                Defaults.Toggle(key: .enableUpstreamUpdateCheck) {
                    Text("Check for Upstream Updates")
                }

                HStack {
                    Text("Upstream Status")
                    Spacer()
                    if upstreamManager.isChecking {
                        ProgressView()
                            .controlSize(.small)
                    } else if upstreamManager.hasUpdates {
                        Text("\(upstreamManager.aheadBy) new commit\(upstreamManager.aheadBy == 1 ? "" : "s")")
                            .font(.system(.caption, design: .monospaced))
                            .foregroundStyle(.orange)
                    } else if let err = upstreamManager.errorMessage {
                        Text(err)
                            .font(.caption)
                            .foregroundStyle(.red)
                            .lineLimit(1)
                    } else if upstreamManager.lastChecked != nil {
                        Text("Up to date")
                            .foregroundStyle(.green)
                    } else {
                        Text("Not checked yet")
                            .foregroundStyle(.secondary)
                    }
                }

                HStack {
                    Text("Synced Upstream Commit")
                    Spacer()
                    Text(UpstreamUpdateManager.lastSyncedShortSHA)
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(.secondary)
                }

                if let tag = upstreamManager.latestReleaseTag {
                    HStack {
                        Text("Latest Upstream Release")
                        Spacer()
                        Text(tag)
                            .font(.system(.caption, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                }

                if upstreamManager.hasUpdates {
                    ForEach(upstreamManager.commits.prefix(5)) { commit in
                        HStack(spacing: 8) {
                            Text(commit.shortSHA)
                                .font(.system(.caption, design: .monospaced))
                                .foregroundStyle(.secondary)
                            Text(commit.title)
                                .font(.caption)
                                .lineLimit(1)
                        }
                    }
                }

                HStack {
                    Button("Check Now") {
                        upstreamManager.checkForUpdates()
                    }
                    .disabled(upstreamManager.isChecking)

                    if upstreamManager.hasUpdates {
                        Button(copiedMergePrompt ? "Copied Prompt!" : "Copy Agent Merge Prompt") {
                            upstreamManager.copyAgentPrompt()
                            copiedMergePrompt = true
                            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                                copiedMergePrompt = false
                            }
                        }
                    }

                    Spacer()

                    Button("Compare on GitHub") {
                        upstreamManager.openCompareInBrowser()
                    }
                }
            } header: {
                SettingsSectionTitle("Upstream Notch Sync")
            } footer: {
                Text("Compares TheBoredTeam/boring.notch (main) against the last synced upstream commit (\(UpstreamUpdateManager.lastSyncedShortSHA)) so you know when upstream fixes are ready to port into dieuthyno.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .navigationTitle("Advanced")
        .onAppear {
            loadCustomColor()
        }
    }

    private func saveCustomColor(_ color: Color) {
        let nsColor = NSColor(color)
        if let colorData = try? NSKeyedArchiver.archivedData(withRootObject: nsColor, requiringSecureCoding: false) {
            Defaults[.customAccentColorData] = colorData
        }
    }

    private func loadCustomColor() {
        if let colorData = Defaults[.customAccentColorData],
           let nsColor = try? NSKeyedUnarchiver.unarchivedObject(ofClass: NSColor.self, from: colorData) {
            customAccentColor = Color(nsColor: nsColor)

            // Check if loaded color matches a preset
            selectedPresetColor = nil
            for preset in PresetAccentColor.allCases {
                if colorsAreEqual(Color(nsColor: nsColor), preset.color) {
                    selectedPresetColor = preset
                    break
                }
            }
        }
    }

    private func colorsAreEqual(_ color1: Color, _ color2: Color) -> Bool {
        let nsColor1 = NSColor(color1).usingColorSpace(.sRGB) ?? NSColor(color1)
        let nsColor2 = NSColor(color2).usingColorSpace(.sRGB) ?? NSColor(color2)

        return abs(nsColor1.redComponent - nsColor2.redComponent) < 0.01 &&
               abs(nsColor1.greenComponent - nsColor2.greenComponent) < 0.01 &&
               abs(nsColor1.blueComponent - nsColor2.blueComponent) < 0.01
    }

    private func initializeAccentColorState() {
        if !useCustomAccentColor {
            selectedPresetColor = nil // Multicolor is selected when useCustomAccentColor is false
        } else {
            loadCustomColor()
        }
    }
}

// MARK: - Accent Circle Button Component
struct AccentCircleButton: View {
    let isSelected: Bool
    let color: Color
    var isSystemDefault: Bool = false
    var isMulticolor: Bool = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack {
                // Color circle
                Circle()
                    .fill(color)
                    .frame(width: 32, height: 32)

                // Subtle border
                Circle()
                    .strokeBorder(Color.primary.opacity(0.15), lineWidth: 1)
                    .frame(width: 32, height: 32)

                // Apple-style highlight ring around the middle when selected
                if isSelected {
                    Circle()
                        .strokeBorder(
                            Color.white.opacity(0.5),
                            lineWidth: 2
                        )
                        .frame(width: 28, height: 28)
                }
            }
        }
        .buttonStyle(.plain)
        .help(isSystemDefault ? "Use your macOS system accent color" : "")
    }
}
