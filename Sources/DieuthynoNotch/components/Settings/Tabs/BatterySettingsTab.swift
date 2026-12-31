//
//  BatterySettingsTab.swift
//  boringNotch
//

import Defaults
import DieuthynoCore
import SwiftUI

struct Charge: View {
    var body: some View {
        Form {
            Section {
                Defaults.Toggle(key: .showBatteryIndicator) {
                    Text("Show Battery Indicator")
                }
                Defaults.Toggle(key: .showPowerStatusNotifications) {
                    Text("Show Power Status Notifications")
                }
            } header: {
                SettingsSectionTitle("General")
            }
            Section {
                Defaults.Toggle(key: .showBatteryPercentage) {
                    Text("Show Battery Percentage")
                }
                Defaults.Toggle(key: .showPowerStatusIcons) {
                    Text("Show Power Status Icons")
                }
            } header: {
                SettingsSectionTitle("Battery Information")
            }
            Section {
                Defaults.Toggle(key: .showDieuthynoInBatteryPopover) {
                    Text("Show Charge Limit Controls")
                }
            } header: {
                SettingsSectionTitle("Charge Limit")
            } footer: {
                Text("Shows Charge Limit controls, the limit marker, and Top Up to 100% inside the battery popover.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .onAppear {
            Task { @MainActor in
                await XPCHelperClient.shared.isAccessibilityAuthorized()
            }
        }
        .navigationTitle("Battery")
    }
}
