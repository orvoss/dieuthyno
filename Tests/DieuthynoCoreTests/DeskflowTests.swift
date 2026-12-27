import Foundation
import XCTest
@testable import DieuthynoCore

final class DeskflowTests: XCTestCase {
    // MARK: - Constants

    func testConstants() {
        XCTAssertEqual(DeskflowConfigParser.bundleIdentifier, "org.deskflow.deskflow")
        XCTAssertEqual(DeskflowConfigParser.defaultPort, 24800)
        XCTAssertEqual(DeskflowConfigParser.coreExecutableName, "deskflow-core")
        XCTAssertEqual(
            DeskflowConfigParser.releasesURLString,
            "https://github.com/deskflow/deskflow/releases/latest"
        )
    }

    // MARK: - INI Parsing (Deskflow.conf)

    func testParsesQtINIClientConfiguration() {
        let conf = """
        # Deskflow user configuration
        [core]
        lastRole = client
        screenName = "MacBook-Air"
        port = 24801
        interface =
        tlsEnabled = true
        ; ignored Qt blob
        geometry = @ByteArray(\\x01\\xd9)

        [client]
        remoteHost = 192.168.1.42 # studio workstation
        """

        let parsed = DeskflowConfigParser.parseConf(conf)
        XCTAssertEqual(parsed.role, .client)
        XCTAssertEqual(parsed.screenName, "MacBook-Air")
        XCTAssertEqual(parsed.serverAddress, "192.168.1.42")
        XCTAssertEqual(parsed.configuredPort, 24801)
        XCTAssertEqual(parsed.port, 24801)
        XCTAssertEqual(parsed.tlsEnabled, true)
        XCTAssertEqual(parsed.tlsStatusLabel, "TLS On")
        XCTAssertNil(parsed.bindInterface)
    }

    func testParsesQtINIServerConfigurationWithExternalConfig() {
        let conf = """
        [core]
        serverMode = true
        clientMode = false
        computerName = Studio-Mac
        port = 24800
        interface = 192.168.1.10
        cryptoEnabled = false

        [server]
        externalConfig = true
        externalConfigFile = "/Users/alex/Library/Deskflow/layout.conf"
        """

        let parsed = DeskflowConfigParser.parseConf(conf)
        XCTAssertEqual(parsed.role, .server)
        XCTAssertEqual(parsed.screenName, "Studio-Mac")
        XCTAssertEqual(parsed.bindInterface, "192.168.1.10")
        XCTAssertEqual(parsed.port, 24800)
        XCTAssertEqual(parsed.tlsEnabled, false)
        XCTAssertEqual(parsed.tlsStatusLabel, "TLS Off")
        XCTAssertTrue(parsed.useExternalConfig)
        XCTAssertEqual(parsed.externalConfigPath, "/Users/alex/Library/Deskflow/layout.conf")
    }

    func testIgnoresInvalidPortsAndProcessModeDoesNotOverrideRole() {
        let conf = """
        [core]
        processMode = desktop
        port = 99999
        """

        let parsed = DeskflowConfigParser.parseConf(conf)
        XCTAssertEqual(parsed.role, .unconfigured)
        XCTAssertNil(parsed.configuredPort)
        XCTAssertEqual(parsed.port, DeskflowConfigParser.defaultPort)
    }

    // MARK: - Synergy / Deskflow Screen Layout Parsing

    func testParsesSynergyScreenLayoutSections() {
        let layoutConf = """
        # Server topology
        section: screens
            macbook:
                halfDuplexCapsLock = false
                halfDuplexNumLock = false
            workstation:
            ipad:
        end

        section: aliases
            macbook:
                macbook.local
                alex-mbp
        end

        section: links
            macbook:
                right = workstation
                left(0,50) = ipad(0,100)
            workstation:
                left = macbook
                up = studio-display
        end

        section: options
            heartbeat = 5000
            clipboardSharing = true
            relativeMouseMoves = false
        end
        """

        let parsed = DeskflowConfigParser.parseConf(layoutConf)
        XCTAssertEqual(parsed.role, .server)
        XCTAssertEqual(parsed.layout.screens, ["macbook", "workstation", "ipad"])
        XCTAssertEqual(parsed.layout.aliases["macbook"], ["macbook.local", "alex-mbp"])
        XCTAssertEqual(parsed.layout.options["heartbeat"], "5000")
        XCTAssertEqual(parsed.layout.options["clipboardSharing"], "true")
        XCTAssertEqual(parsed.layout.options["relativeMouseMoves"], "false")

        XCTAssertEqual(parsed.layout.links.count, 4)
        XCTAssertEqual(
            parsed.layout.links[0],
            DeskflowScreenLink(sourceScreen: "macbook", direction: .right, targetScreen: "workstation")
        )
        XCTAssertEqual(parsed.layout.links[0].summary, "macbook → workstation (right)")

        XCTAssertEqual(
            parsed.layout.links[1],
            DeskflowScreenLink(
                sourceScreen: "macbook",
                direction: .left,
                targetScreen: "ipad",
                rangeDescription: "(0,50)"
            )
        )
        XCTAssertEqual(parsed.layout.links[1].summary, "macbook → ipad (left(0,50))")

        XCTAssertEqual(
            parsed.layout.links[2],
            DeskflowScreenLink(sourceScreen: "workstation", direction: .left, targetScreen: "macbook")
        )
        XCTAssertEqual(
            parsed.layout.links[3],
            DeskflowScreenLink(sourceScreen: "workstation", direction: .up, targetScreen: "studio-display")
        )
    }

