import Foundation
import XCTest
@testable import DieuthynoCore

final class TailscaleTests: XCTestCase {
    // MARK: - Configuration

    func testDefaultConfigurationAndCodableRoundTrip() throws {
        let defaults = TailscaleConfiguration()
        XCTAssertTrue(defaults.isEnabled)
        XCTAssertNil(defaults.toggleShortcut)
        XCTAssertEqual(defaults.menuBarStyle, .exitNodeOnly)
        XCTAssertFalse(defaults.showOfflinePeers)
        XCTAssertTrue(defaults.allowExitNodeLANAccess)
        XCTAssertNil(defaults.customCLIPath)
        XCTAssertFalse(defaults.openDirectActionTogglesConnection)
        XCTAssertEqual(defaults.pollIntervalSeconds, TailscaleConfiguration.defaultPollIntervalSeconds)

        var custom = TailscaleConfiguration(
            isEnabled: false,
            toggleShortcut: GlobalHotkey(keyCode: 17, modifiers: [.option, .command]),
            menuBarStyle: .statusText,
            showOfflinePeers: true,
            allowExitNodeLANAccess: false,
            customCLIPath: "  /opt/homebrew/bin/tailscale  ",
            openDirectActionTogglesConnection: true,
            pollIntervalSeconds: 5
        )
        XCTAssertEqual(custom.customCLIPath, "/opt/homebrew/bin/tailscale")
        XCTAssertEqual(custom.pollIntervalSeconds, TailscaleConfiguration.minPollIntervalSeconds)

        custom.pollIntervalSeconds = 9999
        XCTAssertEqual(custom.pollIntervalSeconds, TailscaleConfiguration.maxPollIntervalSeconds)

        let data = try JSONEncoder().encode(custom)
        let decoded = try JSONDecoder().decode(TailscaleConfiguration.self, from: data)
        XCTAssertEqual(decoded, custom)
    }

    func testEmptyOrUnknownConfigurationFieldsFallBackCleanly() throws {
        let empty = try JSONDecoder().decode(TailscaleConfiguration.self, from: Data("{}".utf8))
        XCTAssertEqual(empty, TailscaleConfiguration())

        let bogus = """
        {
            "menuBarStyle": "nonexistent",
            "customCLIPath": "   ",
            "pollIntervalSeconds": -50
        }
        """
        let decoded = try JSONDecoder().decode(TailscaleConfiguration.self, from: Data(bogus.utf8))
        XCTAssertEqual(decoded.menuBarStyle, .exitNodeOnly)
        XCTAssertNil(decoded.customCLIPath)
        XCTAssertEqual(decoded.pollIntervalSeconds, TailscaleConfiguration.minPollIntervalSeconds)
    }

    // MARK: - Status JSON Parsing

    func testParseRunningStatusJSONSortsPeersAndResolvesExitNode() throws {
        let json = """
        {
            "Version": "1.82.0-t1234",
            "BackendState": "Running",
            "AuthURL": "",
            "MagicDNSSuffix": "tail9c12.ts.net",
            "CurrentTailnet": {
                "Name": "example.com",
                "MagicDNSSuffix": "tail9c12.ts.net"
            },
            "Health": ["  ", "Some devices need key renewal"],
            "Self": {
                "ID": "self-1",
                "HostName": "macbook-pro",
                "DNSName": "macbook-pro.tail9c12.ts.net.",
                "OS": "macOS",
                "TailscaleIPs": ["100.64.0.10", "fd7a:115c:a1e0::10"],
                "Online": true
            },
            "ExitNodeStatus": {
                "ID": "node-exit",
                "Online": true,
                "TailscaleIPs": ["100.64.0.99"]
            },
            "Peer": {
                "key-z": {
                    "ID": "node-offline",
                    "HostName": "alpha-offline",
                    "DNSName": "alpha-offline.tail9c12.ts.net.",
                    "OS": "windows",
                    "TailscaleIPs": ["100.64.0.50"],
                    "Online": false,
                    "ExitNodeOption": false
                },
                "key-b": {
                    "ID": "node-hermes",
                    "HostName": "hermes",
                    "DNSName": "hermes.tail9c12.ts.net.",
                    "OS": "linux",
                    "TailscaleIPs": ["100.64.0.20"],
                    "Online": true,
                    "Active": true,
                    "ExitNodeOption": true,
                    "Relay": "syd"
                },
                "key-a": {
                    "ID": "node-exit",
                    "HostName": "tokyo-vps",
                    "DNSName": "tokyo-vps.tail9c12.ts.net.",
                    "OS": "linux",
                    "TailscaleIPs": ["100.64.0.99"],
                    "Online": true,
                    "ExitNode": true,
                    "ExitNodeOption": true
                },
                "key-c": {
                    "ID": "node-iphone",
                    "HostName": "iphone",
                    "DNSName": "iphone.tail9c12.ts.net.",
                    "OS": "iOS",
                    "TailscaleIPs": ["100.64.0.30"],
                    "Online": true,
                    "ExitNodeOption": false
                }
            }
        }
        """

        let snapshot = try TailscaleStatusParser.parseStatusJSON(
            Data(json.utf8),
            cliPath: "/Applications/Tailscale.app/Contents/MacOS/Tailscale",
            appPath: "/Applications/Tailscale.app"
        )

        XCTAssertTrue(snapshot.isInstalled)
        XCTAssertTrue(snapshot.isConnected)
        XCTAssertEqual(snapshot.backendState, .running)
        XCTAssertEqual(snapshot.version, "1.82.0-t1234")
        XCTAssertEqual(snapshot.tailnetName, "example.com")
        XCTAssertEqual(snapshot.selfNode?.displayName, "macbook-pro")
        XCTAssertEqual(snapshot.selfNode?.dnsName, "macbook-pro.tail9c12.ts.net")
        XCTAssertEqual(snapshot.primaryIPv4, "100.64.0.10")
        XCTAssertEqual(snapshot.healthWarnings, ["Some devices need key renewal"])
        XCTAssertEqual(snapshot.onlinePeerCount, 3)
        XCTAssertEqual(snapshot.activeExitNode?.id, "node-exit")
        XCTAssertTrue(snapshot.exitNodeOnline)
        XCTAssertEqual(snapshot.exitNodeOptions.map(\.id), ["node-exit", "node-hermes"])

        // Order: active exit node first, then online peers alphabetically, then offline peers.
        XCTAssertEqual(snapshot.peers.map(\.displayName), ["tokyo-vps", "hermes", "iphone", "alpha-offline"])
    }

