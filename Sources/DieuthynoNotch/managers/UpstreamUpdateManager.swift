//
//  UpstreamUpdateManager.swift
//  boringNotch
//

import AppKit
import Combine
import Defaults
import Foundation

struct UpstreamCommit: Identifiable, Equatable {
    let sha: String
    let message: String
    let htmlURL: URL?

    var id: String { sha }
    var shortSHA: String { String(sha.prefix(7)) }
    var title: String {
        message.split(separator: "\n", maxSplits: 1).first.map(String.init) ?? message
    }
}

@MainActor
final class UpstreamUpdateManager: ObservableObject {
    static let shared = UpstreamUpdateManager()

    static let upstreamOwner = "TheBoredTeam"
    static let upstreamRepo = "boring.notch"
    static let branch = "main"
    /// Last commit SHA from `TheBoredTeam/boring.notch` (`main`) incorporated into `DieuthynoNotch`.
    /// Bump this whenever upstream commits are ported into `dieuthyno`.
    static let lastSyncedCommitSHA = "b7611bbf32c627a3427408fc142486900d71a23f"
    nonisolated static var lastSyncedShortSHA: String { String(lastSyncedCommitSHA.prefix(7)) }

    nonisolated static func makeCompareEndpoint(baseSHA: String = lastSyncedCommitSHA) -> String {
        "https://api.github.com/repos/\(upstreamOwner)/\(upstreamRepo)/compare/\(baseSHA)...\(branch)"
    }

    nonisolated static func makeCompareURL(baseSHA: String = lastSyncedCommitSHA) -> URL {
        URL(string: "https://github.com/\(upstreamOwner)/\(upstreamRepo)/compare/\(baseSHA)...\(branch)")!
    }

    nonisolated static func makeAgentMergePrompt(aheadBy: Int, latestCommit: UpstreamCommit?) -> String {
        let countText = aheadBy == 1 ? "1 new upstream commit" : "\(aheadBy) new upstream commits"
        let headSuffix = latestCommit.map { " (up to \($0.shortSHA))" } ?? ""
        return "Port the \(countText) from \(upstreamOwner)/\(upstreamRepo) (\(branch), \(lastSyncedShortSHA)...\(branch)\(headSuffix)) into DieuthynoNotch in dieuthyno, keeping all of dieuthyno's custom integrations intact (the unified Settings window, in-process dieuthyno bridge, AI Usage / CLIProxy, omnia messaging, Proton Pass, Maccy, and Notch Cat), update UpstreamUpdateManager.lastSyncedCommitSHA to the latest upstream SHA, push, and verify the macOS CI build passes."
    }

    @Published var aheadBy: Int = 0
    @Published var commits: [UpstreamCommit] = []
    @Published var latestReleaseTag: String?
    @Published var compareURL: URL = UpstreamUpdateManager.makeCompareURL()
    @Published var lastChecked: Date?
    @Published var isChecking: Bool = false
    @Published var errorMessage: String?

    private var timerTask: Task<Void, Never>?
    private var checkTask: Task<Void, Never>?
    private var defaultsCancellable: AnyCancellable?

    var hasUpdates: Bool {
        aheadBy > 0
    }

    var agentMergePrompt: String {
        Self.makeAgentMergePrompt(aheadBy: aheadBy, latestCommit: commits.first)
    }