    func testParsesCombinedINIAndScreenLayoutInSameFile() {
        let combined = """
        [core]
        lastRole = server
        screenName = macbook
        port = 24802
        tlsEnabled = true

        section: screens
            macbook:
            linux-box:
        end

        section: links
            macbook:
                right = linux-box
            linux-box:
                left = macbook
        end
        """

        let parsed = DeskflowConfigParser.parseConf(combined)
        XCTAssertEqual(parsed.role, .server)
        XCTAssertEqual(parsed.screenName, "macbook")
        XCTAssertEqual(parsed.port, 24802)
        XCTAssertEqual(parsed.tlsEnabled, true)
        XCTAssertEqual(parsed.layout.screens, ["macbook", "linux-box"])
        XCTAssertEqual(parsed.layout.links.count, 2)
    }

    // MARK: - Plist Parsing & Merging

    func testParsesXMLAndBinaryPlistData() throws {
        let plistObject: [String: Any] = [
            "core": [
                "lastRole": "client",
                "screenName": "MacMini",
                "port": 24805,
                "tlsEnabled": true
            ],
            "client": [
                "remoteHost": "studio.local"
            ]
        ]

        let xmlData = try PropertyListSerialization.data(
            fromPropertyList: plistObject,
            format: .xml,
            options: 0
        )
        let xmlParsed = try XCTUnwrap(DeskflowConfigParser.parse(plistData: xmlData))
        XCTAssertEqual(xmlParsed.role, .client)
        XCTAssertEqual(xmlParsed.screenName, "MacMini")
        XCTAssertEqual(xmlParsed.serverAddress, "studio.local")
        XCTAssertEqual(xmlParsed.port, 24805)
        XCTAssertEqual(xmlParsed.tlsEnabled, true)

        let binaryData = try PropertyListSerialization.data(
            fromPropertyList: plistObject,
            format: .binary,
            options: 0
        )
        let binaryParsed = try XCTUnwrap(DeskflowConfigParser.parse(plistData: binaryData))
        XCTAssertEqual(binaryParsed, xmlParsed)

        XCTAssertNil(DeskflowConfigParser.parse(plistData: Data("not a plist".utf8)))
    }

    func testParsesFlatSlashKeysInPlist() {
        let dict: [String: Any] = [
            "core/serverMode": true,
            "core/screenName": "MacBookPro",
            "core/port": 24810,
            "security/tlsEnabled": false
        ]

        let parsed = DeskflowConfigParser.parse(plistDictionary: dict)
        XCTAssertEqual(parsed.role, .server)
        XCTAssertEqual(parsed.screenName, "MacBookPro")
        XCTAssertEqual(parsed.port, 24810)
        XCTAssertEqual(parsed.tlsEnabled, false)
    }

    func testMergesPlistConfAndServerLayoutCleanly() {
        let plist = DeskflowConfigParser.parse(plistDictionary: [
            "core/screenName": "PlistMac",
            "core/port": 24800,
            "core/tlsEnabled": true
        ])

        let conf = DeskflowConfigParser.parseConf("""
        [core]
        lastRole = server
        port = 24899
        """)

        let layoutConf = DeskflowConfigParser.parseConf("""
        section: screens
            PlistMac:
            WindowsPC:
        end
        section: links
            PlistMac:
                right = WindowsPC
        end
        """)

        let merged = DeskflowConfigParser.merge(
            plist: plist,
            conf: conf,
            serverLayoutConf: layoutConf
        )
        XCTAssertEqual(merged.role, .server)
        XCTAssertEqual(merged.screenName, "PlistMac")
        XCTAssertEqual(merged.port, 24899)
        XCTAssertEqual(merged.tlsEnabled, true)
        XCTAssertEqual(merged.layout.screens, ["PlistMac", "WindowsPC"])
        XCTAssertEqual(merged.layout.links.count, 1)
    }

    // MARK: - Permission Denied Detection

