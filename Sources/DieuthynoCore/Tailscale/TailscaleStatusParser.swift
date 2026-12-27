import Foundation

/// Pure-Swift parser and command-argument formatter for `tailscale status --json` and CLI actions.
public enum TailscaleStatusParser {
    // MARK: - Raw JSON Schema

    private struct RawStatusResponse: Decodable {
        let Version: String?
        let BackendState: String?
        let AuthURL: String?
        let MagicDNSSuffix: String?
        let CurrentTailnet: RawTailnet?
        let Health: [String]?
        let `Self`: RawPeer?
        let Peer: [String: RawPeer]?
        let ExitNodeStatus: RawExitNodeStatus?
    }

    private struct RawTailnet: Decodable {
        let Name: String?
        let MagicDNSSuffix: String?
    }

    private struct RawExitNodeStatus: Decodable {
        let ID: String?
        let Online: Bool?
        let TailscaleIPs: [String]?
    }

    private struct RawLocation: Decodable {
        let Country: String?
        let CountryCode: String?
        let City: String?
        let CityCode: String?
        let Priority: Int?
    }

    private struct RawPeer: Decodable {
        let ID: String?
        let PublicKey: String?
        let HostName: String?
        let DNSName: String?
        let OS: String?
        let TailscaleIPs: [String]?
        let Online: Bool?
        let Active: Bool?
        let ExitNode: Bool?
        let ExitNodeOption: Bool?
        let Tags: [String]?
        let Relay: String?
        let LastSeen: String?
        let Location: RawLocation?
    }

    // MARK: - Parsing

    /// Parses the stdout JSON of `tailscale status --json` into a `TailscaleStatusSnapshot`.
    public static func parseStatusJSON(
        _ data: Data,
        cliPath: String?,
        appPath: String?,
        now: Date = Date()
    ) throws -> TailscaleStatusSnapshot {
        let decoded = try JSONDecoder().decode(RawStatusResponse.self, from: data)
        let backendState = TailscaleBackendState(rawBackendState: decoded.BackendState)
        let exitNodeID = decoded.ExitNodeStatus?.ID.flatMap { $0.isEmpty ? nil : $0 }

        let selfNode: TailscaleSelfNode? = decoded.`Self`.map { raw in
            TailscaleSelfNode(
                id: raw.ID ?? raw.PublicKey ?? "self",
                hostName: raw.HostName ?? "",
                dnsName: raw.DNSName ?? "",
                tailscaleIPs: raw.TailscaleIPs ?? [],
                os: raw.OS,
                isOnline: raw.Online ?? (backendState == .running)
            )
        }

        let isoFormatterWithFractional = ISO8601DateFormatter()
        isoFormatterWithFractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let isoFormatterBasic = ISO8601DateFormatter()
        isoFormatterBasic.formatOptions = [.withInternetDateTime]

        let rawPeers = decoded.Peer ?? [:]
        var parsedPeers: [TailscalePeer] = []
        parsedPeers.reserveCapacity(rawPeers.count)

        for (key, raw) in rawPeers {
            let id = (raw.ID?.isEmpty == false ? raw.ID : nil)
                ?? (raw.PublicKey?.isEmpty == false ? raw.PublicKey : nil)
                ?? key
            let lastSeenDate: Date? = raw.LastSeen.flatMap { rawDate in
                guard !rawDate.isEmpty, !rawDate.hasPrefix("0001-01-01") else { return nil }
                return isoFormatterWithFractional.date(from: rawDate)
                    ?? isoFormatterBasic.date(from: rawDate)
            }
            let isActiveExit = (raw.ExitNode == true) || (exitNodeID != nil && id == exitNodeID)
            let parsedLocation: TailscaleLocation? = raw.Location.flatMap { rawLocation in
                let location = TailscaleLocation(
                    country: rawLocation.Country ?? "",
                    countryCode: rawLocation.CountryCode ?? "",
                    city: rawLocation.City ?? "",
                    cityCode: rawLocation.CityCode ?? "",
                    priority: rawLocation.Priority ?? 0
                )
                return location.shortDisplayName.isEmpty ? nil : location
            }
            let peer = TailscalePeer(
                id: id,
                hostName: raw.HostName ?? "",
                dnsName: raw.DNSName ?? "",
                tailscaleIPs: raw.TailscaleIPs ?? [],
                os: raw.OS,
                isOnline: raw.Online ?? false,
                isActive: raw.Active ?? false,
                offersExitNode: (raw.ExitNodeOption ?? false) || isActiveExit,
                isActiveExitNode: isActiveExit,
                tags: raw.Tags ?? [],
                relay: raw.Relay.flatMap { $0.isEmpty ? nil : $0 },
                lastSeen: lastSeenDate,
                location: parsedLocation
            )
            parsedPeers.append(peer)
        }

        parsedPeers.sort { lhs, rhs in
            if lhs.isActiveExitNode != rhs.isActiveExitNode {
                return lhs.isActiveExitNode
            }
            if lhs.isOnline != rhs.isOnline {
                return lhs.isOnline
            }
            let nameOrder = lhs.displayName.localizedCaseInsensitiveCompare(rhs.displayName)
            if nameOrder != .orderedSame {
                return nameOrder == .orderedAscending
            }
            let deviceOrder = lhs.deviceName.localizedCaseInsensitiveCompare(rhs.deviceName)
            if deviceOrder != .orderedSame {
                return deviceOrder == .orderedAscending
            }
            return lhs.id < rhs.id
        }

        let tailnetName = decoded.CurrentTailnet?.Name?.trimmingCharacters(in: .whitespacesAndNewlines)
        let suffix = (decoded.MagicDNSSuffix ?? decoded.CurrentTailnet?.MagicDNSSuffix)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanedWarnings = (decoded.Health ?? [])
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let cleanedAuthURL = decoded.AuthURL?.trimmingCharacters(in: .whitespacesAndNewlines)

        return TailscaleStatusSnapshot(
            cliPath: cliPath,
            appPath: appPath,
            backendState: backendState,
            version: decoded.Version?.trimmingCharacters(in: .whitespacesAndNewlines),
            tailnetName: tailnetName?.isEmpty == false ? tailnetName : nil,
            magicDNSSuffix: suffix?.isEmpty == false ? suffix : nil,
            selfNode: selfNode,
            peers: parsedPeers,
            exitNodeID: exitNodeID,
            exitNodeOnline: decoded.ExitNodeStatus?.Online ?? (parsedPeers.first(where: \.isActiveExitNode)?.isOnline ?? false),
            healthWarnings: cleanedWarnings,
            authURL: cleanedAuthURL?.isEmpty == false ? cleanedAuthURL : nil,
            daemonReachable: true,
            lastError: nil,
            refreshedAt: now
        )
    }

