import Darwin
import Foundation
import IOKit
import ObjectiveC
import DieuthynoCore

private let helperProtocolVersion = 3

private struct HelperResponse: Encodable {
    let ok: Bool
    let helperVersion: Int
    let strategy: String?
    let inhibited: Bool?
    let activeLimitPercent: Int?
    let enforcesHardwareTarget: Bool?
    let error: String?
    let errorCode: String?
}

private enum ChargeStrategy: String, CaseIterable {
    case chte = "CHTE"
    case ch0b = "CH0B/CH0C"
    case bclm = "BCLM"
    case powerUI = "PowerUI"

    var enforcesHardwareTarget: Bool {
        switch self {
        case .bclm, .powerUI:
            return true
        case .chte, .ch0b:
            return false
        }
    }
}

private enum SMCClientError: Error {
    case serviceUnavailable
    case openFailed(kern_return_t)
    case notPrivileged
    case keyUnavailable(String)
    case ioError(String, kern_return_t)
    case smcError(String, UInt8)
    case powerUIError(String)
}

private final class SMCClient {
    private var connection: io_connect_t = 0

    init() throws {
        var service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMCKeysEndpoint"))
        if service == IO_OBJECT_NULL {
            service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        }
        guard service != IO_OBJECT_NULL else {
            throw SMCClientError.serviceUnavailable
        }
        defer { IOObjectRelease(service) }

        let kr = IOServiceOpen(service, mach_task_self_, 0, &connection)
        guard kr == kIOReturnSuccess else {
            if kr == kIOReturnNotPrivileged {
                throw SMCClientError.notPrivileged
            }
            throw SMCClientError.openFailed(kr)
        }
    }

    deinit {
        if connection != 0 {
            IOServiceClose(connection)
            connection = 0
        }
    }

    func keyInfo(for key: String) throws -> (dataSize: UInt32, dataType: UInt32) {
        guard let request = SMCPacket.makeKeyInfoRequest(key: key) else {
            throw SMCClientError.keyUnavailable(key)
        }
        let response = try call(request, keyLabel: key)
        guard response.dataSize > 0 else {
            throw SMCClientError.keyUnavailable(key)
        }
        return (response.dataSize, response.dataType)
    }

    func readBytes(for key: String, expectedSize: UInt32? = nil) throws -> [UInt8] {
        let info = try keyInfo(for: key)
        if let expectedSize, info.dataSize != expectedSize {
            throw SMCClientError.keyUnavailable(key)
        }
        guard let request = SMCPacket.makeReadRequest(key: key, dataSize: info.dataSize) else {
            throw SMCClientError.keyUnavailable(key)
        }
        let response = try call(request, keyLabel: key)
        return response.payloadBytes(count: Int(info.dataSize))
    }

    func writeBytes(_ bytes: [UInt8], for key: String) throws {
        let info = try keyInfo(for: key)
        guard Int(info.dataSize) == bytes.count else {
            throw SMCClientError.keyUnavailable(key)
        }
        guard let request = SMCPacket.makeWriteRequest(key: key, bytes: bytes, dataType: info.dataType) else {
            throw SMCClientError.keyUnavailable(key)
        }
        _ = try call(request, keyLabel: key)
    }

    private func call(_ request: SMCPacket, keyLabel: String) throws -> SMCPacket {
        let input = request.buffer
        var output = Array<UInt8>(repeating: 0, count: SMCPacket.size)
        var outputSize = SMCPacket.size

        let kr: kern_return_t = input.withUnsafeBytes { inBuf in
            output.withUnsafeMutableBytes { outBuf in
                IOConnectCallStructMethod(
                    connection,
                    UInt32(SMCPacket.Selector.handleYPCEvent.rawValue),
                    inBuf.baseAddress,
                    SMCPacket.size,
                    outBuf.baseAddress,
                    &outputSize
                )
            }
        }

        if kr == kIOReturnNotPrivileged {
            throw SMCClientError.notPrivileged
        }
        guard kr == kIOReturnSuccess else {
            throw SMCClientError.ioError(keyLabel, kr)
        }

        let response = SMCPacket(buffer: output)
        if response.result == SMCPacket.ResultCode.keyNotFound.rawValue {
            throw SMCClientError.keyUnavailable(keyLabel)
        }
        guard response.result == SMCPacket.ResultCode.success.rawValue else {
            throw SMCClientError.smcError(keyLabel, response.result)
        }
        return response
    }
}