    func testMenuBarTitleFormatting() {
        let exitPeer = TailscalePeer(
            id: "exit-1",
            hostName: "tokyo",
            dnsName: "tokyo.tail.ts.net",
            tailscaleIPs: ["100.64.0.99"],
            isOnline: true,
            offersExitNode: true,
            isActiveExitNode: true
        )
        let normalPeer = TailscalePeer(
            id: "p-2",
            hostName: "hermes",
            dnsName: "hermes.tail.ts.net",
            tailscaleIPs: ["100.64.0.2"],
            isOnline: true
        )
        let selfNode = TailscaleSelfNode(
            id: "self",
            hostName: "mac",
            dnsName: "mac.tail.ts.net",
            tailscaleIPs: ["100.64.0.1"]
        )

        let connectedWithExit = TailscaleStatusSnapshot(
            cliPath: "/usr/local/bin/tailscale",
            backendState: .running,
            selfNode: selfNode,
            peers: [exitPeer, normalPeer],
            exitNodeID: "exit-1",
            exitNodeOnline: true,
            daemonReachable: true
        )

        XCTAssertNil(TailscaleStatusParser.formatMenuBarTitle(snapshot: connectedWithExit, style: .iconOnly))
        XCTAssertEqual(TailscaleStatusParser.formatMenuBarTitle(snapshot: connectedWithExit, style: .exitNodeOnly), "tokyo")
        XCTAssertEqual(TailscaleStatusParser.formatMenuBarTitle(snapshot: connectedWithExit, style: .statusText), "tokyo")
        XCTAssertEqual(TailscaleStatusParser.formatMenuBarTitle(snapshot: connectedWithExit, style: .ipAddress), "100.64.0.1")

        let connectedNoExit = TailscaleStatusSnapshot(
            cliPath: "/usr/local/bin/tailscale",
            backendState: .running,
            selfNode: selfNode,
            peers: [normalPeer],
            daemonReachable: true
        )
        XCTAssertNil(TailscaleStatusParser.formatMenuBarTitle(snapshot: connectedNoExit, style: .exitNodeOnly))
        XCTAssertEqual(TailscaleStatusParser.formatMenuBarTitle(snapshot: connectedNoExit, style: .statusText), "On · 1")

        let stopped = TailscaleStatusSnapshot(
            cliPath: "/usr/local/bin/tailscale",
            backendState: .stopped,
            daemonReachable: true
        )
        XCTAssertNil(TailscaleStatusParser.formatMenuBarTitle(snapshot: stopped, style: .exitNodeOnly))
        XCTAssertEqual(TailscaleStatusParser.formatMenuBarTitle(snapshot: stopped, style: .statusText), "Off")
        XCTAssertNil(TailscaleStatusParser.formatMenuBarTitle(snapshot: stopped, style: .ipAddress))
    }

