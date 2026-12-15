import Foundation
import Observation
import ServiceManagement

@MainActor
@Observable
public final class LaunchAtLoginManager {
    public private(set) var isEnabled: Bool = false
    public private(set) var statusDescription: String = ""
    public private(set) var lastErrorMessage: String?

    public init() {
        refresh()
    }

    public func refresh() {
        let status = SMAppService.mainApp.status
        switch status {
        case .enabled:
            isEnabled = true
            statusDescription = "dieuthyno will launch automatically when you sign in."
        case .requiresApproval:
            isEnabled = false
            statusDescription = "Approve dieuthyno in System Settings → General → Login Items."
        case .notRegistered:
            isEnabled = false
            statusDescription = "Launch dieuthyno automatically when you log in to macOS."
        case .notFound:
            isEnabled = false
            statusDescription = "Run the packaged dieuthyno.app bundle to enable Launch at Login."
        @unknown default:
            isEnabled = false
            statusDescription = ""
        }
    }

    public func setEnabled(_ enabled: Bool) {
        lastErrorMessage = nil
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            lastErrorMessage = error.localizedDescription
        }
        refresh()
    }
}
