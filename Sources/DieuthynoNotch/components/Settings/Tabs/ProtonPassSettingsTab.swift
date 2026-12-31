//
//  ProtonPassSettingsTab.swift
//  boringNotch
//

import Defaults
import DieuthynoCore
import SwiftUI

struct ProtonPassSettings: View {
    @ObservedObject var manager = ProtonPassManager.shared
    @Default(.enableProtonPass) var enableProtonPass
    @Default(.protonPassCustomCLIPath) var customCLIPath
    @Default(.protonPassKeepOpenSeconds) var keepOpenSeconds
    @Default(.protonPassClipboardClearSeconds) var clipboardClearSeconds
    @Default(.protonPassRequireBiometrics) var requireBiometrics
    @Default(.protonPassMatchBrowserTab) var matchBrowserTab
    @Default(.protonPassOfflineCache) var offlineCache
    @State private var unlockCode: String = ""

    private var statusText: String {
        switch manager.authState {
        case .idle:
            return manager.detectedCLIPath == nil ? "pass-cli not installed" : "Ready"
        case .checking:
            return "Checking session…"
        case .notInstalled:
            return "pass-cli not installed"
        case .notAuthenticated:
            return "Not signed in"
        case .loggingIn(_, let isFinishing):
            return isFinishing ? "Saving session…" : "Waiting for browser login…"
        case .sessionLocked:
            return "Session locked"
        case .authenticated:
            if manager.isAppLocked {
                return "Locked"
            }
            if let email = manager.accountEmail, !email.isEmpty {
                return "Signed in (\(email))"
            }
            return "Signed in · \(manager.items.count) items"
        case .error(let msg):
            return msg
        }
    }

    private var statusColor: Color {
        switch manager.authState {
        case .authenticated: return manager.isAppLocked ? .orange : .green
        case .notInstalled, .error: return .red
        case .notAuthenticated, .sessionLocked: return .orange
        case .idle, .checking, .loggingIn: return .secondary
        }
    }