    func testExplicitExternalConfigOffWinsAndHidesExternalPath() {
        let plist = DeskflowConfigParser.parse(plistDictionary: [
            "externalConfig": true,
            "externalConfigFile": "/tmp/old-layout.conf"
        ])
        XCTAssertEqual(DeskflowConfigParser.enabledExternalConfigPath(in: plist), "/tmp/old-layout.conf")

        let conf = DeskflowConfigParser.parseConf("""
        [server]
        externalConfig = false
        """)
        let merged = DeskflowConfigParser.merge(plist: plist, conf: conf)
        XCTAssertFalse(merged.useExternalConfig)
        XCTAssertNil(DeskflowConfigParser.enabledExternalConfigPath(in: merged))
    }

    func testPermissionDeniedErrorDetection() {
        let cocoaDenied = NSError(
            domain: NSCocoaErrorDomain,
            code: CocoaError.fileReadNoPermission.rawValue
        )
        let posixPerm = NSError(
            domain: NSPOSIXErrorDomain,
            code: Int(POSIXErrorCode.EPERM.rawValue)
        )
        let posixAccess = NSError(
            domain: NSPOSIXErrorDomain,
            code: Int(POSIXErrorCode.EACCES.rawValue)
        )
        let wrapped = NSError(
            domain: NSCocoaErrorDomain,
            code: CocoaError.fileReadUnknown.rawValue,
            userInfo: [NSUnderlyingErrorKey: posixPerm]
        )
        let missing = NSError(
            domain: NSCocoaErrorDomain,
            code: CocoaError.fileReadNoSuchFile.rawValue
        )

        XCTAssertTrue(DeskflowConfigParser.isPermissionDeniedError(cocoaDenied))
        XCTAssertTrue(DeskflowConfigParser.isPermissionDeniedError(posixPerm))
        XCTAssertTrue(DeskflowConfigParser.isPermissionDeniedError(posixAccess))
        XCTAssertTrue(DeskflowConfigParser.isPermissionDeniedError(wrapped))
        XCTAssertFalse(DeskflowConfigParser.isPermissionDeniedError(missing))
    }

    // MARK: - deskflow-core CLI Argument Builder

    func testBuildsHeadlessServerArguments() {
        let settings = DeskflowParsedSettings(
            role: .server,
            screenName: "StudioMac",
            bindInterface: "192.168.1.5",
            configuredPort: 24800,
            tlsEnabled: true,
            useExternalConfig: true,
            externalConfigPath: "/Users/alex/Library/Deskflow/Deskflow.conf"
        )
        let config = DeskflowConfiguration(launchMode: .headlessCore)

        let result = DeskflowConfigParser.buildCoreArguments(
            settings: settings,
            configuration: config
        )

        XCTAssertEqual(
            result,
            .success(
                DeskflowCoreLaunchPlan(
                    role: .server,
                    arguments: [
                        "server",
                        "--name", "StudioMac",
                        "--address", "192.168.1.5:24800",
                        "--config", "/Users/alex/Library/Deskflow/Deskflow.conf",
                        "--enable-crypto"
                    ]
                )
            )
        )
    }

    func testBuildsHeadlessServerArgumentsWithDefaultInterfaceAndTLSDisabled() {
        let settings = DeskflowParsedSettings(
            role: .server,
            configuredPort: 24805,
            tlsEnabled: false
        )
        let config = DeskflowConfiguration(
            launchMode: .headlessCore,
            customScreenName: "OverrideMac",
            customServerConfigPath: "/tmp/deskflow-server.conf"
        )

        let result = DeskflowConfigParser.buildCoreArguments(
            settings: settings,
            configuration: config,
            fallbackScreenName: "FallbackHost"
        )

        XCTAssertEqual(
            result,
            .success(
                DeskflowCoreLaunchPlan(
                    role: .server,
                    arguments: [
                        "server",
                        "--name", "OverrideMac",
                        "--address", ":24805",
                        "--config", "/tmp/deskflow-server.conf",
                        "--disable-crypto"
                    ]
                )
            )
        )
    }

    func testBuildsHeadlessClientArgumentsAndFormatsTargets() {
        let settings = DeskflowParsedSettings(
            role: .client,
            screenName: "Laptop",
            serverAddress: "192.168.1.10",
            configuredPort: 24800,
            tlsEnabled: true
        )
        let config = DeskflowConfiguration(launchMode: .headlessCore)

        let result = DeskflowConfigParser.buildCoreArguments(
            settings: settings,
            configuration: config
        )

        XCTAssertEqual(
            result,
            .success(
                DeskflowCoreLaunchPlan(
                    role: .client,
                    arguments: [
                        "client",
                        "--name", "Laptop",
                        "--enable-crypto",
                        "192.168.1.10:24800"
                    ]
                )
            )
        )

        // Preserves explicit port and brackets IPv6 addresses properly.
        XCTAssertEqual(
            DeskflowConfigParser.formatClientServerTarget(address: "192.168.1.10:24900", port: 24800),
            "192.168.1.10:24900"
        )
        XCTAssertEqual(
            DeskflowConfigParser.formatClientServerTarget(address: "fe80::1", port: 24800),
            "[fe80::1]:24800"
        )
        XCTAssertEqual(
            DeskflowConfigParser.formatClientServerTarget(address: "[fe80::1]:24801", port: 24800),
            "[fe80::1]:24801"
        )
        XCTAssertEqual(
            DeskflowConfigParser.formatServerBindAddress(interface: "::1", port: 24800),
            "[::1]:24800"
        )
    }

