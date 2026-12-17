import AppKit
import DieuthynoCore
import Observation
import SwiftUI

/// Shared observable controller for toggling the macOS System & App Protection Override
/// menu bar transparency indicator (`AX_TRANSPARENCY_INDICATOR`).
@MainActor
@Observable
public final class ProtectionIndicatorController {
    public static let shared = ProtectionIndicatorController()

    public private(set) var isHidden: Bool
    public private(set) var isBusy: Bool = false
    public private(set) var needsRestart: Bool = false
    public private(set) var lastErrorMessage: String?

    @ObservationIgnored
    private let initialStateAtLaunch: Bool

    private init() {
        let current = SystemToggleExecutor.isProtectionOverrideIndicatorHidden()
        self.initialStateAtLaunch = current
        self.isHidden = current
    }

    public func refresh() {
        let current = SystemToggleExecutor.isProtectionOverrideIndicatorHidden()
        isHidden = current
        needsRestart = (current != initialStateAtLaunch)
    }

    @discardableResult
    public func setHidden(_ hidden: Bool) async -> Bool {
        guard !isBusy else { return false }
        lastErrorMessage = nil
        isBusy = true
        defer { isBusy = false }

        do {
            try await SystemToggleExecutor.setProtectionOverrideIndicatorHidden(hidden)
            let actual = SystemToggleExecutor.isProtectionOverrideIndicatorHidden()
            isHidden = actual
            needsRestart = (actual != initialStateAtLaunch)
            return actual == hidden
        } catch let error as PrivilegedScriptError {
            refresh()
            if case .authorizationCancelled = error {
                return false
            }
            lastErrorMessage = error.localizedDescription
            return false
        } catch {
            refresh()
            lastErrorMessage = error.localizedDescription
            return false
        }
    }
}

/// Reusable grouped-Form section for hiding/restoring the macOS System & App Protection
/// Override menu bar pill, surfaced in both Quick System Toggles and Menu Bar Hider settings.
public struct ProtectionIndicatorSettingsSection: View {
    private let controller: ProtectionIndicatorController
    @State private var copiedCommand = false

    public init(controller: ProtectionIndicatorController = .shared) {
        self.controller = controller
    }

    public var body: some View {
        Section("macOS Protection Override Indicator") {
            HStack(spacing: 10) {
                Toggle(
                    isOn: Binding(
                        get: { controller.isHidden },
                        set: { newValue in
                            Task {
                                _ = await controller.setHidden(newValue)
                            }
                        }
                    )
                ) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Hide Protection Override Menu Bar Icon")
                        Text("Disables the blue stacked-layers/cursor menu bar pill shown when macOS Accessibility or automation utilities are active.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .disabled(controller.isBusy)

                if controller.isBusy {
                    ProgressView()
                        .controlSize(.small)
                }
            }

            if controller.needsRestart {
                HStack(spacing: 8) {
                    Image(systemName: "arrow.triangle.2.circlepath.circle.fill")
                        .foregroundStyle(.orange)
                    Text("Restart your Mac for this change to take effect.")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }

            if let errorMessage = controller.lastErrorMessage {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text(errorMessage)
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }

            HStack(spacing: 8) {
                Text("Writes the TCC `AX_TRANSPARENCY_INDICATOR` feature flag (requires administrator approval and a Mac restart). Underlying app permissions stay intact.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                Spacer(minLength: 8)

                Button(copiedCommand ? "Copied" : "Copy Command") {
                    let command = ProtectionIndicatorFlag.terminalCommand(hideIndicator: !controller.isHidden)
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(command, forType: .string)
                    copiedCommand = true
                    Task {
                        try? await Task.sleep(for: .seconds(1.8))
                        copiedCommand = false
                    }
                }
                .controlSize(.small)
            }
        }
        .onAppear {
            controller.refresh()
        }
    }
}