    // MARK: - Formatting & CLI Arguments

    /// Formats the compact text shown beside the Tailscale icon when pinned to the menu bar.
    public static func formatMenuBarTitle(
        snapshot: TailscaleStatusSnapshot,
        style: TailscaleMenuBarStyle
    ) -> String? {
        guard snapshot.isInstalled else { return nil }

        switch style {
        case .iconOnly:
            return nil

        case .exitNodeOnly:
            guard snapshot.isConnected, let exitNode = snapshot.activeExitNode else {
                return nil
            }
            return exitNode.displayName

        case .statusText:
            if !snapshot.daemonReachable {
                return "Off"
            }
            switch snapshot.backendState {
            case .running:
                if let exitNode = snapshot.activeExitNode {
                    return exitNode.displayName
                }
                let online = snapshot.onlinePeerCount
                return online > 0 ? "On · \(online)" : "On"
            case .starting:
                return "…"
            case .needsLogin, .needsMachineAuth:
                return "Auth"
            case .stopped, .noState, .inUseOtherUser, .unknown:
                return "Off"
            }

        case .ipAddress:
            guard snapshot.isConnected else { return nil }
            return snapshot.primaryIPv4
        }
    }

    /// Arguments for connecting. `up` must stay bare: with any flag, even `--timeout`, the CLI refuses to
    /// connect unless every non-default setting (such as exit node LAN access) is passed again.
    public static let connectArguments = ["up"]

    /// Builds arguments for `tailscale set` to select or clear an exit node.
    public static func exitNodeArguments(
        target: String?,
        allowLANAccess: Bool
    ) -> [String] {
        let trimmed = target?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if trimmed.isEmpty {
            return ["set", "--exit-node="]
        }
        return [
            "set",
            "--exit-node=\(trimmed)",
            "--exit-node-allow-lan-access=\(allowLANAccess ? "true" : "false")"
        ]
    }

    /// Builds arguments for `tailscale file cp <files...> <peerTarget>:`.
    public static func taildropArguments(filePaths: [String], peerTarget: String) -> [String]? {
        let trimmedTarget = peerTarget.trimmingCharacters(in: .whitespacesAndNewlines)
        let validPaths = filePaths.filter { !$0.isEmpty }
        guard !trimmedTarget.isEmpty, !validPaths.isEmpty else { return nil }
        return ["file", "cp"] + validPaths + ["\(trimmedTarget):"]
    }
}