    private init() {
        // Defaults.publisher emits the current value immediately; drop it so the
        // launch-time check below is the only one.
        defaultsCancellable = Defaults.publisher(.enableUpstreamUpdateCheck)
            .dropFirst()
            .sink { [weak self] change in
                Task { @MainActor in
                    guard let self else { return }
                    if change.newValue {
                        self.startPeriodicChecks()
                        self.checkForUpdates()
                    } else {
                        self.stopPeriodicChecks()
                    }
                }
            }

        if Defaults[.enableUpstreamUpdateCheck] {
            startPeriodicChecks()
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(5))
                self?.checkForUpdates()
            }
        }
    }

    func startPeriodicChecks() {
        timerTask?.cancel()
        timerTask = Task { [weak self] in
            while !Task.isCancelled {
                // Check every 6 hours (well within GitHub's 60 req/hr unauthenticated limit)
                try? await Task.sleep(for: .seconds(6 * 3600))
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    self?.checkForUpdates()
                }
            }
        }
    }

    func stopPeriodicChecks() {
        timerTask?.cancel()
        timerTask = nil
    }

    func copyAgentPrompt() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(agentMergePrompt, forType: .string)
    }

    func openCompareInBrowser() {
        NSWorkspace.shared.open(compareURL)
    }

    func checkForUpdates() {
        guard !isChecking else { return }
        isChecking = true
        errorMessage = nil

        checkTask?.cancel()
        checkTask = Task { [weak self] in
            let result = await Self.fetchUpstreamDiff()
            guard let self, !Task.isCancelled else { return }

            self.isChecking = false
            switch result {
            case .success(let info):
                self.aheadBy = info.aheadBy
                self.commits = info.commits
                self.compareURL = info.compareURL
                self.latestReleaseTag = info.latestReleaseTag
                self.lastChecked = Date()
                self.errorMessage = nil
            case .failure(let error):
                self.errorMessage = error.localizedDescription
            }
        }
    }

    // MARK: - GitHub API

    private struct UpstreamDiffInfo {
        let aheadBy: Int
        let commits: [UpstreamCommit]
        let compareURL: URL
        let latestReleaseTag: String?
    }

    private struct GitHubCompareResponse: Decodable {
        let ahead_by: Int
        let html_url: String?
        let commits: [GitHubCommitEntry]?
    }

    private struct GitHubCommitEntry: Decodable {
        let sha: String
        let html_url: String?
        let commit: GitHubCommitDetail
    }

    private struct GitHubCommitDetail: Decodable {
        let message: String
    }

    private struct GitHubReleaseResponse: Decodable {
        let tag_name: String?
    }

    private nonisolated static func fetchUpstreamDiff() async -> Result<UpstreamDiffInfo, Error> {
        let compareEndpoint = makeCompareEndpoint()
        guard let url = URL(string: compareEndpoint) else {
            return .failure(URLError(.badURL))
        }

        var request = URLRequest(url: url)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("dieuthyno-notch", forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 15

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                let err = NSError(
                    domain: "UpstreamUpdateManager",
                    code: http.statusCode,
                    userInfo: [NSLocalizedDescriptionKey: "GitHub API returned HTTP \(http.statusCode)"]
                )
                return .failure(err)
            }

            let decoded = try JSONDecoder().decode(GitHubCompareResponse.self, from: data)
            let mappedCommits = (decoded.commits ?? []).reversed().map { entry in
                UpstreamCommit(
                    sha: entry.sha,
                    message: entry.commit.message,
                    htmlURL: entry.html_url.flatMap(URL.init(string:))
                )
            }
            let fallbackCompare = makeCompareURL()
            let parsedCompareURL = decoded.html_url.flatMap(URL.init(string:)) ?? fallbackCompare

            // Best-effort latest upstream release tag
            let latestTag = await fetchLatestUpstreamReleaseTag()

            return .success(UpstreamDiffInfo(
                aheadBy: decoded.ahead_by,
                commits: mappedCommits,
                compareURL: parsedCompareURL,
                latestReleaseTag: latestTag
            ))
        } catch {
            return .failure(error)
        }
    }

    private nonisolated static func fetchLatestUpstreamReleaseTag() async -> String? {
        guard let url = URL(string: "https://api.github.com/repos/\(upstreamOwner)/\(upstreamRepo)/releases/latest") else {
            return nil
        }
        var request = URLRequest(url: url)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("dieuthyno-notch", forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 10

        guard let (data, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse,
              (200...299).contains(http.statusCode),
              let decoded = try? JSONDecoder().decode(GitHubReleaseResponse.self, from: data)
        else {
            return nil
        }
        return decoded.tag_name
    }
}
