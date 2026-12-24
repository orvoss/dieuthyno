import AppKit
import Foundation
import Observation
import DieuthynoCore
import DieuthynoNotch
import SwiftUI

/// First-class dieuthyno utility that hosts the integrated dynamic notch experience
/// (media, shelf, Maccy, AI Usage, omnia, Proton Pass, calendar, mirror, and HUDs).
@MainActor
@Observable
public final class NotchUtility: DieuthynoUtility {
    private static let enabledKey = "dieuthyno.utility.notch.enabled"

    public let descriptor = UtilityDescriptor(
        id: "notch",
        name: "Notch",
        shortName: "Notch",
        subtitle: "Dynamic notch overlay, media, shelf, omnia & HUDs",
        symbolName: "macbook.gen2"
    )

    public let requiresAccessibilityPermission = false
    public var onStateChange: (() -> Void)?

    @ObservationIgnored
    private let defaults: UserDefaults
    @ObservationIgnored
    private var hasStarted = false

    public var isEnabled: Bool {
        didSet {
            guard isEnabled != oldValue else { return }
            defaults.set(isEnabled, forKey: Self.enabledKey)
            if hasStarted {
                if isEnabled {
                    NotchController.shared.start()
                } else {
                    NotchController.shared.stop()
                }
            }
            onStateChange?()
        }
    }

    public var healthState: UtilityHealthState {
        isEnabled ? .active : .disabled
    }

    public var statusLine: String {
        isEnabled ? "Active" : "Off"
    }

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if defaults.object(forKey: Self.enabledKey) == nil {
            self.isEnabled = true
        } else {
            self.isEnabled = defaults.bool(forKey: Self.enabledKey)
        }
    }

    public func start() {
        hasStarted = true
        if isEnabled {
            NotchController.shared.start()
        }
    }

    public func stop() {
        hasStarted = false
        NotchController.shared.stop()
    }

    public func refreshPermissions() {}

    public func performDirectAction() {
        guard isEnabled else {
            isEnabled = true
            return
        }
        NotchController.shared.toggleNotch()
    }

    public func makePopoverView(openSettings: @escaping () -> Void) -> AnyView {
        AnyView(NotchUtilityPopoverView(utility: self, openSettings: openSettings))
    }

    public func makeSettingsView() -> AnyView {
        AnyView(NotchSettingsDetailView(tab: .general))
    }
}

private struct NotchUtilityPopoverView: View {
    @Bindable var utility: NotchUtility
    let openSettings: () -> Void

    private let columns = [
        GridItem(.flexible(), spacing: 6),
        GridItem(.flexible(), spacing: 6)
    ]

    var body: some View {
        UtilityPopoverShell(
            title: "Notch",
            subtitle: utility.isEnabled ? "Active inside dieuthyno" : "Disabled",
            symbolName: utility.descriptor.symbolName,
            tint: utility.isEnabled ? utility.descriptor.category.tint : .secondary,
            isEnabled: $utility.isEnabled,
            width: DieuthynoMetrics.popoverWidth,
            openSettings: openSettings
        ) {
            if utility.isEnabled {
                VStack(alignment: .leading, spacing: 10) {
                    Button {
                        NotificationCenter.default.post(name: .dieuthynoRequestDismissPopover, object: nil)
                        NotchController.shared.toggleNotch()
                    } label: {
                        Label("Toggle Notch", systemImage: "rectangle.topthird.inset.filled")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)

                    let tabs = NotchController.shared.availableQuickTabs
                    if !tabs.isEmpty {
                        LazyVGrid(columns: columns, spacing: 6) {
                            ForEach(tabs) { tab in
                                Button {
                                    NotificationCenter.default.post(name: .dieuthynoRequestDismissPopover, object: nil)
                                    NotchController.shared.openNotch(tab: tab)
                                } label: {
                                    HStack(spacing: 5) {
                                        Image(systemName: tab.symbolName)
                                            .font(.system(size: 11, weight: .medium))
                                        Text(tab.title)
                                            .font(.system(size: 11.5, weight: .medium))
                                            .lineLimit(1)
                                        Spacer(minLength: 0)
                                    }
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 5)
                                    .background(
                                        RoundedRectangle(cornerRadius: DieuthynoMetrics.innerCornerRadius, style: .continuous)
                                            .fill(DieuthynoSurface.subtleFill)
                                    )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
            } else {
                Text("Turn on Notch to show the dynamic notch overlay.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
            }
        }
    }
}
