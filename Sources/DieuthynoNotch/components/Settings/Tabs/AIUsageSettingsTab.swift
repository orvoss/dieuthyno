//
//  AIUsageSettingsTab.swift
//  boringNotch
//

import Defaults
import DieuthynoCore
import SwiftUI

struct AIUsageSettings: View {
    @ObservedObject var manager = AIUsageManager.shared
    @Default(.enableAIUsage) var enableAIUsage
    @Default(.showAIUsageOnClosedNotch) var showAIUsageOnClosedNotch
    @Default(.aiUsageClosedNotchStyle) var aiUsageClosedNotchStyle
    @Default(.aiUsageShowRemaining) var aiUsageShowRemaining
    @Default(.aiUsageRefreshInterval) var aiUsageRefreshInterval
    @Default(.aiUsageCustomCLIPath) var aiUsageCustomCLIPath
    @Default(.aiUsagePinnedProvider) var aiUsagePinnedProvider
    @Default(.aiUsageClosedNotchMinPercent) var aiUsageClosedNotchMinPercent
    @Default(.enableCLIProxy) var enableCLIProxy
    @Default(.cliProxyBaseURL) var cliProxyBaseURL
    @Default(.enableLocalCodexBar) var enableLocalCodexBar
    @Default(.aiUsageAntigravityAllModels) var aiUsageAntigravityAllModels
    @Default(.closedNotchDefaultView) var closedNotchDefaultView

    @State private var cliProxyKeyInput: String = CLIProxyKeyStore.load()
    @State private var keySaveTask: Task<Void, Never>?

    private var isClosedNotchAIUsageEnabled: Bool {
        showAIUsageOnClosedNotch || closedNotchDefaultView == .aiUsage
    }