    func testCLIArgumentBuilders() {
        // Any flag here makes the CLI refuse to connect once an exit node has been used.
        XCTAssertEqual(TailscaleStatusParser.connectArguments, ["up"])

        XCTAssertEqual(
            TailscaleStatusParser.exitNodeArguments(target: "100.64.0.99", allowLANAccess: true),
            ["set", "--exit-node=100.64.0.99", "--exit-node-allow-lan-access=true"]
        )
        XCTAssertEqual(
            TailscaleStatusParser.exitNodeArguments(target: "tokyo", allowLANAccess: false),
            ["set", "--exit-node=tokyo", "--exit-node-allow-lan-access=false"]
        )
        XCTAssertEqual(
            TailscaleStatusParser.exitNodeArguments(target: nil, allowLANAccess: true),
            ["set", "--exit-node="]
        )

        XCTAssertEqual(
            TailscaleStatusParser.taildropArguments(
                filePaths: ["/tmp/a.png", "/tmp/b.pdf"],
                peerTarget: "100.64.0.20"
            ),
            ["file", "cp", "/tmp/a.png", "/tmp/b.pdf", "100.64.0.20:"]
        )
        XCTAssertNil(TailscaleStatusParser.taildropArguments(filePaths: [], peerTarget: "100.64.0.20"))
        XCTAssertNil(TailscaleStatusParser.taildropArguments(filePaths: ["/tmp/a.png"], peerTarget: "  "))
    }

    // MARK: - Location Formatting & Mullvad Exit Node Grouping

    func testLocationFlagEmojiAndDisplayFormatting() {
        XCTAssertEqual(TailscaleLocation.flagEmoji(forCountryCode: "AU"), "🇦🇺")
        XCTAssertEqual(TailscaleLocation.flagEmoji(forCountryCode: "us"), "🇺🇸")
        XCTAssertEqual(TailscaleLocation.flagEmoji(forCountryCode: "AL"), "🇦🇱")
        XCTAssertNil(TailscaleLocation.flagEmoji(forCountryCode: ""))
        XCTAssertNil(TailscaleLocation.flagEmoji(forCountryCode: "AUS"))
        XCTAssertNil(TailscaleLocation.flagEmoji(forCountryCode: "12"))

        let sydney = TailscaleLocation(
            country: "Australia",
            countryCode: "AU",
            city: "Sydney",
            cityCode: "SYD",
            priority: 100
        )
        XCTAssertEqual(sydney.shortDisplayName, "🇦🇺 Sydney")
        XCTAssertEqual(sydney.countryDisplayName, "🇦🇺 Australia")
        XCTAssertEqual(sydney.fullDisplayName, "🇦🇺 Australia: Sydney")

        let singapore = TailscaleLocation(
            country: "Singapore",
            countryCode: "SG",
            city: "Singapore",
            cityCode: "SIN",
            priority: 100
        )
        XCTAssertEqual(singapore.shortDisplayName, "🇸🇬 Singapore")
        XCTAssertEqual(singapore.fullDisplayName, "🇸🇬 Singapore")
    }

