import AppKit
import Foundation
import IOKit
import DieuthynoCore

/// Zero-permission, event-driven detector for connected external mice via IORegistry.
///
/// Uses `IOServiceGetMatchingServices` and `IONotificationPort` (read-only IORegistry metadata)
/// rather than `IOHIDManagerOpen`, so it never triggers an Input Monitoring prompt and causes
/// zero background wakeups at idle.
/// Must be created, started, and stopped on the main thread.
public final class MouseDeviceMonitor {
    public var onDevicesChanged: (([ConnectedMouseDevice]) -> Void)?

    private var notificationPort: IONotificationPortRef?
    private var notificationRunLoopSource: CFRunLoopSource?
    private var matchedIterator: io_iterator_t = 0
    private var terminatedIterator: io_iterator_t = 0
    private var wakeObserver: NSObjectProtocol?
    private var lastDevices: [ConnectedMouseDevice] = []

    public init() {}

    deinit {
        stop()
    }

    public func start() {
        assert(Thread.isMainThread, "MouseDeviceMonitor.start() must be called on the main thread.")
        guard notificationPort == nil else { return }

        if let port = IONotificationPortCreate(kIOMainPortDefault) {
            notificationPort = port
            let source = IONotificationPortGetRunLoopSource(port).takeUnretainedValue()
            notificationRunLoopSource = source
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)

            let context = Unmanaged.passUnretained(self).toOpaque()

            if let matchDict = Self.mouseMatchingDictionary() {
                var iter: io_iterator_t = 0
                let status = IOServiceAddMatchingNotification(
                    port,
                    kIOMatchedNotification,
                    matchDict,
                    Self.deviceNotificationCallback,
                    context,
                    &iter
                )
                if status == KERN_SUCCESS {
                    matchedIterator = iter
                    Self.drainIterator(iter)
                }
            }

            if let termDict = Self.mouseMatchingDictionary() {
                var iter: io_iterator_t = 0
                let status = IOServiceAddMatchingNotification(
                    port,
                    kIOTerminatedNotification,
                    termDict,
                    Self.deviceNotificationCallback,
                    context,
                    &iter
                )
                if status == KERN_SUCCESS {
                    terminatedIterator = iter
                    Self.drainIterator(iter)
                }
            }
        }

        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.refresh(forceNotify: false)
        }

        refresh(forceNotify: true)
    }

    public func stop() {
        if let source = notificationRunLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            notificationRunLoopSource = nil
        }
        if matchedIterator != 0 {
            IOObjectRelease(matchedIterator)
            matchedIterator = 0
        }
        if terminatedIterator != 0 {
            IOObjectRelease(terminatedIterator)
            terminatedIterator = 0
        }
        if let port = notificationPort {
            IONotificationPortDestroy(port)
            notificationPort = nil
        }
        if let wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver)
            self.wakeObserver = nil
        }
    }

    @discardableResult
    public func refresh(forceNotify: Bool = false) -> [ConnectedMouseDevice] {
        let devices = Self.enumerateConnectedExternalMice()
        if forceNotify || devices != lastDevices {
            lastDevices = devices
            onDevicesChanged?(devices)
        }
        return devices
    }

    /// Reads connected external HID pointing devices directly from IORegistry.
    public static func enumerateConnectedExternalMice() -> [ConnectedMouseDevice] {
        guard let matching = IOServiceMatching("IOHIDDevice") else {
            return []
        }

        var iterator: io_iterator_t = 0
        let status = IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator)
        guard status == KERN_SUCCESS, iterator != 0 else {
            return []
        }
        defer { IOObjectRelease(iterator) }

        var results: [ConnectedMouseDevice] = []
        var seenIDs = Set<String>()

        while true {
            let service = IOIteratorNext(iterator)
            guard service != 0 else { break }
            defer { IOObjectRelease(service) }

            guard isMouseDevice(service) else { continue }

            let isBuiltIn = (readProperty(service, key: "Built-In") as? Bool) ?? false
            if isBuiltIn {
                continue
            }

            let product = (readProperty(service, key: "Product") as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let manufacturer = (readProperty(service, key: "Manufacturer") as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let transport = (readProperty(service, key: "Transport") as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines)

            // Exclude Apple's internal/external multitouch trackpads that sometimes report a mouse usage pair.
            let lowerProduct = (product ?? "").lowercased()
            if lowerProduct.contains("trackpad") {
                continue
            }

            let vendorID = (readProperty(service, key: "VendorID") as? NSNumber)?.intValue ?? 0
            let productID = (readProperty(service, key: "ProductID") as? NSNumber)?.intValue ?? 0
            let locationID = (readProperty(service, key: "LocationID") as? NSNumber)?.intValue ?? 0
            let serial = (readProperty(service, key: "SerialNumber") as? String) ?? ""

            let name = (product?.isEmpty == false ? product! : "External Mouse")
            let stableID = "\(vendorID):\(productID):\(locationID):\(serial):\(name)"
            guard seenIDs.insert(stableID).inserted else { continue }

            results.append(
                ConnectedMouseDevice(
                    id: stableID,
                    name: name,
                    manufacturer: manufacturer?.isEmpty == true ? nil : manufacturer,
                    transport: transport?.isEmpty == true ? nil : transport,
                    isBuiltIn: false
                )
            )
        }

        return results.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// Builds an IORegistry matching dictionary restricted to HID mouse devices
    /// (Generic Desktop 0x01 / Mouse 0x02) so unrelated HID devices never wake this monitor.
    private static func mouseMatchingDictionary() -> CFMutableDictionary? {
        guard let raw = IOServiceMatching("IOHIDDevice") else {
            return nil
        }
        let dict = raw as NSMutableDictionary
        dict["IOPropertyMatch"] = [
            "PrimaryUsagePage": 1,
            "PrimaryUsage": 2
        ]
        return dict as CFMutableDictionary
    }

    private static func isMouseDevice(_ service: io_service_t) -> Bool {
        // Generic Desktop (0x01) / Mouse (0x02)
        if let usagePage = (readProperty(service, key: "PrimaryUsagePage") as? NSNumber)?.intValue,
           let usage = (readProperty(service, key: "PrimaryUsage") as? NSNumber)?.intValue,
           usagePage == 1 && usage == 2 {
            return true
        }

        if let pairs = readProperty(service, key: "DeviceUsagePairs") as? [[String: Any]] {
            for pair in pairs {
                let page = (pair["DeviceUsagePage"] as? NSNumber)?.intValue
                let usage = (pair["DeviceUsage"] as? NSNumber)?.intValue
                if page == 1 && usage == 2 {
                    return true
                }
            }
        }

        return false
    }

    private static func readProperty(_ service: io_service_t, key: String) -> Any? {
        IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue()
    }

    private static func drainIterator(_ iterator: io_iterator_t) {
        while true {
            let service = IOIteratorNext(iterator)
            guard service != 0 else { break }
            IOObjectRelease(service)
        }
    }

    private static let deviceNotificationCallback: IOServiceMatchingCallback = { refCon, iterator in
        MouseDeviceMonitor.drainIterator(iterator)
        guard let refCon else { return }
        let monitor = Unmanaged<MouseDeviceMonitor>.fromOpaque(refCon).takeUnretainedValue()
        DispatchQueue.main.async { [weak monitor] in
            monitor?.refresh(forceNotify: false)
        }
    }
}
