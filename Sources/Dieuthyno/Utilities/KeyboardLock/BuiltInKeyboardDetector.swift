import Foundation
import IOKit
import DieuthynoCore

/// Zero-permission, read-only IORegistry inspector that detects built-in vs external keyboards
/// and collects their keyboard type IDs for `.builtInOnly` scope filtering.
public enum BuiltInKeyboardDetector {
    /// Captures a point-in-time snapshot of connected built-in and external keyboard hardware.
    public static func snapshot() -> KeyboardHardwareSnapshot {
        var hasBuiltIn = false
        var hasExternal = false
        var builtInTypeIDs: Set<Int64> = []
        var externalTypeIDs: Set<Int64> = []

        inspectServices(
            matchingClass: "IOHIDDevice",
            hasBuiltIn: &hasBuiltIn,
            hasExternal: &hasExternal,
            builtInTypeIDs: &builtInTypeIDs,
            externalTypeIDs: &externalTypeIDs
        )

        inspectServices(
            matchingClass: "IOHIDEventService",
            hasBuiltIn: &hasBuiltIn,
            hasExternal: &hasExternal,
            builtInTypeIDs: &builtInTypeIDs,
            externalTypeIDs: &externalTypeIDs
        )

        return KeyboardHardwareSnapshot(
            hasBuiltInKeyboard: hasBuiltIn,
            hasExternalKeyboard: hasExternal,
            builtInKeyboardTypeIDs: builtInTypeIDs,
            externalKeyboardTypeIDs: externalTypeIDs
        )
    }

    private static func inspectServices(
        matchingClass: String,
        hasBuiltIn: inout Bool,
        hasExternal: inout Bool,
        builtInTypeIDs: inout Set<Int64>,
        externalTypeIDs: inout Set<Int64>
    ) {
        guard let matching = IOServiceMatching(matchingClass) else {
            return
        }

        var iterator: io_iterator_t = 0
        let status = IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator)
        guard status == KERN_SUCCESS, iterator != 0 else {
            return
        }
        defer { IOObjectRelease(iterator) }

        while true {
            let service = IOIteratorNext(iterator)
            guard service != 0 else { break }
            defer { IOObjectRelease(service) }

            guard isKeyboardService(service) else { continue }

            let builtIn = isBuiltInService(service)
            let keyboardTypeID = readKeyboardTypeID(service)

            if builtIn {
                hasBuiltIn = true
                if let keyboardTypeID, keyboardTypeID > 0 {
                    builtInTypeIDs.insert(keyboardTypeID)
                }
            } else {
                hasExternal = true
                if let keyboardTypeID, keyboardTypeID > 0 {
                    externalTypeIDs.insert(keyboardTypeID)
                }
            }
        }
    }

    private static func isKeyboardService(_ service: io_service_t) -> Bool {
        // HID Generic Desktop (0x01) / Keyboard (0x06) or Keypad (0x07).
        if let usagePage = (readProperty(service, key: "PrimaryUsagePage") as? NSNumber)?.intValue,
           let usage = (readProperty(service, key: "PrimaryUsage") as? NSNumber)?.intValue,
           usagePage == 1 && (usage == 6 || usage == 7) {
            return true
        }

        if let pairs = readProperty(service, key: "DeviceUsagePairs") as? [[String: Any]] {
            for pair in pairs {
                let page = (pair["DeviceUsagePage"] as? NSNumber)?.intValue
                let usage = (pair["DeviceUsage"] as? NSNumber)?.intValue
                if page == 1 && (usage == 6 || usage == 7) {
                    return true
                }
            }
        }

        // AppleHIDKeyboardEventDriverV2 / IOHIDEventService entries may expose SubinterfaceID / KeyboardType.
        if let typeID = readKeyboardTypeID(service), typeID > 0 {
            let product = ((readProperty(service, key: "Product") as? String) ?? "").lowercased()
            if !product.contains("trackpad") || product.contains("keyboard") {
                return true
            }
        }

        return false
    }

    private static func isBuiltInService(_ service: io_service_t) -> Bool {
        if let builtIn = readProperty(service, key: "Built-In") as? Bool, builtIn {
            return true
        }
        if let builtInNum = readProperty(service, key: "Built-In") as? NSNumber, builtInNum.boolValue {
            return true
        }

        let product = ((readProperty(service, key: "Product") as? String) ?? "").lowercased()
        if product.contains("apple internal") || product.contains("internal keyboard") {
            return true
        }

        let transport = ((readProperty(service, key: "Transport") as? String) ?? "").lowercased()
        if transport == "spi" || transport == "fifo" {
            return true
        }

        return false
    }

    private static func readKeyboardTypeID(_ service: io_service_t) -> Int64? {
        // Prefer `KeyboardType` because `CGEventField.keyboardEventKeyboardType` reports the HID
        // service's KeyboardType (e.g. ANSI/ISO/JIS/internal ID), falling back to `SubinterfaceID`
        // only when `KeyboardType` is absent.
        if let keyboardType = (readProperty(service, key: "KeyboardType") as? NSNumber)?.int64Value,
           keyboardType > 0 {
            return keyboardType
        }
        if let subinterface = (readProperty(service, key: "SubinterfaceID") as? NSNumber)?.int64Value,
           subinterface > 0 {
            return subinterface
        }
        return nil
    }

    private static func readProperty(_ service: io_service_t, key: String) -> Any? {
        IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue()
    }
}
