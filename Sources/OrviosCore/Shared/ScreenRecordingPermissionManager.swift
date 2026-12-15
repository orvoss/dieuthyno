import AppKit
import CoreGraphics
import Foundation
import Observation

/// Shared Screen Recording permission coordinator across ScreenCaptureTools, WindowSwitcher, and MenuBarHider.
@MainActor
@Observable
public final class ScreenRecordingPermissionManager {
    public static let shared = ScreenRecordingPermissionManager()

    public private(set) var isGranted: Bool

    private init() {
        self.isGranted = CGPreflightScreenCaptureAccess()
    }

    /// Non-isolated fast check safe to call from background capture queues before touching `SCShareableContent`.
    public nonisolated static func preflight() -> Bool {
        CGPreflightScreenCaptureAccess()
    }

    @discardableResult
    public func refresh() -> Bool {
        let granted = CGPreflightScreenCaptureAccess()
        if granted != isGranted {
            isGranted = granted
        }
        return granted
    }

    @discardableResult
    public func requestAccess(openSettingsIfDenied: Bool = false) -> Bool {
        let granted = CGRequestScreenCaptureAccess() || CGPreflightScreenCaptureAccess()
        isGranted = granted
        if !granted && openSettingsIfDenied {
            openSystemSettings()
        }
        return granted
    }

    public func openSystemSettings() {
        let urls = [
            "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture",
            "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_ScreenCapture"
        ]
        for raw in urls {
            if let url = URL(string: raw), NSWorkspace.shared.open(url) {
                return
            }
        }
    }
}