    var body: some View {
        Form {
            Section {
                Defaults.Toggle(key: .enableCLIProxy) {
                    Text("Enable CLIProxy")
                }
                .disabled(!enableAIUsage)

                TextField("Base URL", text: $cliProxyBaseURL, prompt: Text("https://cliproxy.example.com"))
                    .textFieldStyle(.roundedBorder)
                    .disabled(!enableAIUsage || !enableCLIProxy)

                HStack(spacing: 6) {
                    SecureField("Management Key", text: $cliProxyKeyInput, prompt: Text("Paste CLIProxy management key"))
                        .textFieldStyle(.roundedBorder)
                        .disabled(!enableAIUsage || !enableCLIProxy)
                        .onChange(of: cliProxyKeyInput) { _, newValue in
                            keySaveTask?.cancel()
                            keySaveTask = Task {
                                try? await Task.sleep(for: .milliseconds(450))
                                guard !Task.isCancelled else { return }
                                await MainActor.run {
                                    saveCLIProxyKey(newValue)
                                }
                            }
                        }
                        .onSubmit {
                            keySaveTask?.cancel()
                            saveCLIProxyKey(cliProxyKeyInput)
                        }

                    if !cliProxyKeyInput.isEmpty {
                        Button("Clear") {
                            keySaveTask?.cancel()
                            cliProxyKeyInput = ""
                            CLIProxyKeyStore.delete()
                            manager.cliProxyCredentialsChanged()
                        }
                        .disabled(!enableAIUsage || !enableCLIProxy)
                    }
                }

                Defaults.Toggle(key: .aiUsageAntigravityAllModels) {
                    Text("Show All Antigravity Model Groups (Include Non-Gemini)")
                }
                .disabled(!enableAIUsage || !enableCLIProxy)

                HStack {
                    Text("Status")
                    Spacer()
                    Text(manager.cliProxyStatus ?? (manager.isCLIProxyConfigured ? "Ready" : "Not configured"))
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(manager.cliProxyError != nil ? .red : (manager.isCLIProxyConfigured ? .green : .secondary))
                        .lineLimit(1)
                        .truncationMode(.tail)
                }

                HStack {
                    Button("Test & Refresh") {
                        keySaveTask?.cancel()
                        saveCLIProxyKey(cliProxyKeyInput)
                        manager.refresh()
                    }
                    .disabled(manager.isLoading || !enableAIUsage)

                    if let updated = manager.lastUpdated {
                        Spacer()
                        Text("Updated \(updated.formatted(date: .omitted, time: .shortened))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            } header: {
                SettingsSectionTitle("CLIProxy (Antigravity & Claude)")
            } footer: {
                Text("Fetches live 5h & weekly quotas via CLIProxy's management API over HTTPS. The management key is stored in a 0600 backup-excluded file in Application Support, never in UserDefaults.")
            }

            Section {
                Defaults.Toggle(key: .enableAIUsage) {
                    Text("Enable AI Usage Tab")
                }
                Defaults.Toggle(key: .showAIUsageOnClosedNotch) {
                    Text("Show Usage Readout When Notch Is Closed")
                }
                .disabled(!enableAIUsage)

                if showAIUsageOnClosedNotch && closedNotchDefaultView != .automatic && closedNotchDefaultView != .aiUsage {
                    Text("Overridden by Default View When Minimised (\(closedNotchDefaultView.displayName)) in General settings.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Picker("Closed-Notch Layout", selection: $aiUsageClosedNotchStyle) {
                    ForEach(AIUsageClosedNotchStyle.allCases, id: \.self) { style in
                        Text(style.displayName).tag(style)
                    }
                }
                .disabled(!enableAIUsage || !isClosedNotchAIUsageEnabled)

                if aiUsageClosedNotchStyle == .wings {
                    Picker("Closed-Notch Provider", selection: $aiUsagePinnedProvider) {
                        Text("Auto (Highest Usage)").tag("")
                        ForEach(manager.validProviders) { provider in
                            Text(provider.pickerDisplayName).tag(provider.id)
                        }
                        if !aiUsagePinnedProvider.isEmpty
                            && !manager.validProviders.contains(where: { $0.id == aiUsagePinnedProvider }) {
                            Text(aiUsagePinnedProvider.capitalized).tag(aiUsagePinnedProvider)
                        }
                    }
                    .disabled(!enableAIUsage || !isClosedNotchAIUsageEnabled)
                }

                Picker("Only Show on Closed Notch When", selection: $aiUsageClosedNotchMinPercent) {
                    Text("Always").tag(Double(0))
                    Text("Usage ≥ 25%").tag(Double(25))
                    Text("Usage ≥ 50%").tag(Double(50))
                    Text("Usage ≥ 75%").tag(Double(75))
                    Text("Usage ≥ 85%").tag(Double(85))
                }
                .disabled(!enableAIUsage || !isClosedNotchAIUsageEnabled)
                Defaults.Toggle(key: .aiUsageShowRemaining) {
                    Text("Show Remaining Quota Instead of Used")
                }
                .disabled(!enableAIUsage)

                Picker("Refresh Interval", selection: $aiUsageRefreshInterval) {
                    Text("1 minute").tag(TimeInterval(60))
                    Text("2 minutes").tag(TimeInterval(120))
                    Text("5 minutes").tag(TimeInterval(300))
                    Text("10 minutes").tag(TimeInterval(600))
                }
                .disabled(!enableAIUsage)
            } header: {
                SettingsSectionTitle("Display")
            }

            Section {
                Defaults.Toggle(key: .enableLocalCodexBar) {
                    Text("Auto-Detect Local CodexBar CLI")
                }
                .disabled(!enableAIUsage)

                HStack {
                    Text("CodexBar CLI")
                    Spacer()
                    if let path = manager.detectedCLIPath {
                        Text(path)
                            .font(.system(.caption, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    } else {
                        Text("Not detected (optional)")
                            .foregroundStyle(.secondary)
                    }
                }

                TextField("Custom CodexBar Path (Optional)", text: $aiUsageCustomCLIPath)
                    .textFieldStyle(.roundedBorder)
                    .disabled(!enableAIUsage || !enableLocalCodexBar)
            } header: {
                SettingsSectionTitle("CodexBar (Optional)")
            } footer: {
                Text("Optionally supplements CLIProxy with local CodexBar providers (codexbar usage --format json).")
            }

            Section {
                NotchShortcutRecorder("Open AI Usage", name: .openAIUsage)
            } header: {
                SettingsSectionTitle("Keyboard Shortcut")
            }
        }
        .navigationTitle("AI Usage")
        .onAppear {
            CLIProxyKeyStore.migrateFromDefaultsIfNeeded()
            cliProxyKeyInput = CLIProxyKeyStore.load()
        }
    }

    private func saveCLIProxyKey(_ rawValue: String) {
        let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            CLIProxyKeyStore.delete()
        } else {
            _ = CLIProxyKeyStore.save(trimmed)
        }
        manager.cliProxyCredentialsChanged()
    }
}
