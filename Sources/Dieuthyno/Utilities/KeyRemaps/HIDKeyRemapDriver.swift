import CoreFoundation
import Darwin
import Foundation
import DieuthynoCore

/// Active backend used to apply hardware HID `UserKeyMapping` tables.
public enum HIDRemapBackend: String, Equatable, Sendable {
    case iokit
    case hidutil
    case unavailable

    public var displayName: String {
        switch self {
        case .iokit:
            return "IOKit HID"
        case .hidutil:
            return "hidutil"
        case .unavailable:
            return "Unavailable"
        }
    }
}

/// Result returned after applying or restoring hardware HID remaps.
public struct HIDKeyRemapApplyResult: Equatable, Sendable {
    public let backend: HIDRemapBackend
    public let matchedKeyboardCount: Int
    public let appliedKeyboardCount: Int
    public let detectedKeyboards: [KeyboardDeviceDescriptor]
    public let errorMessage: String?

    public init(
        backend: HIDRemapBackend,
        matchedKeyboardCount: Int,
        appliedKeyboardCount: Int,
        detectedKeyboards: [KeyboardDeviceDescriptor],
        errorMessage: String? = nil
    ) {
        self.backend = backend
        self.matchedKeyboardCount = matchedKeyboardCount
        self.appliedKeyboardCount = appliedKeyboardCount
        self.detectedKeyboards = detectedKeyboards
        self.errorMessage = errorMessage
    }
}

/// Hardware HID remapping driver using dynamically loaded IOKit `IOHIDEventSystemClient` /
/// `IOHIDServiceClient` symbols (`dlopen`/`dlsym`), with an automatic fallback to `/usr/bin/hidutil`.
///
/// Snapshots each keyboard service's original `UserKeyMapping` before modifying it and restores
/// original mappings cleanly when disabled, when changing keyboard scope, or on termination.
public final class HIDKeyRemapDriver: @unchecked Sendable {
    private static let ioKitFrameworkPath = "/System/Library/Frameworks/IOKit.framework/IOKit"
    private static let hidutilPath = "/usr/bin/hidutil"
    private static let activeAppliedMarkerKey = "dieuthyno.keyRemaps.activeHardwareMappings"

    private typealias CreateClientFn = @convention(c) (CFAllocator?) -> UnsafeMutableRawPointer?
    private typealias SetMatchingFn = @convention(c) (UnsafeMutableRawPointer, CFDictionary?) -> Void
    private typealias CopyServicesFn = @convention(c) (UnsafeMutableRawPointer) -> UnsafeMutableRawPointer?
    private typealias CopyPropertyFn = @convention(c) (UnsafeMutableRawPointer, CFString) -> UnsafeRawPointer?
    private typealias SetPropertyFn = @convention(c) (UnsafeMutableRawPointer, CFString, UnsafeRawPointer?) -> UInt8
    private typealias GetRegistryIDFn = @convention(c) (UnsafeMutableRawPointer) -> UnsafeRawPointer?

    private struct IOKitSymbols {
        let createClient: CreateClientFn
        let createSimpleClient: CreateClientFn?
        let setMatching: SetMatchingFn
        let copyServices: CopyServicesFn
        let copyProperty: CopyPropertyFn
        let setProperty: SetPropertyFn
        let getRegistryID: GetRegistryIDFn?
    }

    private let lock = NSLock()
    private let defaults: UserDefaults
    private let symbols: IOKitSymbols?

    /// Mappings persisted by an unclean previous session (crash / force-quit) so they are
    /// stripped instead of poisoning the captured original hardware snapshot.
    private var crashLeftoverMappings: [HIDKeyMappingPair] = []

    /// Snapshotted original `UserKeyMapping` per IOKit keyboard service ID prior to our first modification.
    private var originalMappingsByServiceID: [String: [HIDKeyMappingPair]] = [:]