/// Bridges to macOS's native Manual Charge Limit (`PowerUISmartChargeClient` + `PowerUIAgent`
/// preferences) for newer Apple Silicon firmware where direct SMC keys (`CHTE`/`CH0B`) are
/// removed or restricted behind private entitlements (macOS 26.4+/26.7+ and macOS 27+).
private final class PowerUIClient {
    private static let frameworkPaths = [
        "/System/Library/PrivateFrameworks/PowerUI.framework/Versions/A/PowerUI",
        "/System/Library/PrivateFrameworks/PowerUI.framework/PowerUI"
    ]
    private static let preferencesDomain = "com.apple.smartcharging.topoffprotection" as CFString
    private static let featureStateKey = "MCLFeatureState" as CFString
    private static let limitValueKey = "mclLimitValue" as CFString
    private static let reloadNotification = "com.apple.smartcharging.defaultschanged"

    private typealias AllocFn = @convention(c) (AnyClass, Selector) -> Unmanaged<AnyObject>
    private typealias InitFn = @convention(c) (AnyObject, Selector, NSString) -> Unmanaged<AnyObject>?
    private typealias BoolFn = @convention(c) (AnyObject, Selector) -> Bool
    private typealias U8ErrFn = @convention(c) (AnyObject, Selector, UnsafeMutablePointer<Unmanaged<NSError>?>) -> UInt8
    private typealias BoolU8ErrFn = @convention(c) (AnyObject, Selector, UInt8, UnsafeMutablePointer<Unmanaged<NSError>?>) -> Bool
    private typealias U64ErrFn = @convention(c) (AnyObject, Selector, UnsafeMutablePointer<Unmanaged<NSError>?>) -> UInt64
    private typealias ObjErrFn = @convention(c) (AnyObject, Selector, UnsafeMutablePointer<Unmanaged<NSError>?>) -> Unmanaged<AnyObject>?
    private typealias BoolErrFn = @convention(c) (AnyObject, Selector, UnsafeMutablePointer<Unmanaged<NSError>?>) -> Bool
    private typealias NotifyPostFn = @convention(c) (UnsafePointer<CChar>) -> UInt32

    private let msgSend: UnsafeMutableRawPointer
    private let client: AnyObject

    init?() {
        var loaded = false
        for path in Self.frameworkPaths {
            if dlopen(path, RTLD_NOW) != nil {
                loaded = true
                break
            }
        }
        guard loaded,
              let msgSend = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "objc_msgSend"),
              let cls: AnyClass = NSClassFromString("PowerUISmartChargeClient")
        else {
            return nil
        }

        let requiredSelectors = [
            "initWithClientName:",
            "isMCLCurrentlyEnabled:",
            "enableMCL:",
            "disableMCL:"
        ]
        guard requiredSelectors.allSatisfy({ class_respondsToSelector(cls, NSSelectorFromString($0)) }) else {
            return nil
        }

        let allocated = unsafeBitCast(msgSend, to: AllocFn.self)(cls, sel_registerName("alloc")).takeUnretainedValue()
        guard let initialized = unsafeBitCast(msgSend, to: InitFn.self)(
            allocated,
            sel_registerName("initWithClientName:"),
            "dieuthyno" as NSString
        )?.takeRetainedValue() else {
            return nil
        }

        self.msgSend = msgSend
        self.client = initialized

