import AppKit
import Foundation
import DieuthynoCore
import SwiftUI

public extension Notification.Name {
    /// Posted by a utility when it needs any open dieuthyno menu bar popover to dismiss immediately
    /// (for example, before triggering an external popup like Maccy or focusing a floating note).
    static let dieuthynoRequestDismissPopover = Notification.Name("dieuthyno.requestDismissPopover")
}

@MainActor
public protocol DieuthynoUtility: AnyObject {
    var descriptor: UtilityDescriptor { get }
    var isEnabled: Bool { get set }
    var healthState: UtilityHealthState { get }
    var requiresAccessibilityPermission: Bool { get }
    var onStateChange: (() -> Void)? { get set }

    /// Optional compact text displayed next to the utility's icon when pinned to the menu bar
    /// (e.g. `"342 Mbps"` or `"80%"`). Return `nil` for icon-only presentation.
    var menuBarTitle: String? { get }

    /// Optional SF Symbol name override when pinned to the menu bar. Defaults to `descriptor.symbolName`.
    var menuBarSymbolName: String { get }

    /// Optional custom template `NSImage` override when pinned to the menu bar (e.g. a monochrome team crest).
    /// Return `nil` to fall back to `menuBarSymbolName`.
    var menuBarImage: NSImage? { get }

    /// Stable cache key describing `menuBarImage` so the status bar only updates when the image changes.
    var menuBarImageKey: String? { get }

    /// When `true`, clicking the utility's tile or pinned menu bar icon triggers `performDirectAction()`
    /// immediately instead of opening its popover (right-click or Option-click still opens controls).
    var prefersDirectTileAction: Bool { get }

    /// Concise status description displayed in the Notch bridge and summary views.
    var statusLine: String { get }

    /// Optional badge text displayed in the Notch bridge (defaults to `menuBarTitle`).
    var bridgeBadgeText: String? { get }

    /// Optional label for the utility's primary quick action in the Notch bridge (e.g. `"Run"`, `"Top Up"`).
    var directActionLabel: String? { get }

    /// Indicates whether the utility is currently performing an asynchronous operation.
    var isBusy: Bool { get }

    /// Optional callback for emitting transient closed-notch HUD toast events.
    var onHUDEvent: ((DieuthynoBridgeHUDEvent) -> Void)? { get set }

    /// Global shortcuts this utility owns, in the order its settings page shows them. They stay
    /// listed while unassigned or while the utility is off, so the Shortcuts page can edit them.
    var settingsShortcuts: [UtilityShortcut] { get }

    func start()
    func stop()
    func toggle()
    func refreshPermissions()
    func performDirectAction()
    func performBridgeDirectAction()
    func setMenuBarPinned(_ pinned: Bool)
    func makeBridgeSummary() -> DieuthynoBridgeUtilitySummary

    func makePopoverView(openSettings: @escaping () -> Void) -> AnyView
    func makeSettingsView() -> AnyView
}

public extension DieuthynoUtility {
    var id: String { descriptor.id }
    var menuBarTitle: String? { nil }
    var menuBarSymbolName: String { descriptor.symbolName }
    var menuBarImage: NSImage? { nil }
    var menuBarImageKey: String? { nil }
    var prefersDirectTileAction: Bool { false }
    var statusLine: String { healthState.statusLabel }
    var bridgeBadgeText: String? { menuBarTitle }
    var directActionLabel: String? {
        (prefersDirectTileAction && isEnabled) ? "Open" : nil
    }
    var isBusy: Bool { false }
    var settingsShortcuts: [UtilityShortcut] { [] }
    var onHUDEvent: ((DieuthynoBridgeHUDEvent) -> Void)? {
        get { nil }
        set {}
    }

    func toggle() {
        isEnabled.toggle()
    }

    func performDirectAction() {}

    func performBridgeDirectAction() {
        performDirectAction()
    }

    func setMenuBarPinned(_ pinned: Bool) {}

    func makeBridgeSummary() -> DieuthynoBridgeUtilitySummary {
        let mappedHealth: DieuthynoBridgeHealth
        switch healthState {
        case .active:
            mappedHealth = .active
        case .disabled:
            mappedHealth = .disabled
        case .needsPermission:
            mappedHealth = .needsPermission
        case .error:
            mappedHealth = .error
        }

        return DieuthynoBridgeUtilitySummary(
            id: id,
            name: descriptor.name,
            shortName: descriptor.shortName,
            symbolName: menuBarSymbolName,
            isEnabled: isEnabled,
            health: mappedHealth,
            healthLabel: healthState.statusLabel,
            statusText: statusLine,
            badgeText: bridgeBadgeText,
            directActionLabel: directActionLabel,
            canToggle: true,
            isBusy: isBusy
        )
    }
}
