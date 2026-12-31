//
//  OmniaSettingsTab.swift
//  boringNotch
//

import Defaults
import DieuthynoCore
import SwiftUI

struct OmniaSettings: View {
    @ObservedObject var manager = OmniaManager.shared
    @Default(.enableOmnia) var enableOmnia
    @Default(.omniaHomeserverURL) var homeserverURL
    @Default(.omniaDefaultFilter) var defaultFilter
    @Default(.omniaMarkReadOnReply) var markReadOnReply
    @Default(.omniaMarkReadOnCopyCode) var markReadOnCopyCode
    @Default(.omniaClosedNotchMode) var closedNotchMode
    @Default(.omniaSneakPeekEnabled) var sneakPeekEnabled
    @Default(.omniaHidePreviewText) var hidePreviewText
    @Default(.omniaShow2FABanner) var show2FABanner
    @Default(.omniaShowCallAlerts) var showCallAlerts
    @Default(.closedNotchDefaultView) var closedNotchDefaultView

    @State private var useAccessToken: Bool = false
    @State private var username: String = ""
    @State private var password: String = ""
    @State private var accessToken: String = ""
    @State private var isAuthenticating: Bool = false
    @State private var authError: String? = nil

    var body: some View {
        Form {
            Section {
                Defaults.Toggle(key: .enableOmnia) {
                    Text("Enable omnia Tab")
                }

                if manager.isSignedIn {
                    HStack {
                        Text("Signed-In Account")
                        Spacer()
                        Text(manager.signedInUserID ?? "")
                            .font(.system(.caption, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }

                    HStack {
                        Text("Homeserver")
                        Spacer()
                        Text(manager.homeserverURL)
                            .font(.system(.caption, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }

                    HStack {
                        Text("Connection Status")
                        Spacer()
                        if let error = manager.connectionError {
                            Text(error)
                                .font(.caption)
                                .foregroundStyle(.red)
                                .lineLimit(1)
                                .truncationMode(.tail)
                        } else if manager.isSyncing {
                            HStack(spacing: 5) {
                                Circle()
                                    .fill(Color.green)
                                    .frame(width: 7, height: 7)
                                Text(manager.hasCompletedInitialSync ? "Connected" : "Syncing…")
                                    .font(.caption)
                                    .foregroundStyle(.green)
                            }
                        } else {
                            Text("Disconnected")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }

                    HStack(spacing: 10) {
                        Button("Reconnect") {
                            manager.reconnect()
                        }
                        .disabled(!enableOmnia)

                        if manager.isOmniaAppInstalled {
                            Button("Open omnia") {
                                manager.openOmniaApp()
                            }
                        }

                        Spacer()

                        Button("Sign out", role: .destructive) {
                            Task {
                                await manager.signOut()
                            }
                        }
                    }
                } else {
                    TextField("Homeserver URL", text: $homeserverURL, prompt: Text("https://matrix.example.com"))
                        .textFieldStyle(.roundedBorder)

                    Picker("Sign-In Method", selection: $useAccessToken) {
                        Text("Password").tag(false)
                        Text("Access Token").tag(true)
                    }
                    .pickerStyle(.segmented)

                    if useAccessToken {
                        SecureField("Access Token", text: $accessToken, prompt: Text("Paste Matrix access token"))
                            .textFieldStyle(.roundedBorder)
                        Text("Password sign-in is recommended so the notch gets its own Matrix device ID. Reusing a token copied from omnia desktop shares its device queue and can disrupt call alerts, sync pokes, or encrypted messages.")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    } else {
                        TextField("Username", text: $username, prompt: Text("@user:server or username"))
                            .textFieldStyle(.roundedBorder)
                        SecureField("Password", text: $password, prompt: Text("Enter password"))
                            .textFieldStyle(.roundedBorder)
                    }

                    if let authError {
                        Text(authError)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }

                    HStack {
                        Button(useAccessToken ? "Sign in with token" : "Sign in") {
                            submitAuth()
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(isAuthenticating || !canSubmitAuth)

                        if isAuthenticating {
                            ProgressView()
                                .controlSize(.small)
                        }
                    }
                }
            } header: {
                SettingsSectionTitle("Account")
            } footer: {
                Text("Connect to your omnia homeserver to read and reply to bridged chats directly from the notch.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if !manager.bridgeIssues.isEmpty {
                Section {
                    ForEach(manager.bridgeIssues) { issue in
                        HStack(spacing: 8) {
                            if let network = issue.omniaNetwork {
                                OmniaNetworkBadgeView(network: network, size: 16, outlined: false)
                            } else {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .foregroundStyle(issue.severity == .error ? .red : .orange)
                            }
                            Text(issue.summary)
                                .font(.subheadline)
                            Spacer()
                            Text(issue.severity == .error ? "Error" : "Warning")
                                .font(.caption)
                                .foregroundStyle(issue.severity == .error ? .red : .orange)
                        }
                    }
                } header: {
                    SettingsSectionTitle("Bridge Health")
                }
            }

            Section {
                Picker("Default Filter", selection: $defaultFilter) {
                    ForEach(OmniaDefaultFilter.allCases, id: \.self) { filter in
                        Text(filter.displayName).tag(filter)
                    }
                }
                .disabled(!enableOmnia)

                Defaults.Toggle(key: .omniaMarkReadOnReply) {
                    Text("Mark Read on Reply")
                }
                .disabled(!enableOmnia)

                Defaults.Toggle(key: .omniaMarkReadOnCopyCode) {
                    Text("Mark Read on Copy Code")
                }
                .disabled(!enableOmnia)
            } header: {
                SettingsSectionTitle("Inbox")
            }

            Section {
                Picker("Closed-Notch Display", selection: $closedNotchMode) {
                    ForEach(OmniaClosedNotchMode.allCases, id: \.self) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                .disabled(!enableOmnia)

                if closedNotchMode == .unreadWhenIdle && closedNotchDefaultView != .automatic && closedNotchDefaultView != .omnia {
                    Text("Idle unread badge is overridden by Default View When Minimised (\(closedNotchDefaultView.displayName)) in General settings.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Defaults.Toggle(key: .omniaSneakPeekEnabled) {
                    Text("Incoming Message Sneak Peeks")
                }
                .disabled(!enableOmnia || closedNotchMode == .off)

                Defaults.Toggle(key: .omniaHidePreviewText) {
                    Text("Hide Message Preview Text")
                }
                .disabled(!enableOmnia || closedNotchMode == .off || !sneakPeekEnabled)

                Defaults.Toggle(key: .omniaShow2FABanner) {
                    Text("Verification Code Auto-Banner")
                }
                .disabled(!enableOmnia)

                Defaults.Toggle(key: .omniaShowCallAlerts) {
                    Text("Incoming Call Alerts")
                }
                .disabled(!enableOmnia)
            } header: {
                SettingsSectionTitle("Closed Notch")
            } footer: {
                Text("When Hide Message Preview Text is on, sneak peeks show the sender name without message text.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section {
                NotchShortcutRecorder("Open omnia in Notch", name: .openOmniaNotch)
            } header: {
                SettingsSectionTitle("Keyboard Shortcut")
            }
        }
        .navigationTitle("omnia")
    }

    private var canSubmitAuth: Bool {
        let trimmedURL = homeserverURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedURL.isEmpty else { return false }
        if useAccessToken {
            return !accessToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        return !username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !password.isEmpty
    }

    private func submitAuth() {
        authError = nil
        isAuthenticating = true
        let url = homeserverURL
        let user = username
        let pass = password
        let token = accessToken
        let usingToken = useAccessToken

        Task {
            do {
                if usingToken {
                    try await manager.signInWithToken(homeserverURL: url, accessToken: token)
                } else {
                    try await manager.signIn(homeserverURL: url, username: user, password: pass)
                }
                password = ""
                accessToken = ""
            } catch {
                authError = error.localizedDescription
            }
            isAuthenticating = false
        }
    }
}