    func testCoreArgumentValidationErrors() {
        let emptySettings = DeskflowParsedSettings()
        let config = DeskflowConfiguration(launchMode: .headlessCore)

        XCTAssertEqual(
            DeskflowConfigParser.buildCoreArguments(settings: emptySettings, configuration: config),
            .failure(.unconfiguredRole)
        )

        let serverWithoutConfig = DeskflowParsedSettings(role: .server)
        XCTAssertEqual(
            DeskflowConfigParser.buildCoreArguments(settings: serverWithoutConfig, configuration: config),
            .failure(.missingServerConfig)
        )

        let clientWithoutHost = DeskflowParsedSettings(role: .client)
        XCTAssertEqual(
            DeskflowConfigParser.buildCoreArguments(settings: clientWithoutHost, configuration: config),
            .failure(.missingServerAddress)
        )
    }

    // MARK: - Status & Menu Bar Formatting

    func testStatusLineAndMenuBarTitleFormatting() {
        let disabledConfig = DeskflowConfiguration(isEnabled: false)
        let installedServerRunning = DeskflowStatusSnapshot(
            isInstalled: true,
            applicationPath: "/Applications/Deskflow.app",
            coreBinaryPath: "/Applications/Deskflow.app/Contents/MacOS/deskflow-core",
            runState: .runningApp,
            isCoreDaemonActive: true,
            settings: DeskflowParsedSettings(
                role: .server,
                layout: DeskflowScreenLayout(screens: ["mac", "linux"])
            )
        )

        XCTAssertEqual(
            DeskflowConfigParser.formatStatusLine(snapshot: installedServerRunning, configuration: disabledConfig),
            "Off"
        )
        XCTAssertNil(
            DeskflowConfigParser.formatMenuBarTitle(snapshot: installedServerRunning, configuration: disabledConfig)
        )

        let enabledConfig = DeskflowConfiguration(isEnabled: true, menuBarLabelStyle: .compactStatus)
        XCTAssertEqual(
            DeskflowConfigParser.formatStatusLine(snapshot: .notDetected, configuration: enabledConfig),
            "Deskflow not installed"
        )
        XCTAssertEqual(
            DeskflowConfigParser.formatMenuBarTitle(snapshot: .notDetected, configuration: enabledConfig),
            "Off"
        )

        XCTAssertEqual(
            DeskflowConfigParser.formatStatusLine(snapshot: installedServerRunning, configuration: enabledConfig),
            "Server · App · 2 screens"
        )
        XCTAssertEqual(
            DeskflowConfigParser.formatMenuBarTitle(snapshot: installedServerRunning, configuration: enabledConfig),
            "Server"
        )

        let clientHeadless = DeskflowStatusSnapshot(
            isInstalled: true,
            runState: .runningHeadlessCore(managedByDieuthyno: true),
            settings: DeskflowParsedSettings(role: .client, serverAddress: "192.168.1.20")
        )
        XCTAssertEqual(
            DeskflowConfigParser.formatStatusLine(snapshot: clientHeadless, configuration: enabledConfig),
            "Client · 192.168.1.20"
        )
        XCTAssertEqual(
            DeskflowConfigParser.formatMenuBarTitle(snapshot: clientHeadless, configuration: enabledConfig),
            "Client"
        )

        let stoppedServer = DeskflowStatusSnapshot(
            isInstalled: true,
            runState: .stopped,
            settings: DeskflowParsedSettings(role: .server)
        )
        XCTAssertEqual(
            DeskflowConfigParser.formatStatusLine(snapshot: stoppedServer, configuration: enabledConfig),
            "Stopped · Server"
        )
        XCTAssertEqual(
            DeskflowConfigParser.formatMenuBarTitle(snapshot: stoppedServer, configuration: enabledConfig),
            "Off"
        )

        let iconOnlyConfig = DeskflowConfiguration(isEnabled: true, menuBarLabelStyle: .iconOnly)
        XCTAssertNil(
            DeskflowConfigParser.formatMenuBarTitle(snapshot: installedServerRunning, configuration: iconOnlyConfig)
        )
    }

    // MARK: - RunState & NetworkInfo

