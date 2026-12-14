import AppKit
import Foundation
import Observation
import OrviosCore
import OrviosNotch
import SwiftUI

/// First-class orvios utility that hosts the integrated dynamic notch experience
/// (media, shelf, Maccy, AI Usage, omnia, Proton Pass, calendar, mirror, and HUDs).
@MainActor
@Observable
public final class NotchUtility: OrviosUtility {
    private static let enabledKey = "orvios.utility.notch.enabled"

    public let descriptor = UtilityDescriptor(
        id: "notch",
        name: "Notch",
        shortName: "Notch",
        subtitle: "Dynamic notch overlay, media, shelf, omnia & HUDs",
        symbolName: "macbook.gen2"
    )

    public let requiresAccessibilityPermission = false
    public var onStateChange: (() -> Void)?

    private let defaults: UserDefaults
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
    @Environment(AppPreferences.self) private var preferences
    let openSettings: () -> Void

    private let columns = [
        GridItem(.flexible(), spacing: 6),
        GridItem(.flexible(), spacing: 6)
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: utility.descriptor.symbolName)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(utility.isEnabled ? Color.accentColor : .secondary)

                VStack(alignment: .leading, spacing: 1) {
                    Text("Notch")
                        .font(.system(size: 13, weight: .semibold))
                    Text(utility.isEnabled ? "Active inside orvios" : "Disabled")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Toggle("", isOn: $utility.isEnabled)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
            }

            if utility.isEnabled {
                HStack(spacing: 6) {
                    Button {
                        NotificationCenter.default.post(name: .orviosRequestDismissPopover, object: nil)
                        NotchController.shared.toggleNotch()
                    } label: {
                        Label("Toggle Notch", systemImage: "rectangle.topthird.inset.filled")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }

                let tabs = NotchController.shared.availableQuickTabs
                if !tabs.isEmpty {
                    LazyVGrid(columns: columns, spacing: 6) {
                        ForEach(tabs) { tab in
                            Button {
                                NotificationCenter.default.post(name: .orviosRequestDismissPopover, object: nil)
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
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .fill(Color.primary.opacity(0.06))
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }

            Divider()

            Toggle(
                "Show in Menu Bar",
                isOn: Binding(
                    get: { preferences.isUtilityEffectivelyPinned(utility.id) },
                    set: { preferences.setUtilityPinned($0, id: utility.id) }
                )
            )
            .font(.system(size: 11.5))
            .toggleStyle(.switch)
            .controlSize(.mini)

            HStack {
                Button("Onboarding…") {
                    NotificationCenter.default.post(name: .orviosRequestDismissPopover, object: nil)
                    NotchController.shared.showOnboarding()
                }
                .buttonStyle(.plain)
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)

                Spacer()

                Button("Settings…") {
                    openSettings()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
        .padding(12)
        .frame(width: 268)
    }
}