        if responds("isMCLSupported") {
            let supported = unsafeBitCast(msgSend, to: BoolFn.self)(initialized, sel_registerName("isMCLSupported"))
            if !supported {
                return nil
            }
        }
    }

    private func responds(_ selectorName: String) -> Bool {
        (client as? NSObject)?.responds(to: NSSelectorFromString(selectorName)) == true
    }

    func availableSliderLimits() -> [Int] {
        guard responds("availableChargeLimitsWithError:") else { return [] }
        return autoreleasepool {
            var rawError: Unmanaged<NSError>? = nil
            let result = withUnsafeMutablePointer(to: &rawError) { errPtr in
                unsafeBitCast(msgSend, to: ObjErrFn.self)(
                    client,
                    sel_registerName("availableChargeLimitsWithError:"),
                    errPtr
                )
            }
            guard let array = result?.takeUnretainedValue() as? [NSNumber] else {
                return []
            }
            return array.map(\.intValue)
        }
    }

    func readStatus() throws -> (inhibited: Bool, activeLimitPercent: Int?) {
        try autoreleasepool {
            var rawError: Unmanaged<NSError>? = nil
            let state = withUnsafeMutablePointer(to: &rawError) { errPtr in
                unsafeBitCast(msgSend, to: U64ErrFn.self)(
                    client,
                    sel_registerName("isMCLCurrentlyEnabled:"),
                    errPtr
                )
            }
            if let error = rawError?.takeUnretainedValue() {
                throw SMCClientError.powerUIError(error.localizedDescription)
            }

            var currentLimit: Int?
            if responds("getMCLLimitWithError:") {
                var limitError: Unmanaged<NSError>? = nil
                let rawLimit = withUnsafeMutablePointer(to: &limitError) { errPtr in
                    unsafeBitCast(msgSend, to: U8ErrFn.self)(
                        client,
                        sel_registerName("getMCLLimitWithError:"),
                        errPtr
                    )
                }
                if limitError == nil && rawLimit > 0 && rawLimit <= 100 {
                    currentLimit = Int(rawLimit)
                }
            }

            if geteuid() == 0 {
                let prefs = readRootPreferences()
                if let prefLimit = prefs.limit, prefLimit > 0 && prefLimit <= 100 {
                    // Prefer the root preference target when enabled, since getMCLLimitWithError:
                    // can lag slightly right after a custom target preference reload.
                    if prefs.featureState == 1 {
                        currentLimit = prefLimit
                    } else if currentLimit == nil {
                        currentLimit = prefLimit
                    }
                }
                if state == 0 && prefs.featureState == 1 {
                    return (inhibited: true, activeLimitPercent: currentLimit)
                }
            }

            // State 1 = active manual charge limit; 0 = disabled; 3 = temporary full-charge override.
            let isInhibited = (state == 1)
            return (inhibited: isInhibited, activeLimitPercent: isInhibited ? currentLimit : nil)
        }
    }

    func applyLimit(_ limitPercent: Int) throws {
        let clamped = BatteryLimitConfiguration.clampLimit(limitPercent)
        if clamped >= 100 {
            try disable()
            return
        }

        // First try the direct PowerUISmartChargeClient setter when the requested percentage is
        // in macOS's native slider range (e.g., 80/85/90/95). This updates PowerUIAgent and powerd
        // immediately across macOS 26.4+ and macOS 27+.
        let sliderLimits = availableSliderLimits()
        if responds("setMCLLimit:error:"), sliderLimits.contains(clamped) {
            let directApplied: Bool = autoreleasepool {
                var stateError: Unmanaged<NSError>? = nil
                let currentState = withUnsafeMutablePointer(to: &stateError) { errPtr in
                    unsafeBitCast(msgSend, to: U64ErrFn.self)(
                        client,
                        sel_registerName("isMCLCurrentlyEnabled:"),
                        errPtr
                    )
                }
                if stateError != nil || currentState != 1 {
                    var enableError: Unmanaged<NSError>? = nil
                    let enabled = withUnsafeMutablePointer(to: &enableError) { errPtr in
                        unsafeBitCast(msgSend, to: BoolErrFn.self)(
                            client,
                            sel_registerName("enableMCL:"),
                            errPtr
                        )
                    }
                    guard enabled, enableError == nil else { return false }
                }

                var rawError: Unmanaged<NSError>? = nil
                let ok = withUnsafeMutablePointer(to: &rawError) { errPtr in
                    unsafeBitCast(msgSend, to: BoolU8ErrFn.self)(
                        client,
                        sel_registerName("setMCLLimit:error:"),
                        UInt8(clamped),
                        errPtr
                    )
                }
                guard ok, rawError == nil else { return false }

                var verifyStateError: Unmanaged<NSError>? = nil
                let verifiedState = withUnsafeMutablePointer(to: &verifyStateError) { errPtr in
                    unsafeBitCast(msgSend, to: U64ErrFn.self)(
                        client,
                        sel_registerName("isMCLCurrentlyEnabled:"),
                        errPtr
                    )
                }
                guard verifyStateError == nil, verifiedState == 1 else { return false }

                if responds("getMCLLimitWithError:") {
                    var readError: Unmanaged<NSError>? = nil
                    let readBack = withUnsafeMutablePointer(to: &readError) { errPtr in
                        unsafeBitCast(msgSend, to: U8ErrFn.self)(
                            client,
                            sel_registerName("getMCLLimitWithError:"),
                            errPtr
                        )
                    }
                    if readError != nil || Int(readBack) != clamped {
                        return false
                    }
                }
                return true
            }
            if directApplied {
                return
            }
        }

        // For custom percentages outside Apple's slider (e.g. 50-79% or arbitrary 1% steps),
        // write PowerUIAgent's root preferences directly and post its reload notification.
        guard geteuid() == 0 else {
            throw SMCClientError.notPrivileged
        }

        try autoreleasepool {
            var stateError: Unmanaged<NSError>? = nil
            let currentState = withUnsafeMutablePointer(to: &stateError) { errPtr in
                unsafeBitCast(msgSend, to: U64ErrFn.self)(
                    client,
                    sel_registerName("isMCLCurrentlyEnabled:"),
                    errPtr
                )
            }
            // Re-engage the agent first if not currently enabled so PowerUIAgent leaves any
            // disabled or ChargingToFull state before reloading our custom target preference.
            if stateError != nil || currentState != 1 {
                var enableError: Unmanaged<NSError>? = nil
                _ = withUnsafeMutablePointer(to: &enableError) { errPtr in
                    unsafeBitCast(msgSend, to: BoolErrFn.self)(
                        client,
                        sel_registerName("enableMCL:"),
                        errPtr
                    )
                }
            }

            guard writeRootPreferences(featureState: 1, limit: clamped) else {
                throw SMCClientError.powerUIError("Could not write native charge-limit preferences.")
            }
            guard postReloadNotification() else {
                throw SMCClientError.powerUIError("Could not notify PowerUIAgent of the updated charge limit.")
            }

            let verified = readRootPreferences()
            guard verified.featureState == 1, verified.limit == clamped else {
                throw SMCClientError.powerUIError("macOS did not retain the requested \(clamped)% charge limit.")
            }
        }
    }

    func disable() throws {
        try autoreleasepool {
            var stateError: Unmanaged<NSError>? = nil
            let currentState = withUnsafeMutablePointer(to: &stateError) { errPtr in
                unsafeBitCast(msgSend, to: U64ErrFn.self)(
                    client,
                    sel_registerName("isMCLCurrentlyEnabled:"),
                    errPtr
                )
            }

            // PowerUIAgent only clears a registered powerd limit through disableMCL: when it
            // believes MCL is enabled; if root prefs still show enabled while state==0, enable first.
            if currentState == 0, geteuid() == 0, readRootPreferences().featureState == 1 {
                var enableError: Unmanaged<NSError>? = nil
                _ = withUnsafeMutablePointer(to: &enableError) { errPtr in
                    unsafeBitCast(msgSend, to: BoolErrFn.self)(
                        client,
                        sel_registerName("enableMCL:"),
                        errPtr
                    )
                }
            }

            var disableError: Unmanaged<NSError>? = nil
            let ok = withUnsafeMutablePointer(to: &disableError) { errPtr in
                unsafeBitCast(msgSend, to: BoolErrFn.self)(
                    client,
                    sel_registerName("disableMCL:"),
                    errPtr
                )
            }
            if !ok {
                let message = disableError?.takeUnretainedValue().localizedDescription
                    ?? "PowerUIAgent refused to disable the charge limit."
                throw SMCClientError.powerUIError(message)
            }

            if geteuid() == 0, readRootPreferences().featureState == 1 {
                _ = writeRootPreferences(featureState: 0, limit: nil)
                _ = postReloadNotification()
            }
        }
    }

    private func readRootPreferences() -> (featureState: Int?, limit: Int?) {
        _ = CFPreferencesSynchronize(Self.preferencesDomain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        let feature = CFPreferencesCopyValue(
            Self.featureStateKey,
            Self.preferencesDomain,
            kCFPreferencesCurrentUser,
            kCFPreferencesAnyHost
        ) as? NSNumber
        let limit = CFPreferencesCopyValue(
            Self.limitValueKey,
            Self.preferencesDomain,
            kCFPreferencesCurrentUser,
            kCFPreferencesAnyHost
        ) as? NSNumber
        return (feature?.intValue, limit?.intValue)
    }

    private func writeRootPreferences(featureState: Int, limit: Int?) -> Bool {
        CFPreferencesSetValue(
            Self.featureStateKey,
            NSNumber(value: featureState),
            Self.preferencesDomain,
            kCFPreferencesCurrentUser,
            kCFPreferencesAnyHost
        )
        if let limit {
            CFPreferencesSetValue(
                Self.limitValueKey,
                NSNumber(value: limit),
                Self.preferencesDomain,
                kCFPreferencesCurrentUser,
                kCFPreferencesAnyHost
            )
        }
        return CFPreferencesSynchronize(Self.preferencesDomain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
    }

    private func postReloadNotification() -> Bool {
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "notify_post") else {
            return false
        }
        return Self.reloadNotification.withCString { cStr in
            unsafeBitCast(symbol, to: NotifyPostFn.self)(cStr) == 0
        }
    }
}

