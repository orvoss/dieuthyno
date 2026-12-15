import Foundation

/// Metadata published alongside `dieuthyno.app.zip` in the rolling `latest` GitHub Release.
public struct AppReleaseManifest: Codable, Equatable, Sendable {
    public let sha: String
    public let shortSha: String
    public let buildNumber: Int?
    public let title: String
    public let notes: String?
    public let builtAt: String?
    public let arch: String?
    public let downloadURL: String
    public let sha256: String
    public let sizeBytes: Int64?
    public let releaseURL: String?
    public let runURL: String?

    public init(
        sha: String,
        shortSha: String,
        buildNumber: Int?,
        title: String,
        notes: String?,
        builtAt: String?,
        arch: String? = nil,
        downloadURL: String,
        sha256: String,
        sizeBytes: Int64?,
        releaseURL: String? = nil,
        runURL: String?
    ) {
        self.sha = sha
        self.shortSha = shortSha
        self.buildNumber = buildNumber
        self.title = title
        self.notes = notes
        self.builtAt = builtAt
        self.arch = arch
        self.downloadURL = downloadURL
        self.sha256 = sha256
        self.sizeBytes = sizeBytes
        self.releaseURL = releaseURL
        self.runURL = runURL
    }

    public var formattedSize: String? {
        guard let sizeBytes, sizeBytes > 0 else { return nil }
        return ByteCountFormatter.string(fromByteCount: sizeBytes, countStyle: .file)
    }

    public var noteLines: [String] {
        guard let notes, !notes.isEmpty else { return [] }
        return notes
            .split(separator: "\n", omittingEmptySubsequences: true)
            .map { String($0).trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }
}

/// Information about the currently running `dieuthyno` build extracted from `Info.plist`.
public struct InstalledBuildInfo: Equatable, Sendable {
    public let shortVersion: String
    public let commit: String?
    public let shortCommit: String?
    public let buildNumber: Int?
    public let buildDate: String?
    public let isLocalDevelopmentBuild: Bool

    public init(
        shortVersion: String,
        commit: String?,
        shortCommit: String?,
        buildNumber: Int?,
        buildDate: String?,
        isLocalDevelopmentBuild: Bool
    ) {
        self.shortVersion = shortVersion
        self.commit = commit
        self.shortCommit = shortCommit
        self.buildNumber = buildNumber
        self.buildDate = buildDate
        self.isLocalDevelopmentBuild = isLocalDevelopmentBuild
    }

    public var resolvedShortCommit: String? {
        if let shortCommit, !shortCommit.isEmpty {
            return shortCommit
        }
        guard let commit, !commit.isEmpty else { return nil }
        return String(commit.prefix(7))
    }

    public var displayLabel: String {
        if let short = resolvedShortCommit {
            if let buildNumber {
                return "\(shortVersion) · \(short) (#\(buildNumber))"
            }
            return "\(shortVersion) · \(short)"
        }
        return "\(shortVersion) (Local build)"
    }
}

/// Pure update comparison logic for rolling `main` builds.
public enum UpdateComparison {
    public static func hasUpdate(installed: InstalledBuildInfo, latest: AppReleaseManifest) -> Bool {
        if let current = installed.commit, !current.isEmpty {
            if latest.sha.caseInsensitiveCompare(current) == .orderedSame {
                return false
            }
            if let curNum = installed.buildNumber, let latestNum = latest.buildNumber, latestNum < curNum {
                return false
            }
            return true
        }
        return !installed.isLocalDevelopmentBuild
    }
}

/// Security and target-location checks for self-updating `dieuthyno.app`.
public enum UpdateDownloadPolicy {
    public static let trustedHosts: Set<String> = [
        "github.com",
        "objects.githubusercontent.com",
        "release-assets.githubusercontent.com",
        "github-releases.githubusercontent.com"
    ]

    /// Returns the URL only if it is HTTPS on `github.com` under `/<repository>/`
    /// with no `..` path traversal segments. Redirects to GitHub's CDN hosts are
    /// validated separately by `isTrustedRedirectTarget(_:)`.
    public static func validatedDownloadURL(_ string: String, repository: String) -> URL? {
        guard let url = URL(string: string),
              url.scheme?.lowercased() == "https",
              let host = url.host?.lowercased(),
              host == "github.com"
        else { return nil }

        let components = url.pathComponents
        guard !components.contains(".."), !components.contains(".") else {
            return nil
        }

        let normalizedPath = url.standardized.path.lowercased()
        let repoPrefix = "/\(repository.lowercased())/"
        guard normalizedPath.hasPrefix(repoPrefix) else { return nil }
        return url
    }

    /// Redirect targets (such as signed GitHub release asset URLs) must remain on trusted HTTPS hosts.
    public static func isTrustedRedirectTarget(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https",
              let host = url.host?.lowercased()
        else { return false }
        return trustedHosts.contains(host)
    }

    /// Returns `true` if a release built for `manifestArch` can run on `currentArch` (`arm64` or `x86_64`).
    public static func isCompatibleArchitecture(manifestArch: String?, currentArch: String) -> Bool {
        guard let manifestArch = manifestArch?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !manifestArch.isEmpty
        else {
            return true
        }
        if manifestArch == "universal" {
            return true
        }
        return manifestArch == currentArch.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    /// Validates that the currently running app bundle can safely be replaced in-place.
    public static func validateInstallTarget(appPath: String, isParentWritable: Bool) -> String? {
        guard appPath.hasSuffix(".app") else {
            return "Move dieuthyno.app into /Applications to install updates automatically."
        }
        if appPath.hasPrefix("/Volumes/") || appPath.contains("/AppTranslocation/") {
            return "Move dieuthyno.app to /Applications before installing updates."
        }
        guard isParentWritable else {
            let parentDir = (appPath as NSString).deletingLastPathComponent
            return "Cannot write to \(parentDir). Move dieuthyno.app to a writable Applications folder."
        }
        return nil
    }
}