    func testRunStateResolutionAndNetworkInfo() {
        XCTAssertEqual(
            DeskflowRunState.resolve(isAppRunning: false, isCoreDaemonRunning: false, isManagedCoreRunning: false),
            .stopped
        )
        XCTAssertEqual(
            DeskflowRunState.resolve(isAppRunning: true, isCoreDaemonRunning: true, isManagedCoreRunning: false),
            .runningApp
        )
        XCTAssertEqual(
            DeskflowRunState.resolve(isAppRunning: false, isCoreDaemonRunning: true, isManagedCoreRunning: false),
            .runningHeadlessCore(managedByDieuthyno: false)
        )
        XCTAssertEqual(
            DeskflowRunState.resolve(isAppRunning: false, isCoreDaemonRunning: true, isManagedCoreRunning: true),
            .runningHeadlessCore(managedByDieuthyno: true)
        )

        let fullNet = DeskflowNetworkInfo(hostName: "macbook.local", primaryIPv4: "192.168.1.50")
        XCTAssertEqual(fullNet.preferredPairingTarget, "192.168.1.50")
        XCTAssertEqual(fullNet.pairingSummary, "192.168.1.50 · macbook.local")

        let hostOnly = DeskflowNetworkInfo(hostName: "macbook.local", primaryIPv4: nil)
        XCTAssertEqual(hostOnly.preferredPairingTarget, "macbook.local")
        XCTAssertEqual(hostOnly.pairingSummary, "macbook.local")
    }

    // MARK: - Configuration Codable

    func testConfigurationCodableRoundTripAndTolerantDecoding() throws {
        let original = DeskflowConfiguration(
            isEnabled: true,
            launchMode: .headlessCore,
            menuBarLabelStyle: .iconOnly,
            toggleShortcut: GlobalHotkey(keyCode: 2, modifiers: [.command, .option]),
            preferredRoleOverride: .client,
            customScreenName: "MacMini",
            customServerAddress: "10.0.0.5",
            customServerConfigPath: "/Users/alex/Deskflow.conf",
            autoConnectEnabled: true,
            trustedWiFiSSIDs: ["ThinAir", "ThinAir-5G"],
            disconnectGracePeriodMinutes: 5
        )

        let encoded = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(DeskflowConfiguration.self, from: encoded)
        XCTAssertEqual(decoded, original)

        let partial = try JSONDecoder().decode(DeskflowConfiguration.self, from: Data("{}".utf8))
        XCTAssertEqual(partial, DeskflowConfiguration())
        XCTAssertFalse(partial.autoConnectEnabled)
        XCTAssertEqual(partial.trustedWiFiSSIDs, [])
        XCTAssertEqual(partial.disconnectGracePeriodMinutes, 5)
    }

    // MARK: - Network Auto-Connect Configuration & State Machine

    func testTrustedSSIDNormalizationMatchingAndGracePeriodClamping() {
        var config = DeskflowConfiguration(
            autoConnectEnabled: true,
            trustedWiFiSSIDs: ["  ThinAir ", "thinair", "", "Office-5G"],
            disconnectGracePeriodMinutes: 0
        )

        XCTAssertEqual(config.trustedWiFiSSIDs, ["ThinAir", "Office-5G"])
        XCTAssertEqual(config.disconnectGracePeriodMinutes, DeskflowConfiguration.minDisconnectGracePeriodMinutes)
        XCTAssertTrue(config.matchesTrustedWiFiSSID("ThinAir"))
        XCTAssertTrue(config.matchesTrustedWiFiSSID("  thinair  "))
        XCTAssertFalse(config.matchesTrustedWiFiSSID("CafeWiFi"))
        XCTAssertFalse(config.matchesTrustedWiFiSSID(nil))

        config.addTrustedWiFiSSID("thinair")
        XCTAssertEqual(config.trustedWiFiSSIDs, ["ThinAir", "Office-5G"])

        config.addTrustedWiFiSSID("StudioWiFi")
        XCTAssertEqual(config.trustedWiFiSSIDs, ["ThinAir", "Office-5G", "StudioWiFi"])

        config.removeTrustedWiFiSSID("office-5g")
        XCTAssertEqual(config.trustedWiFiSSIDs, ["ThinAir", "StudioWiFi"])

        let highClamped = DeskflowConfiguration(disconnectGracePeriodMinutes: 999)
        XCTAssertEqual(highClamped.disconnectGracePeriodMinutes, DeskflowConfiguration.maxDisconnectGracePeriodMinutes)
    }

    func testAutoConnectStartsOnTrustedNetworkAndQuitsAfterFiveMinuteGracePeriod() {
        var sm = DeskflowAutoConnectStateMachine()
        let config = DeskflowConfiguration(
            isEnabled: true,
            autoConnectEnabled: true,
            trustedWiFiSSIDs: ["ThinAir"],
            disconnectGracePeriodMinutes: 5
        )
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)