private func detectAvailableStrategies(smcClient: SMCClient?, powerUIClient: PowerUIClient?) -> [ChargeStrategy] {
    var strategies: [ChargeStrategy] = []

    if let smcClient {
        if let info = try? smcClient.keyInfo(for: "CHTE"), info.dataSize == 4 {
            strategies.append(.chte)
        }
        if let info = try? smcClient.keyInfo(for: "CH0B"), info.dataSize == 1 {
            strategies.append(.ch0b)
        }
        if let info = try? smcClient.keyInfo(for: "BCLM"), info.dataSize == 1 {
            strategies.append(.bclm)
        }
    }

    if powerUIClient != nil {
        strategies.append(.powerUI)
    }

    return strategies
}

private func readStatus(
    smcClient: SMCClient?,
    powerUIClient: PowerUIClient?,
    strategy: ChargeStrategy
) throws -> (inhibited: Bool, activeLimitPercent: Int?) {
    switch strategy {
    case .chte:
        guard let smcClient else { throw SMCClientError.serviceUnavailable }
        let bytes = try smcClient.readBytes(for: "CHTE", expectedSize: 4)
        return (bytes.contains { $0 != 0 }, nil)
    case .ch0b:
        guard let smcClient else { throw SMCClientError.serviceUnavailable }
        let ch0b = try smcClient.readBytes(for: "CH0B", expectedSize: 1)
        if ch0b.first != 0 {
            return (true, nil)
        }
        if let ch0c = try? smcClient.readBytes(for: "CH0C", expectedSize: 1), ch0c.first != 0 {
            return (true, nil)
        }
        return (false, nil)
    case .bclm:
        guard let smcClient else { throw SMCClientError.serviceUnavailable }
        let bytes = try smcClient.readBytes(for: "BCLM", expectedSize: 1)
        guard let value = bytes.first else { return (false, nil) }
        let active = value > 0 && value < 100
        return (active, active ? Int(value) : nil)
    case .powerUI:
        guard let powerUIClient else { throw SMCClientError.serviceUnavailable }
        return try powerUIClient.readStatus()
    }
}