    /// Fallback tracking when using `/usr/bin/hidutil`.
    private var hidutilAppliedScopes: Set<KeyboardTargetScope> = []
    private var hidutilOriginalMappingsByScope: [KeyboardTargetScope: [HIDKeyMappingPair]] = [:]

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.symbols = Self.loadIOKitSymbols()
        self.crashLeftoverMappings = Self.loadActiveAppliedMarker(from: defaults)
    }

    public var preferredBackend: HIDRemapBackend {
        if symbols != nil {
            return .iokit
        }
        if FileManager.default.isExecutableFile(atPath: Self.hidutilPath) {
            return .hidutil
        }
        return .unavailable
    }

    /// Enumerates currently attached HID keyboard services without requesting Input Monitoring.
    public func detectKeyboards() -> [KeyboardDeviceDescriptor] {
        lock.lock()
        defer { lock.unlock() }

        guard let symbols, let clientObject = makeHIDClient(using: symbols) else {
            return []
        }

        return withExtendedLifetime(clientObject) {
            let clientPtr = Unmanaged.passUnretained(clientObject).toOpaque()
            guard let servicesArray = copyKeyboardServices(using: symbols, client: clientPtr) else {
                return []
            }
            return withExtendedLifetime(servicesArray) {
                var descriptors: [KeyboardDeviceDescriptor] = []
                let count = CFArrayGetCount(servicesArray)
                for index in 0..<count {
                    guard let rawService = CFArrayGetValueAtIndex(servicesArray, index) else { continue }
                    let servicePtr = UnsafeMutableRawPointer(mutating: rawService)
                    descriptors.append(readDescriptor(using: symbols, service: servicePtr, fallbackIndex: index))
                }
                return descriptors
            }
        }
    }

    /// Applies `mappings` to keyboards matching `scope`.
    /// Any previously modified keyboards outside `scope` are automatically restored to their
    /// snapshotted original `UserKeyMapping`. If `mappings` is empty, restores all keyboards cleanly.
    @discardableResult
    public func apply(
        mappings: [HIDKeyMappingPair],
        scope: KeyboardTargetScope
    ) -> HIDKeyRemapApplyResult {
        let normalizedMappings = HIDKeyMappingCompiler.normalize(mappings)
        if normalizedMappings.isEmpty {
            return restoreAll()
        }

        lock.lock()
        defer { lock.unlock() }

        if let symbols, let result = applyViaIOKitLocked(
            symbols: symbols,
            mappings: normalizedMappings,
            scope: scope
        ) {
            return result
        }

        return applyViaHidutilLocked(mappings: normalizedMappings, scope: scope)
    }

    /// Restores every modified keyboard service back to its snapshotted original `UserKeyMapping`.
    @discardableResult
    public func restoreAll() -> HIDKeyRemapApplyResult {
        lock.lock()
        defer { lock.unlock() }

        if let symbols, let result = restoreAllViaIOKitLocked(symbols: symbols) {
            if !hidutilAppliedScopes.isEmpty {
                _ = restoreAllViaHidutilLocked()
            }
            return result
        }

        return restoreAllViaHidutilLocked()
    }

    // MARK: - IOKit Dynamic Symbol Loading

    private static func loadIOKitSymbols() -> IOKitSymbols? {
        guard let handle = dlopen(ioKitFrameworkPath, RTLD_LAZY) else {
            return nil
        }

        guard let createSym = dlsym(handle, "IOHIDEventSystemClientCreate"),
              let setMatchingSym = dlsym(handle, "IOHIDEventSystemClientSetMatching"),
              let copyServicesSym = dlsym(handle, "IOHIDEventSystemClientCopyServices"),
              let copyPropertySym = dlsym(handle, "IOHIDServiceClientCopyProperty"),
              let setPropertySym = dlsym(handle, "IOHIDServiceClientSetProperty")
        else {
            return nil
        }

        let createSimpleSym = dlsym(handle, "IOHIDEventSystemClientCreateSimpleClient")
        let getRegistryIDSym = dlsym(handle, "IOHIDServiceClientGetRegistryID")

        return IOKitSymbols(
            createClient: unsafeBitCast(createSym, to: CreateClientFn.self),
            createSimpleClient: createSimpleSym.map { unsafeBitCast($0, to: CreateClientFn.self) },
            setMatching: unsafeBitCast(setMatchingSym, to: SetMatchingFn.self),
            copyServices: unsafeBitCast(copyServicesSym, to: CopyServicesFn.self),
            copyProperty: unsafeBitCast(copyPropertySym, to: CopyPropertyFn.self),
            setProperty: unsafeBitCast(setPropertySym, to: SetPropertyFn.self),
            getRegistryID: getRegistryIDSym.map { unsafeBitCast($0, to: GetRegistryIDFn.self) }
        )
    }

    private func makeHIDClient(using symbols: IOKitSymbols) -> AnyObject? {
        if let rawClient = symbols.createClient(kCFAllocatorDefault) {
            return Unmanaged<AnyObject>.fromOpaque(rawClient).takeRetainedValue()
        }
        if let createSimple = symbols.createSimpleClient,
           let rawSimple = createSimple(kCFAllocatorDefault) {
            return Unmanaged<AnyObject>.fromOpaque(rawSimple).takeRetainedValue()
        }
        return nil
    }

    private func copyKeyboardServices(
        using symbols: IOKitSymbols,
        client: UnsafeMutableRawPointer
    ) -> CFArray? {
        let matching: CFDictionary = [
            HIDKeyMappingCompiler.hidPrimaryUsagePageKey: HIDKeyMappingCompiler.keyboardUsagePage,
            HIDKeyMappingCompiler.hidPrimaryUsageKey: HIDKeyMappingCompiler.keyboardUsage
        ] as CFDictionary
        symbols.setMatching(client, matching)

        guard let rawServices = symbols.copyServices(client) else {
            return nil
        }
        return Unmanaged<CFArray>.fromOpaque(rawServices).takeRetainedValue()
    }

    private func copyProperty(
        using symbols: IOKitSymbols,
        service: UnsafeMutableRawPointer,
        key: String
    ) -> AnyObject? {
        guard let raw = symbols.copyProperty(service, key as CFString) else {
            return nil
        }
        return Unmanaged<AnyObject>.fromOpaque(raw).takeRetainedValue()
    }

    private func readDescriptor(
        using symbols: IOKitSymbols,
        service: UnsafeMutableRawPointer,
        fallbackIndex: Int
    ) -> KeyboardDeviceDescriptor {
        let builtIn = (copyProperty(using: symbols, service: service, key: HIDKeyMappingCompiler.hidBuiltInKey) as? NSNumber)?.boolValue
        let transport = copyProperty(using: symbols, service: service, key: "Transport") as? String
        let product = copyProperty(using: symbols, service: service, key: "Product") as? String
        let vendorID = (copyProperty(using: symbols, service: service, key: "VendorID") as? NSNumber)?.intValue
        let productID = (copyProperty(using: symbols, service: service, key: "ProductID") as? NSNumber)?.intValue
        let locationID = (copyProperty(using: symbols, service: service, key: "LocationID") as? NSNumber)?.intValue

        let serviceID: String
        if let getRegistryID = symbols.getRegistryID,
           let rawRegistryID = getRegistryID(service),
           let regNumber = Unmanaged<AnyObject>.fromOpaque(rawRegistryID).takeUnretainedValue() as? NSNumber {
            serviceID = "reg:\(regNumber.uint64Value)"
        } else if locationID != nil || vendorID != nil || productID != nil {
            serviceID = "loc:\(transport ?? "")|\(vendorID ?? -1)|\(productID ?? -1)|\(locationID ?? -1)|\(product ?? "")"
        } else {
            serviceID = "idx:\(fallbackIndex)|\(transport ?? "")|\(product ?? "")"
        }

        return KeyboardDeviceDescriptor(
            id: serviceID,
            builtIn: builtIn,
            transport: transport,
            product: product,
            vendorID: vendorID,
            productID: productID
        )
    }

    private func readUserKeyMappings(
        using symbols: IOKitSymbols,
        service: UnsafeMutableRawPointer
    ) -> [HIDKeyMappingPair] {
        guard let rawEntries = copyProperty(
            using: symbols,
            service: service,
            key: HIDKeyMappingCompiler.hidUserKeyMappingPropertyKey
        ) as? [[String: Any]] else {
            return []
        }

        var dicts: [[String: UInt64]] = []
        dicts.reserveCapacity(rawEntries.count)
        for entry in rawEntries {
            guard let src = (entry[HIDKeyMappingCompiler.hidMappingSourceKey] as? NSNumber)?.uint64Value,
                  let dst = (entry[HIDKeyMappingCompiler.hidMappingDestinationKey] as? NSNumber)?.uint64Value
            else {
                continue
            }
            dicts.append([
                HIDKeyMappingCompiler.hidMappingSourceKey: src,
                HIDKeyMappingCompiler.hidMappingDestinationKey: dst
            ])
        }
        return HIDKeyMappingCompiler.parseMappings(from: dicts)
    }

    @discardableResult
    private func writeUserKeyMappings(
        using symbols: IOKitSymbols,
        service: UnsafeMutableRawPointer,
        mappings: [HIDKeyMappingPair]
    ) -> Bool {
        let rawEntries: [NSDictionary] = mappings.map { pair in
            [
                HIDKeyMappingCompiler.hidMappingSourceKey: NSNumber(value: pair.source.rawValue),
                HIDKeyMappingCompiler.hidMappingDestinationKey: NSNumber(value: pair.destination.rawValue)
            ] as NSDictionary
        }
        let cfArray = rawEntries as CFArray
        return withExtendedLifetime(cfArray) {
            symbols.setProperty(
                service,
                HIDKeyMappingCompiler.hidUserKeyMappingPropertyKey as CFString,
                UnsafeRawPointer(Unmanaged.passUnretained(cfArray).toOpaque())
            ) != 0
        }
    }

    // MARK: - IOKit Apply & Restore

    private func applyViaIOKitLocked(
        symbols: IOKitSymbols,
        mappings: [HIDKeyMappingPair],
        scope: KeyboardTargetScope
    ) -> HIDKeyRemapApplyResult? {
        guard let clientObject = makeHIDClient(using: symbols) else {
            return nil
        }

        return withExtendedLifetime(clientObject) {
            let clientPtr = Unmanaged.passUnretained(clientObject).toOpaque()
            guard let servicesArray = copyKeyboardServices(using: symbols, client: clientPtr) else {
                return HIDKeyRemapApplyResult(
                    backend: .iokit,
                    matchedKeyboardCount: 0,
                    appliedKeyboardCount: 0,
                    detectedKeyboards: [],
                    errorMessage: nil
                )
            }

            return withExtendedLifetime(servicesArray) {
                var detected: [KeyboardDeviceDescriptor] = []
                var matchedCount = 0
                var appliedCount = 0
                var failureCount = 0

                let count = CFArrayGetCount(servicesArray)
                for index in 0..<count {
                    guard let rawService = CFArrayGetValueAtIndex(servicesArray, index) else { continue }
                    let servicePtr = UnsafeMutableRawPointer(mutating: rawService)
                    let descriptor = readDescriptor(using: symbols, service: servicePtr, fallbackIndex: index)
                    detected.append(descriptor)

                    if scope.matches(descriptor) {
                        matchedCount += 1
                        let original: [HIDKeyMappingPair]
                        if let existingSnapshot = originalMappingsByServiceID[descriptor.id] {
                            original = existingSnapshot
                        } else {
                            let current = readUserKeyMappings(using: symbols, service: servicePtr)
                            let sanitized = HIDKeyMappingCompiler.sanitizeOriginalSnapshot(
                                current,
                                previouslyAppliedByDieuthyno: crashLeftoverMappings
                            )
                            originalMappingsByServiceID[descriptor.id] = sanitized
                            original = sanitized
                        }

                        let effective = HIDKeyMappingCompiler.merge(
                            originalMappings: original,
                            overrides: mappings
                        )
                        if writeUserKeyMappings(using: symbols, service: servicePtr, mappings: effective) {
                            appliedCount += 1
                        } else {
                            failureCount += 1
                        }
                    } else if let original = originalMappingsByServiceID.removeValue(forKey: descriptor.id) {
                        // Keyboard left the active scope — restore its original mapping cleanly.
                        _ = writeUserKeyMappings(using: symbols, service: servicePtr, mappings: original)
                    }
                }

                if appliedCount > 0 {
                    saveActiveAppliedMarker(mappings)
                }

                let errorMessage: String?
                if matchedCount > 0 && appliedCount == 0 && failureCount > 0 {
                    errorMessage = "Could not apply HID key mappings to matched keyboards."
                } else {
                    errorMessage = nil
                }

                return HIDKeyRemapApplyResult(
                    backend: .iokit,
                    matchedKeyboardCount: matchedCount,
                    appliedKeyboardCount: appliedCount,
                    detectedKeyboards: detected,
                    errorMessage: errorMessage
                )
            }
        }
    }

    private func restoreAllViaIOKitLocked(symbols: IOKitSymbols) -> HIDKeyRemapApplyResult? {
        guard let clientObject = makeHIDClient(using: symbols) else {
            return nil
        }

        return withExtendedLifetime(clientObject) {
            let clientPtr = Unmanaged.passUnretained(clientObject).toOpaque()
            guard let servicesArray = copyKeyboardServices(using: symbols, client: clientPtr) else {
                originalMappingsByServiceID.removeAll()
                return HIDKeyRemapApplyResult(
                    backend: .iokit,
                    matchedKeyboardCount: 0,
                    appliedKeyboardCount: 0,
                    detectedKeyboards: [],
                    errorMessage: nil
                )
            }

            return withExtendedLifetime(servicesArray) {
                var detected: [KeyboardDeviceDescriptor] = []
                var restoredCount = 0

                let count = CFArrayGetCount(servicesArray)
                for index in 0..<count {
                    guard let rawService = CFArrayGetValueAtIndex(servicesArray, index) else { continue }
                    let servicePtr = UnsafeMutableRawPointer(mutating: rawService)
                    let descriptor = readDescriptor(using: symbols, service: servicePtr, fallbackIndex: index)
                    detected.append(descriptor)

                    if let original = originalMappingsByServiceID.removeValue(forKey: descriptor.id) {
                        if writeUserKeyMappings(using: symbols, service: servicePtr, mappings: original) {
                            restoredCount += 1
                        }
                    } else if !crashLeftoverMappings.isEmpty {
                        // Clean up any orphaned mappings from an unclean previous exit.
                        let current = readUserKeyMappings(using: symbols, service: servicePtr)
                        let sanitized = HIDKeyMappingCompiler.sanitizeOriginalSnapshot(
                            current,
                            previouslyAppliedByDieuthyno: crashLeftoverMappings
                        )
                        if sanitized != current,
                           writeUserKeyMappings(using: symbols, service: servicePtr, mappings: sanitized) {
                            restoredCount += 1
                        }
                    }
                }

                // Clear snapshots and crash recovery marker after clean restore.
                originalMappingsByServiceID.removeAll()
                crashLeftoverMappings.removeAll()
                clearActiveAppliedMarker()

                return HIDKeyRemapApplyResult(
                    backend: .iokit,
                    matchedKeyboardCount: detected.count,
                    appliedKeyboardCount: restoredCount,
                    detectedKeyboards: detected,
                    errorMessage: nil
                )
            }
        }
    }

    // MARK: - /usr/bin/hidutil Fallback

    private func applyViaHidutilLocked(
        mappings: [HIDKeyMappingPair],
        scope: KeyboardTargetScope
    ) -> HIDKeyRemapApplyResult {
        guard FileManager.default.isExecutableFile(atPath: Self.hidutilPath) else {
            return HIDKeyRemapApplyResult(
                backend: .unavailable,
                matchedKeyboardCount: 0,
                appliedKeyboardCount: 0,
                detectedKeyboards: [],
                errorMessage: "HID key remapping backend is unavailable on this Mac."
            )
        }

        // Restore any previously applied scopes that differ from the new scope.
        for previousScope in hidutilAppliedScopes where previousScope != scope {
            let original = hidutilOriginalMappingsByScope.removeValue(forKey: previousScope) ?? []
            _ = runHidutilSet(mappings: original, scope: previousScope)
            hidutilAppliedScopes.remove(previousScope)
        }

        if hidutilOriginalMappingsByScope[scope] == nil {
            let current = readHidutilOriginalMappings(scope: scope)
            hidutilOriginalMappingsByScope[scope] = HIDKeyMappingCompiler.sanitizeOriginalSnapshot(
                current,
                previouslyAppliedByDieuthyno: crashLeftoverMappings
            )
        }

        let original = hidutilOriginalMappingsByScope[scope] ?? []
        let effective = HIDKeyMappingCompiler.merge(originalMappings: original, overrides: mappings)
        let ok = runHidutilSet(mappings: effective, scope: scope)
        if ok {
            hidutilAppliedScopes.insert(scope)
            saveActiveAppliedMarker(mappings)
        }

        return HIDKeyRemapApplyResult(
            backend: .hidutil,
            matchedKeyboardCount: ok ? 1 : 0,
            appliedKeyboardCount: ok ? 1 : 0,
            detectedKeyboards: [],
            errorMessage: ok ? nil : "hidutil failed to apply key mappings."
        )
    }

    private func restoreAllViaHidutilLocked() -> HIDKeyRemapApplyResult {
        guard FileManager.default.isExecutableFile(atPath: Self.hidutilPath) else {
            hidutilAppliedScopes.removeAll()
            hidutilOriginalMappingsByScope.removeAll()
            return HIDKeyRemapApplyResult(
                backend: .unavailable,
                matchedKeyboardCount: 0,
                appliedKeyboardCount: 0,
                detectedKeyboards: [],
                errorMessage: nil
            )
        }

        var restoredCount = 0
        if hidutilAppliedScopes.isEmpty && !crashLeftoverMappings.isEmpty {
            let current = readHidutilOriginalMappings(scope: .allKeyboards)
            let sanitized = HIDKeyMappingCompiler.sanitizeOriginalSnapshot(
                current,
                previouslyAppliedByDieuthyno: crashLeftoverMappings
            )
            if sanitized != current, runHidutilSet(mappings: sanitized, scope: .allKeyboards) {
                restoredCount += 1
            }
        }
        for scope in hidutilAppliedScopes {
            let original = hidutilOriginalMappingsByScope[scope] ?? []
            if runHidutilSet(mappings: original, scope: scope) {
                restoredCount += 1
            }
        }
        hidutilAppliedScopes.removeAll()
        hidutilOriginalMappingsByScope.removeAll()
        crashLeftoverMappings.removeAll()
        clearActiveAppliedMarker()

        return HIDKeyRemapApplyResult(
            backend: .hidutil,
            matchedKeyboardCount: restoredCount,
            appliedKeyboardCount: restoredCount,
            detectedKeyboards: [],
            errorMessage: nil
        )
    }

    private func runHidutilSet(mappings: [HIDKeyMappingPair], scope: KeyboardTargetScope) -> Bool {
        let matchingJSON = HIDKeyMappingCompiler.hidutilMatchingJSON(for: scope)
        let setJSON = HIDKeyMappingCompiler.hidutilSetJSON(for: mappings)
        let (_, status) = runHidutil(arguments: [
            "property",
            "--matching", matchingJSON,
            "--set", setJSON
        ])
        return status == 0
    }

    private func readHidutilOriginalMappings(scope: KeyboardTargetScope) -> [HIDKeyMappingPair] {
        let matchingJSON = HIDKeyMappingCompiler.hidutilMatchingJSON(for: scope)
        let (output, status) = runHidutil(arguments: [
            "property",
            "--matching", matchingJSON,
            "--get", HIDKeyMappingCompiler.hidUserKeyMappingPropertyKey
        ])
        guard status == 0, !output.isEmpty else {
            return []
        }

        // `hidutil property --get UserKeyMapping` outputs either `(null)` or an OpenStep plist array.
        let trimmed = output.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != "(null)" else {
            return []
        }

        guard let data = trimmed.data(using: .utf8),
              let plist = try? PropertyListSerialization.propertyList(
                  from: data,
                  options: [],
                  format: nil
              ) as? [[String: Any]]
        else {
            return []
        }

        var dicts: [[String: UInt64]] = []
        for entry in plist {
            guard let src = (entry[HIDKeyMappingCompiler.hidMappingSourceKey] as? NSNumber)?.uint64Value,
                  let dst = (entry[HIDKeyMappingCompiler.hidMappingDestinationKey] as? NSNumber)?.uint64Value
            else {
                continue
            }
            dicts.append([
                HIDKeyMappingCompiler.hidMappingSourceKey: src,
                HIDKeyMappingCompiler.hidMappingDestinationKey: dst
            ])
        }
        return HIDKeyMappingCompiler.parseMappings(from: dicts)
    }

    private func runHidutil(arguments: [String]) -> (output: String, exitStatus: Int32) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: Self.hidutilPath)
        process.arguments = arguments

        let stdoutPipe = Pipe()
        process.standardOutput = stdoutPipe
        // Discard stderr directly to /dev/null to avoid any stdout/stderr pipe buffer deadlock.
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice

        // Install the termination handler before launching so a fast exit can't be missed.
        let exitSemaphore = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in
            exitSemaphore.signal()
        }

        do {
            try process.run()
        } catch {
            process.terminationHandler = nil
            return ("", -1)
        }

        let outputBox = HidutilOutputBox()
        let readGroup = DispatchGroup()
        readGroup.enter()
        let readHandle = stdoutPipe.fileHandleForReading
        DispatchQueue.global(qos: .userInitiated).async {
            outputBox.set(readHandle.readDataToEndOfFile())
            readGroup.leave()
        }

        // Bounded wait: a stuck hidutil must never wedge the driver lock / worker queue.
        let exited = exitSemaphore.wait(timeout: .now() + Self.hidutilTimeoutSeconds) == .success
        if !exited {
            if process.isRunning {
                process.terminate()
            }
            if exitSemaphore.wait(timeout: .now() + 1.0) == .timedOut, process.isRunning {
                kill(process.processIdentifier, SIGKILL)
                _ = exitSemaphore.wait(timeout: .now() + 0.5)
            }
        }
        _ = readGroup.wait(timeout: .now() + 1.0)

        guard exited, !process.isRunning else {
            return ("", -1)
        }
        let output = String(data: outputBox.get(), encoding: .utf8) ?? ""
        return (output, process.terminationStatus)
    }

    private static let hidutilTimeoutSeconds: TimeInterval = 5.0

    private final class HidutilOutputBox: @unchecked Sendable {
        private let lock = NSLock()
        private var data = Data()

        func set(_ newData: Data) {
            lock.lock()
            data = newData
            lock.unlock()
        }

        func get() -> Data {
            lock.lock()
            defer { lock.unlock() }
            return data
        }
    }

    private func saveActiveAppliedMarker(_ mappings: [HIDKeyMappingPair]) {
        if let data = try? JSONEncoder().encode(mappings) {
            defaults.set(data, forKey: Self.activeAppliedMarkerKey)
        }
    }

    private func clearActiveAppliedMarker() {
        defaults.removeObject(forKey: Self.activeAppliedMarkerKey)
    }

    private static func loadActiveAppliedMarker(from defaults: UserDefaults) -> [HIDKeyMappingPair] {
        guard let data = defaults.data(forKey: activeAppliedMarkerKey),
              let decoded = try? JSONDecoder().decode([HIDKeyMappingPair].self, from: data)
        else {
            return []
        }
        return HIDKeyMappingCompiler.normalize(decoded)
    }
}