    var body: some View {
        Form {
            Section {
                Defaults.Toggle(key: .enableProtonPass) {
                    Text("Enable Proton Pass Tab")
                }

                HStack {
                    Text("Session Status")
                    Spacer()
                    Text(statusText)
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(statusColor)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }

                if manager.authState == .sessionLocked || (manager.authState == .authenticated && manager.isAppLocked) {
                    if manager.authState == .sessionLocked {
                        SecureField("Unlock PIN or Password", text: $unlockCode)
                            .textFieldStyle(.roundedBorder)
                            .onSubmit {
                                submitUnlock()
                            }
                    }

                    if let error = manager.errorMessage, !error.isEmpty {
                        Text(error)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }

                    HStack {
                        if manager.isAppLocked && manager.authState == .authenticated {
                            Button("Unlock with Touch ID") {
                                manager.unlockWithBiometrics()
                            }
                            .buttonStyle(.borderedProminent)
                            .disabled(manager.isLoading)
                        } else {
                            Button("Unlock Session") {
                                submitUnlock()
                            }
                            .buttonStyle(.borderedProminent)
                            .disabled(unlockCode.isEmpty || manager.isLoading)

                            if manager.isBiometricUnlockAvailable {
                                Button("Touch ID") {
                                    manager.unlockWithBiometrics()
                                }
                                .disabled(manager.isLoading)
                            }
                        }

                        Spacer()

                        Button("Sign Out", role: .destructive) {
                            unlockCode = ""
                            manager.logout()
                        }
                    }
                } else {
                    HStack {
                        if case .loggingIn = manager.authState {
                            Button("Cancel Sign-In") {
                                manager.cancelBrowserLogin()
                            }
                        } else if manager.authState == .authenticated {
                            Button("Refresh Vaults") {
                                manager.refresh(force: true)
                            }
                            .disabled(manager.isLoading)

                            Button("Lock Session") {
                                manager.lockSession()
                            }
                            .disabled(manager.isLoading)

                            Spacer()

                            Button("Sign Out", role: .destructive) {
                                manager.logout()
                            }
                        } else {
                            Button("Sign in via Browser") {
                                manager.startBrowserLogin()
                            }
                            .disabled(manager.detectedCLIPath == nil)

                            Button("Check Session") {
                                manager.refresh(force: true)
                            }
                            .disabled(manager.isLoading)
                        }
                    }
                }
            } header: {
                SettingsSectionTitle("Proton Pass")
            } footer: {
                Text("Uses Proton's official pass-cli (brew install protonpass/tap/pass-cli). Only non-secret vault metadata (titles, usernames, URLs) is saved locally for instant loading; decrypted secrets stay in memory only, are hidden from screen recording while visible, are removed from memory 2 minutes after closing the notch, and are wiped immediately on sleep or screen lock.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section {
                Defaults.Toggle(key: .protonPassOfflineCache) {
                    Text("Cache Vault List Offline for Instant Loading")
                }
                .disabled(!enableProtonPass)

                if offlineCache, let savedAt = manager.offlineCacheSavedAt {
                    HStack {
                        Text("Offline Cache")
                        Spacer()
                        Text("Saved \(savedAt.formatted(.relative(presentation: .named)))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Button("Clear") {
                            manager.clearOfflineCache()
                        }
                        .controlSize(.small)
                    }
                    .disabled(!enableProtonPass)
                }

                Defaults.Toggle(key: .protonPassRequireBiometrics) {
                    Text("Require Touch ID / Biometrics on Unlock")
                }
                .disabled(!enableProtonPass)

                Defaults.Toggle(key: .protonPassMatchBrowserTab) {
                    Text("Suggest Logins Matching Active Browser Tab Domain")
                }
                .disabled(!enableProtonPass)

                Picker("Stay Open After Copying", selection: $keepOpenSeconds) {
                    Text("30 seconds").tag(30)
                    Text("60 seconds (Default)").tag(60)
                    Text("120 seconds").tag(120)
                    Text("Off (close normally)").tag(0)
                }
                .disabled(!enableProtonPass)

                Picker("Auto-Clear Copied Secrets", selection: $clipboardClearSeconds) {
                    Text("15 seconds").tag(15)
                    Text("30 seconds (Default)").tag(30)
                    Text("60 seconds").tag(60)
                    Text("Never").tag(0)
                }
                .disabled(!enableProtonPass)
            } header: {
                SettingsSectionTitle("Behavior & Security")
            } footer: {
                Text("Keeping the notch open after copying lets you paste your email/username, then immediately click Password and TOTP without re-searching or losing focus. Copied secrets are restricted to this Mac (no Universal Clipboard Handoff) and marked concealed so clipboard managers ignore them.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section {
                HStack {
                    Text("Detected pass-cli")
                    Spacer()
                    if let path = manager.detectedCLIPath {
                        Text(path)
                            .font(.system(.caption, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    } else {
                        Text("Not detected")
                            .foregroundStyle(.secondary)
                    }
                }

                TextField("Custom pass-cli Path (Optional)", text: $customCLIPath, prompt: Text("/opt/homebrew/bin/pass-cli"))
                    .textFieldStyle(.roundedBorder)
            } header: {
                SettingsSectionTitle("CLI Binary")
            }

            Section {
                NotchShortcutRecorder("Open Proton Pass", name: .openProtonPass)
            } header: {
                SettingsSectionTitle("Keyboard Shortcut")
            }
        }
        .navigationTitle("Proton Pass")
        .alert(
            "Couldn't Sign Out",
            isPresented: Binding(
                get: { manager.signOutError != nil },
                set: { if !$0 { manager.signOutError = nil } }
            ),
            presenting: manager.signOutError
        ) { _ in
            Button("Sign Out Anyway", role: .destructive) {
                manager.logout(force: true)
            }
            Button("Cancel", role: .cancel) {}
        } message: { error in
            Text("\(error)\n\nYou're still signed in. Signing out anyway removes the session from this Mac, but it may stay active on Proton's servers.")
        }
    }

    private func submitUnlock() {
        let code = unlockCode
        guard !code.isEmpty else { return }
        unlockCode = ""
        manager.unlockSession(code: code)
    }
}