private func applyInhibit(
    smcClient: SMCClient?,
    powerUIClient: PowerUIClient?,
    strategy: ChargeStrategy,
    limitPercent: Int
) throws {
    let clamped = BatteryLimitConfiguration.clampLimit(limitPercent)
    switch strategy {
    case .chte:
        guard let smcClient else { throw SMCClientError.serviceUnavailable }
        try smcClient.writeBytes([0x01, 0x00, 0x00, 0x00], for: "CHTE")
    case .ch0b:
        guard let smcClient else { throw SMCClientError.serviceUnavailable }
        try smcClient.writeBytes([0x02], for: "CH0B")
        if (try? smcClient.keyInfo(for: "CH0C").dataSize) == 1 {
            try? smcClient.writeBytes([0x02], for: "CH0C")
        }
    case .bclm:
        guard let smcClient else { throw SMCClientError.serviceUnavailable }
        try smcClient.writeBytes([UInt8(clamped)], for: "BCLM")
    case .powerUI:
        guard let powerUIClient else { throw SMCClientError.serviceUnavailable }
        try powerUIClient.applyLimit(clamped)
    }
}

private func applyAllow(
    smcClient: SMCClient?,
    powerUIClient: PowerUIClient?,
    strategy: ChargeStrategy
) throws {
    switch strategy {
    case .chte:
        guard let smcClient else { throw SMCClientError.serviceUnavailable }
        try smcClient.writeBytes([0x00, 0x00, 0x00, 0x00], for: "CHTE")
    case .ch0b:
        guard let smcClient else { throw SMCClientError.serviceUnavailable }
        try smcClient.writeBytes([0x00], for: "CH0B")
        if (try? smcClient.keyInfo(for: "CH0C").dataSize) == 1 {
            try? smcClient.writeBytes([0x00], for: "CH0C")
        }
    case .bclm:
        guard let smcClient else { throw SMCClientError.serviceUnavailable }
        try smcClient.writeBytes([100], for: "BCLM")
    case .powerUI:
        guard let powerUIClient else { throw SMCClientError.serviceUnavailable }
        try powerUIClient.disable()
    }
}