        // Idle away from home — stays stopped.
        let away = sm.evaluate(
            now: t0,
            observation: .connected(ssid: "CafeWiFi"),
            isSharingActive: false,
            config: config
        )
        XCTAssertEqual(away.status, .idleOffNetwork(currentSSID: "CafeWiFi"))
        XCTAssertEqual(away.action, .none)
        XCTAssertNil(away.nextDeadline)

        // Arrives home on ThinAir -> starts Deskflow once.
        let arrived = sm.evaluate(
            now: t0.addingTimeInterval(10),
            observation: .connected(ssid: "ThinAir"),
            isSharingActive: false,
            config: config
        )
        XCTAssertEqual(arrived.status, .connectedTrusted(ssid: "ThinAir"))
        XCTAssertEqual(arrived.action, .startSharing(reasonSSID: "ThinAir"))
        XCTAssertNil(arrived.nextDeadline)

        // While Deskflow is starting (or already triggered), do not double-trigger.
        let stillStarting = sm.evaluate(
            now: t0.addingTimeInterval(11),
            observation: .connected(ssid: "ThinAir"),
            isSharingActive: false,
            config: config
        )
        XCTAssertEqual(stillStarting.action, .none)

        // Now Deskflow is running on ThinAir.
        let running = sm.evaluate(
            now: t0.addingTimeInterval(12),
            observation: .connected(ssid: "ThinAir"),
            isSharingActive: true,
            config: config
        )
        XCTAssertEqual(running.status, .connectedTrusted(ssid: "ThinAir"))
        XCTAssertEqual(running.action, .none)

        // Leaves ThinAir at t0 + 100 -> enters 5-minute grace period (300s).
        let leaveTime = t0.addingTimeInterval(100)
        let left = sm.evaluate(
            now: leaveTime,
            observation: .disconnected,
            isSharingActive: true,
            config: config
        )
        let expectedDeadline = leaveTime.addingTimeInterval(300)
        XCTAssertEqual(
            left.status,
            .pendingQuit(currentSSID: nil, quitAt: expectedDeadline, remainingSeconds: 300)
        )
        XCTAssertEqual(left.action, .none)
        XCTAssertEqual(left.nextDeadline, expectedDeadline)

        // Still off ThinAir at 4m 59s -> still waiting, no quit yet.
        let almost = sm.evaluate(
            now: leaveTime.addingTimeInterval(299),
            observation: .connected(ssid: "CafeWiFi"),
            isSharingActive: true,
            config: config
        )
        XCTAssertEqual(
            almost.status,
            .pendingQuit(currentSSID: "CafeWiFi", quitAt: expectedDeadline, remainingSeconds: 1)
        )
        XCTAssertEqual(almost.action, .none)
        XCTAssertEqual(almost.nextDeadline, expectedDeadline)