    func testParseMullvadLocationNodesExcludedFromDevicesAndGroupedByCountryCity() throws {
        let json = """
        {
            "Version": "1.82.0",
            "BackendState": "Running",
            "Self": {
                "ID": "self-1",
                "HostName": "mfr",
                "DNSName": "mfr.tail9c12.ts.net.",
                "OS": "macOS",
                "TailscaleIPs": ["100.96.97.65"],
                "Online": true
            },
            "ExitNodeStatus": {
                "ID": "mullvad-syd-2",
                "Online": true,
                "TailscaleIPs": ["100.80.10.2"]
            },
            "Peer": {
                "key-phone": {
                    "ID": "node-phone",
                    "HostName": "iphone",
                    "DNSName": "iphone.tail9c12.ts.net.",
                    "OS": "iOS",
                    "TailscaleIPs": ["100.64.0.30"],
                    "Online": true,
                    "ExitNodeOption": false
                },
                "key-personal-exit": {
                    "ID": "node-vps",
                    "HostName": "tokyo-vps",
                    "DNSName": "tokyo-vps.tail9c12.ts.net.",
                    "OS": "linux",
                    "TailscaleIPs": ["100.64.0.40"],
                    "Online": true,
                    "ExitNodeOption": true
                },
                "key-syd-1": {
                    "ID": "mullvad-syd-1",
                    "HostName": "au-syd-wg-001",
                    "DNSName": "au-syd-wg-001.mullvad.ts.net.",
                    "OS": "",
                    "TailscaleIPs": ["100.80.10.1"],
                    "Online": true,
                    "ExitNodeOption": true,
                    "Location": {
                        "Country": "Australia",
                        "CountryCode": "AU",
                        "City": "Sydney",
                        "CityCode": "SYD",
                        "Priority": 50
                    }
                },
                "key-syd-2": {
                    "ID": "mullvad-syd-2",
                    "HostName": "au-syd-wg-002",
                    "DNSName": "au-syd-wg-002.mullvad.ts.net.",
                    "OS": "",
                    "TailscaleIPs": ["100.80.10.2"],
                    "Online": true,
                    "ExitNode": true,
                    "ExitNodeOption": true,
                    "Location": {
                        "Country": "Australia",
                        "CountryCode": "AU",
                        "City": "Sydney",
                        "CityCode": "SYD",
                        "Priority": 100
                    }
                },
                "key-mel-1": {
                    "ID": "mullvad-mel-1",
                    "HostName": "au-mel-wg-001",
                    "DNSName": "au-mel-wg-001.mullvad.ts.net.",
                    "OS": "",
                    "TailscaleIPs": ["100.80.11.1"],
                    "Online": true,
                    "ExitNodeOption": true,
                    "Location": {
                        "Country": "Australia",
                        "CountryCode": "AU",
                        "City": "Melbourne",
                        "CityCode": "MEL",
                        "Priority": 120
                    }
                },
                "key-tia-1": {
                    "ID": "mullvad-tia-1",
                    "HostName": "al-tia-wg-001",
                    "DNSName": "al-tia-wg-001.mullvad.ts.net.",
                    "OS": "",
                    "TailscaleIPs": ["100.77.189.15"],
                    "Online": true,
                    "ExitNodeOption": true,
                    "Location": {
                        "Country": "Albania",
                        "CountryCode": "AL",
                        "City": "Tirana",
                        "CityCode": "TIA",
                        "Priority": 100
                    }
                }
            }
        }
        """

        let snapshot = try TailscaleStatusParser.parseStatusJSON(
            Data(json.utf8),
            cliPath: "/usr/local/bin/tailscale",
            appPath: nil
        )

        // Mullvad nodes are excluded from devicePeers and onlinePeerCount
        XCTAssertEqual(snapshot.devicePeers.map(\.id), ["node-phone", "node-vps"])
        XCTAssertEqual(snapshot.onlinePeerCount, 2)

        // Active Mullvad exit node displays with flag + city
        XCTAssertEqual(snapshot.activeExitNode?.id, "mullvad-syd-2")
        XCTAssertEqual(snapshot.activeExitNode?.displayName, "🇦🇺 Sydney")
        XCTAssertEqual(snapshot.activeExitNode?.deviceName, "au-syd-wg-002")
        XCTAssertEqual(
            TailscaleStatusParser.formatMenuBarTitle(snapshot: snapshot, style: .exitNodeOnly),
            "🇦🇺 Sydney"
        )

        // Personal vs location-based exit node separation
        XCTAssertEqual(snapshot.personalExitNodeOptions.map(\.id), ["node-vps"])

        let countries = snapshot.locationExitNodeCountries
        XCTAssertEqual(countries.map(\.country), ["Albania", "Australia"])

        let albania = countries[0]
        XCTAssertEqual(albania.displayName, "🇦🇱 Albania")
        XCTAssertEqual(albania.cities.count, 1)
        XCTAssertEqual(albania.cities[0].displayName, "🇦🇱 Tirana")
        XCTAssertEqual(albania.cities[0].fullDisplayName, "🇦🇱 Albania: Tirana")
        XCTAssertFalse(albania.isActive)

        let australia = countries[1]
        XCTAssertEqual(australia.displayName, "🇦🇺 Australia")
        XCTAssertTrue(australia.isActive)
        // Best available in Australia is Melbourne (priority 120 > Sydney 100)
        XCTAssertEqual(australia.bestPeer.id, "mullvad-mel-1")
        XCTAssertEqual(australia.cities.map(\.menuCityTitle), ["Melbourne", "Sydney"])

        let sydney = australia.cities[1]
        XCTAssertEqual(sydney.displayName, "🇦🇺 Sydney")
        XCTAssertTrue(sydney.isActive)
        // Highest priority online node in Sydney is mullvad-syd-2 (priority 100 > 50)
        XCTAssertEqual(sydney.bestPeer.id, "mullvad-syd-2")
    }

    func testSnapshotEqualityIgnoresRefreshTime() {
        let first = TailscaleStatusSnapshot(backendState: .running, refreshedAt: Date(timeIntervalSince1970: 1))
        let later = TailscaleStatusSnapshot(backendState: .running, refreshedAt: Date(timeIntervalSince1970: 2))
        let stopped = TailscaleStatusSnapshot(backendState: .stopped, refreshedAt: first.refreshedAt)
        XCTAssertEqual(first, later)
        XCTAssertNotEqual(first, stopped)
    }
}