private func emit(_ response: HelperResponse, exitCode: Int32) -> Never {
    let encoder = JSONEncoder()
    if let data = try? encoder.encode(response), let text = String(data: data, encoding: .utf8) {
        print(text)
    }
    exit(exitCode)
}

private func fail(message: String, code: String) -> Never {
    emit(
        HelperResponse(
            ok: false,
            helperVersion: helperProtocolVersion,
            strategy: nil,
            inhibited: nil,
            activeLimitPercent: nil,
            enforcesHardwareTarget: nil,
            error: message,
            errorCode: code
        ),
        exitCode: 1
    )
}

private func run() {
    let args = Array(CommandLine.arguments.dropFirst())
    let parsedCommand: SMCCLICommand
    switch SMCCLIParser.parse(args) {
    case .success(let command):
        parsedCommand = command.normalized
    case .failure(let error):
        fail(message: error.message, code: error.code)
    }

    if case .version = parsedCommand {
        print("\(helperProtocolVersion)")
        exit(0)
    }

    var smcOpenError: Error?
    let smcClient: SMCClient?
    do {
        smcClient = try SMCClient()
    } catch {
        smcClient = nil
        smcOpenError = error
    }

    let powerUIClient = PowerUIClient()
    let strategies = detectAvailableStrategies(smcClient: smcClient, powerUIClient: powerUIClient)

    if strategies.isEmpty, let smcOpenError {
        switch smcOpenError {
        case SMCClientError.serviceUnavailable:
            fail(message: "AppleSMC service is unavailable on this Mac.", code: "smc_unavailable")
        case SMCClientError.notPrivileged:
            fail(message: "Root privileges are required to access AppleSMC.", code: "not_privileged")
        default:
            fail(message: "Could not connect to AppleSMC (\(smcOpenError)).", code: "smc_open_failed")
        }
    }

    switch parsedCommand {
    case .version:
        print("\(helperProtocolVersion)")
        exit(0)

    case .probe:
        if let primary = strategies.first {
            let status = try? readStatus(smcClient: smcClient, powerUIClient: powerUIClient, strategy: primary)
            emit(
                HelperResponse(
                    ok: true,
                    helperVersion: helperProtocolVersion,
                    strategy: primary.rawValue,
                    inhibited: status?.inhibited,
                    activeLimitPercent: status?.activeLimitPercent,
                    enforcesHardwareTarget: primary.enforcesHardwareTarget,
                    error: nil,
                    errorCode: nil
                ),
                exitCode: 0
            )
        } else {
            fail(
                message: "This Mac does not expose supported battery charge-limit controls (SMC keys or macOS PowerUI). Use System Settings → Battery instead.",
                code: "unsupported_hardware"
            )
        }

    case .status:
        guard !strategies.isEmpty else {
            fail(
                message: "No supported battery charge-control backend found on this Mac.",
                code: "unsupported_hardware"
            )
        }

        // If PowerUI already has an active manual charge limit on a hybrid machine, surface it first.
        var orderedStrategies = strategies
        if orderedStrategies.contains(.powerUI),
           let powerStatus = try? readStatus(smcClient: smcClient, powerUIClient: powerUIClient, strategy: .powerUI),
           powerStatus.inhibited {
            orderedStrategies.removeAll { $0 == .powerUI }
            orderedStrategies.insert(.powerUI, at: 0)
        }

        var lastError: Error?
        for strategy in orderedStrategies {
            do {
                let status = try readStatus(smcClient: smcClient, powerUIClient: powerUIClient, strategy: strategy)
                emit(
                    HelperResponse(
                        ok: true,
                        helperVersion: helperProtocolVersion,
                        strategy: strategy.rawValue,
                        inhibited: status.inhibited,
                        activeLimitPercent: status.activeLimitPercent,
                        enforcesHardwareTarget: strategy.enforcesHardwareTarget,
                        error: nil,
                        errorCode: nil
                    ),
                    exitCode: 0
                )
            } catch {
                lastError = error
            }
        }
        fail(message: "Failed to read charge state (\(lastError.map(String.init(describing:)) ?? "unknown error")).", code: "read_failed")

    case .inhibit(let limitPercent), .limit(let limitPercent):

        guard !strategies.isEmpty else {
            fail(
                message: "This Mac does not expose supported battery charge-limit controls.",
                code: "unsupported_hardware"
            )
        }

        var sawPrivilegeError = false
        var lastErrorDetail: String?
        for strategy in strategies {
            do {
                try applyInhibit(
                    smcClient: smcClient,
                    powerUIClient: powerUIClient,
                    strategy: strategy,
                    limitPercent: limitPercent
                )
                let inhibited = limitPercent < 100
                emit(
                    HelperResponse(
                        ok: true,
                        helperVersion: helperProtocolVersion,
                        strategy: strategy.rawValue,
                        inhibited: inhibited,
                        activeLimitPercent: inhibited ? limitPercent : nil,
                        enforcesHardwareTarget: strategy.enforcesHardwareTarget,
                        error: nil,
                        errorCode: nil
                    ),
                    exitCode: 0
                )
            } catch SMCClientError.notPrivileged {
                sawPrivilegeError = true
                continue
            } catch SMCClientError.powerUIError(let detail) {
                lastErrorDetail = detail
                continue
            } catch {
                lastErrorDetail = "\(error)"
                continue
            }
        }

        if sawPrivilegeError {
            if geteuid() != 0 {
                fail(message: "Root privileges are required to set battery charge limits.", code: "not_privileged")
            } else {
                fail(
                    message: "macOS firmware blocked direct charge-limit writes on this system. Check System Settings → Battery for native charge-limit controls.",
                    code: "firmware_blocked"
                )
            }
        } else {
            fail(message: lastErrorDetail ?? "Could not set battery charge limit through any supported backend.", code: "write_failed")
        }

    case .allow:
        guard !strategies.isEmpty else {
            fail(
                message: "This Mac does not expose supported battery charge-limit controls.",
                code: "unsupported_hardware"
            )
        }

        var succeededStrategy: ChargeStrategy?
        var sawPrivilegeError = false
        var lastErrorDetail: String?
        var isStillInhibited = false

        for strategy in strategies {
            do {
                try applyAllow(
                    smcClient: smcClient,
                    powerUIClient: powerUIClient,
                    strategy: strategy
                )
                if succeededStrategy == nil {
                    succeededStrategy = strategy
                }
            } catch {
                if case SMCClientError.notPrivileged = error {
                    sawPrivilegeError = true
                } else if case SMCClientError.powerUIError(let detail) = error {
                    lastErrorDetail = detail
                } else {
                    lastErrorDetail = "\(error)"
                }
                // Another backend clearing does not help if this one is still holding the charge.
                let status = try? readStatus(smcClient: smcClient, powerUIClient: powerUIClient, strategy: strategy)
                if status?.inhibited == true {
                    isStillInhibited = true
                }
            }
        }

        if let succeededStrategy, !isStillInhibited {
            emit(
                HelperResponse(
                    ok: true,
                    helperVersion: helperProtocolVersion,
                    strategy: succeededStrategy.rawValue,
                    inhibited: false,
                    activeLimitPercent: nil,
                    enforcesHardwareTarget: succeededStrategy.enforcesHardwareTarget,
                    error: nil,
                    errorCode: nil
                ),
                exitCode: 0
            )
        } else if sawPrivilegeError {
            if geteuid() != 0 {
                fail(message: "Root privileges are required to restore normal charging.", code: "not_privileged")
            } else {
                fail(
                    message: "macOS firmware blocked direct charge-limit writes on this system.",
                    code: "firmware_blocked"
                )
            }
        } else {
            fail(message: lastErrorDetail ?? "Could not restore charging through any supported backend.", code: "write_failed")
        }
    }
}

run()
