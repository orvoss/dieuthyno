import Foundation

/// Persisted user configuration for Bluetooth Mic Lock & Audio Quick-Switch.
public struct AudioControlConfiguration: Equatable, Codable, Sendable {
    public var isEnabled: Bool
    public var preventBluetoothMicHijack: Bool
    /// Preferred input device UID to restore when a Bluetooth headset connects.
    /// `nil` means automatic (prefer built-in mic, then USB/hardware mic).
    public var preferredInputDeviceUID: String?
    public var preferredInputDeviceName: String?
    /// When `true`, also switches back to `preferredInputDeviceUID` whenever it is connected,
    /// even if the active input wasn't Bluetooth.
    public var enforcePreferredInputWhenAvailable: Bool
    public var muteOutputOnSleep: Bool
    public var muteOutputOnHeadphonesUnplug: Bool
    public var micMuteShortcut: GlobalHotkey?
    public var showStatusInMenuBarWhenPinned: Bool

    public init(
        isEnabled: Bool = true,
        preventBluetoothMicHijack: Bool = true,
        preferredInputDeviceUID: String? = nil,
        preferredInputDeviceName: String? = nil,
        enforcePreferredInputWhenAvailable: Bool = false,
        muteOutputOnSleep: Bool = false,
        muteOutputOnHeadphonesUnplug: Bool = false,
        micMuteShortcut: GlobalHotkey? = nil,
        showStatusInMenuBarWhenPinned: Bool = true
    ) {
        self.isEnabled = isEnabled
        self.preventBluetoothMicHijack = preventBluetoothMicHijack
        self.preferredInputDeviceUID = preferredInputDeviceUID?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        self.preferredInputDeviceName = preferredInputDeviceName?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        self.enforcePreferredInputWhenAvailable = enforcePreferredInputWhenAvailable
        self.muteOutputOnSleep = muteOutputOnSleep
        self.muteOutputOnHeadphonesUnplug = muteOutputOnHeadphonesUnplug
        self.micMuteShortcut = micMuteShortcut
        self.showStatusInMenuBarWhenPinned = showStatusInMenuBarWhenPinned
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.isEnabled = try container.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
        self.preventBluetoothMicHijack = try container.decodeIfPresent(Bool.self, forKey: .preventBluetoothMicHijack) ?? true
        self.preferredInputDeviceUID = try container.decodeIfPresent(String.self, forKey: .preferredInputDeviceUID)?.nilIfEmpty
        self.preferredInputDeviceName = try container.decodeIfPresent(String.self, forKey: .preferredInputDeviceName)?.nilIfEmpty
        self.enforcePreferredInputWhenAvailable = try container.decodeIfPresent(Bool.self, forKey: .enforcePreferredInputWhenAvailable) ?? false
        self.muteOutputOnSleep = try container.decodeIfPresent(Bool.self, forKey: .muteOutputOnSleep) ?? false
        self.muteOutputOnHeadphonesUnplug = try container.decodeIfPresent(Bool.self, forKey: .muteOutputOnHeadphonesUnplug) ?? false
        self.micMuteShortcut = try container.decodeIfPresent(GlobalHotkey.self, forKey: .micMuteShortcut)
        self.showStatusInMenuBarWhenPinned = try container.decodeIfPresent(Bool.self, forKey: .showStatusInMenuBarWhenPinned) ?? true
    }
}

private extension String {
    var nilIfEmpty: String? {
        isEmpty ? nil : self
    }
}