        // Reaches 5m 00s off ThinAir -> quits Deskflow.
        let expired = sm.evaluate(
            now: expectedDeadline,
            observation: .connected(ssid: "CafeWiFi"),
            isSharingActive: true,
            config: config
        )
        XCTAssertEqual(expired.status, .idleOffNetwork(currentSSID: "CafeWiFi"))
        XCTAssertEqual(expired.action, .stopSharing)
        XCTAssertNil(expired.nextDeadline)
    }

    func testAutoConnectReconnectingBeforeGracePeriodCancelsQuit() {
        var sm = DeskflowAutoConnectStateMachine()
        let config = DeskflowConfiguration(
            isEnabled: true,
            autoConnectEnabled: true,
            trustedWiFiSSIDs: ["ThinAir"],
            disconnectGracePeriodMinutes: 5
        )
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)

        _ = sm.evaluate(now: t0, observation: .connected(ssid: "ThinAir"), isSharingActive: true, config: config)

        let dropped = sm.evaluate(
            now: t0.addingTimeInterval(60),
            observation: .disconnected,
            isSharingActive: true,
            config: config
        )
        XCTAssertTrue(dropped.status.isPendingQuit)
        XCTAssertNotNil(dropped.nextDeadline)

        // Brief Wi-Fi drop recovers after 2 minutes -> grace timer is cancelled, Deskflow stays running.
        let recovered = sm.evaluate(
            now: t0.addingTimeInterval(180),
            observation: .connected(ssid: "ThinAir"),
            isSharingActive: true,
            config: config
        )
        XCTAssertEqual(recovered.status, .connectedTrusted(ssid: "ThinAir"))
        XCTAssertEqual(recovered.action, .none)
        XCTAssertNil(recovered.nextDeadline)
        XCTAssertNil(sm.pendingQuitDeadline)
    }

    func testAutoConnectNeverQuitsWhenLocationPermissionIsMissing() {
        var sm = DeskflowAutoConnectStateMachine()
        let config = DeskflowConfiguration(
            isEnabled: true,
            autoConnectEnabled: true,
            trustedWiFiSSIDs: ["ThinAir"],
            disconnectGracePeriodMinutes: 5
        )
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)

        // Even if a grace timer was running, revoking Location permission must never cause a blind quit.
        _ = sm.evaluate(now: t0, observation: .disconnected, isSharingActive: true, config: config)
        XCTAssertNotNil(sm.pendingQuitDeadline)

        let redacted = sm.evaluate(
            now: t0.addingTimeInterval(600),
            observation: .permissionRequired,
            isSharingActive: true,
            config: config
        )
        XCTAssertEqual(redacted.status, .needsLocationPermission)
        XCTAssertEqual(redacted.action, .none)
        XCTAssertNil(redacted.nextDeadline)
        XCTAssertNil(sm.pendingQuitDeadline)
    }

    func testAutoConnectRespectsManualStopAndExternalQuitUntilLeavingTrustedNetwork() {
        var sm = DeskflowAutoConnectStateMachine()
        let config = DeskflowConfiguration(
            isEnabled: true,
            autoConnectEnabled: true,
            trustedWiFiSSIDs: ["ThinAir"],
            disconnectGracePeriodMinutes: 5
        )
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)

        _ = sm.evaluate(now: t0, observation: .connected(ssid: "ThinAir"), isSharingActive: true, config: config)

        // User manually clicks Stop while on ThinAir -> should NOT auto-relaunch.
        sm.recordManualStop(observation: .connected(ssid: "ThinAir"), config: config)
        let suppressed = sm.evaluate(
            now: t0.addingTimeInterval(5),
            observation: .connected(ssid: "ThinAir"),
            isSharingActive: false,
            config: config
        )
        XCTAssertEqual(suppressed.status, .suppressedManualStop(ssid: "ThinAir"))
        XCTAssertEqual(suppressed.action, .none)

        // Leaving ThinAir clears suppression so returning later auto-starts again.
        _ = sm.evaluate(
            now: t0.addingTimeInterval(60),
            observation: .disconnected,
            isSharingActive: false,
            config: config
        )
        let rejoined = sm.evaluate(
            now: t0.addingTimeInterval(120),
            observation: .connected(ssid: "ThinAir"),
            isSharingActive: false,
            config: config
        )
        XCTAssertEqual(rejoined.action, .startSharing(reasonSSID: "ThinAir"))

        // Deskflow runs, then user quits Deskflow.app directly (Cmd+Q) while staying on ThinAir.
        _ = sm.evaluate(
            now: t0.addingTimeInterval(125),
            observation: .connected(ssid: "ThinAir"),
            isSharingActive: true,
            config: config
        )
        let externalQuit = sm.evaluate(
            now: t0.addingTimeInterval(150),
            observation: .connected(ssid: "ThinAir"),
            isSharingActive: false,
            config: config
        )
        XCTAssertEqual(externalQuit.status, .suppressedManualStop(ssid: "ThinAir"))
        XCTAssertEqual(externalQuit.action, .none)
    }

    func testAutoConnectRespectsManualStartAwayFromTrustedNetwork() {
        var sm = DeskflowAutoConnectStateMachine()
        let config = DeskflowConfiguration(
            isEnabled: true,
            autoConnectEnabled: true,
            trustedWiFiSSIDs: ["ThinAir"],
            disconnectGracePeriodMinutes: 5
        )
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)

        sm.recordManualStart(observation: .connected(ssid: "HotelWiFi"), config: config)
        let manual = sm.evaluate(
            now: t0,
            observation: .connected(ssid: "HotelWiFi"),
            isSharingActive: true,
            config: config
        )
        XCTAssertEqual(manual.status, .runningManualOverride(currentSSID: "HotelWiFi"))
        XCTAssertEqual(manual.action, .none)
        XCTAssertNil(manual.nextDeadline)

        // Even 10 minutes later, a manually started session off-network is not auto-quit.
        let later = sm.evaluate(
            now: t0.addingTimeInterval(600),
            observation: .connected(ssid: "HotelWiFi"),
            isSharingActive: true,
            config: config
        )
        XCTAssertEqual(later.status, .runningManualOverride(currentSSID: "HotelWiFi"))
        XCTAssertEqual(later.action, .none)

        // Joining ThinAir clears manual override so leaving ThinAir later resumes normal auto-quit.
        _ = sm.evaluate(
            now: t0.addingTimeInterval(700),
            observation: .connected(ssid: "ThinAir"),
            isSharingActive: true,
            config: config
        )
        XCTAssertFalse(sm.manualStartOverride)

        let leftHome = sm.evaluate(
            now: t0.addingTimeInterval(800),
            observation: .disconnected,
            isSharingActive: true,
            config: config
        )
        XCTAssertTrue(leftHome.status.isPendingQuit)
    }

    func testAutoConnectSleepWakeAndGracePeriodShorteningAndFormatting() {
        var sm = DeskflowAutoConnectStateMachine()
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        var config = DeskflowConfiguration(
            isEnabled: true,
            autoConnectEnabled: true,
            trustedWiFiSSIDs: ["ThinAir"],
            disconnectGracePeriodMinutes: 10
        )

        let startedGrace = sm.evaluate(
            now: t0,
            observation: .disconnected,
            isSharingActive: true,
            config: config
        )
        XCTAssertEqual(startedGrace.nextDeadline, t0.addingTimeInterval(600))

        // Shortening grace period to 2 minutes caps the existing deadline.
        config.disconnectGracePeriodMinutes = 2
        let shortened = sm.evaluate(
            now: t0.addingTimeInterval(30),
            observation: .disconnected,
            isSharingActive: true,
            config: config
        )
        XCTAssertEqual(shortened.nextDeadline, t0.addingTimeInterval(150))

        // Waking from sleep well past the wall-clock deadline quits immediately.
        let wokeLate = sm.evaluate(
            now: t0.addingTimeInterval(900),
            observation: .disconnected,
            isSharingActive: true,
            config: config
        )
        XCTAssertEqual(wokeLate.action, .stopSharing)

        XCTAssertEqual(DeskflowAutoConnectStateMachine.formatCountdown(seconds: 272), "4:32")
        XCTAssertEqual(DeskflowAutoConnectStateMachine.formatCountdown(seconds: 42), "42s")
        XCTAssertEqual(
            DeskflowAutoConnectStateMachine.formatStatusSummary(
                status: .pendingQuit(currentSSID: "CafeWiFi", quitAt: t0.addingTimeInterval(125), remainingSeconds: 125),
                now: t0
            ),
            "On CafeWiFi · Quitting in 2:05"
        )
    }

    func testParserHandlesNumericCoreModeBindHostPortAndInlineHashInValues() {
        let serverConf = """
        [core]
        coreMode = 1
        screenName = Studio#1 # primary desk
        interface = 192.168.1.10:24805
        """
        let serverParsed = DeskflowConfigParser.parseConf(serverConf)
        XCTAssertEqual(serverParsed.role, .server)
        XCTAssertEqual(serverParsed.screenName, "Studio#1")
        XCTAssertEqual(
            DeskflowConfigParser.formatServerBindAddress(interface: serverParsed.bindInterface, port: 24800),
            "192.168.1.10:24805"
        )
        XCTAssertEqual(
            DeskflowConfigParser.formatServerBindAddress(interface: "[::1]:24809", port: 24800),
            "[::1]:24809"
        )
        XCTAssertEqual(
            DeskflowConfigParser.formatServerBindAddress(interface: ":24810", port: 24800),
            ":24810"
        )

        let clientParsed = DeskflowConfigParser.parse(plistDictionary: [
            "core": ["coreMode": 2],
            "client": ["remoteHost": "10.0.0.2"]
        ])
        XCTAssertEqual(clientParsed.role, .client)
        XCTAssertEqual(clientParsed.serverAddress, "10.0.0.2")
    }

    func testAutoConnectRecordsStartFailureWithoutReportingGreenConnected() {
        var sm = DeskflowAutoConnectStateMachine()
        let config = DeskflowConfiguration(
            isEnabled: true,
            autoConnectEnabled: true,
            trustedWiFiSSIDs: ["HomeWiFi"],
            disconnectGracePeriodMinutes: 5
        )
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)

        let trigger = sm.evaluate(
            now: t0,
            observation: .connected(ssid: "HomeWiFi"),
            isSharingActive: false,
            config: config
        )
        XCTAssertEqual(trigger.action, .startSharing(reasonSSID: "HomeWiFi"))

        // Auto-start failed -> should report startFailed and not tight-loop retrying.
        sm.recordAutoStartFailed(ssid: "HomeWiFi")
        let afterFail = sm.evaluate(
            now: t0.addingTimeInterval(2),
            observation: .connected(ssid: "HomeWiFi"),
            isSharingActive: false,
            config: config
        )
        XCTAssertEqual(afterFail.status, .startFailed(ssid: "HomeWiFi"))
        XCTAssertEqual(afterFail.action, .none)
        XCTAssertEqual(
            DeskflowAutoConnectStateMachine.formatStatusSummary(status: afterFail.status, now: t0),
            "Auto-start failed on HomeWiFi"
        )

        // If Deskflow later starts (e.g. manually), failure clears and status returns to connected.
        let recovered = sm.evaluate(
            now: t0.addingTimeInterval(10),
            observation: .connected(ssid: "HomeWiFi"),
            isSharingActive: true,
            config: config
        )
        XCTAssertEqual(recovered.status, .connectedTrusted(ssid: "HomeWiFi"))
    }
}
