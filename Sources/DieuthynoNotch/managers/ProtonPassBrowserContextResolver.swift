//
//  ProtonPassBrowserContextResolver.swift
//  boringNotch
//
//  Frontmost app / active browser tab resolution for Proton Pass login ranking.
//

import AppKit
import Defaults
import Foundation
import DieuthynoCore

/// Reads the host of the frontmost browser's active tab via AppleScript. Runs on its own serial queue
/// (never the main thread), keeps only the *host* (never the full URL), and fails silently when the user
/// has not granted Automation permission.
enum ProtonPassBrowserTabResolver {
    private static let queue = DispatchQueue(label: "com.orvoss.dieuthyno.protonpass.browser-tab", qos: .userInitiated)

    /// Bundle identifier -> AppleScript property naming the active tab.
    private static let tabProperty: [String: String] = [
        "com.apple.Safari": "current tab",
        "com.apple.SafariTechnologyPreview": "current tab",
        "com.kagi.kagimacOS": "current tab",          // Orion
        "com.google.Chrome": "active tab",
        "com.brave.Browser": "active tab",
        "com.microsoft.edgemac": "active tab",
        "com.vivaldi.Vivaldi": "active tab",
        "company.thebrowser.Browser": "active tab",    // Arc
    ]

    private final class DenialCache: @unchecked Sendable {
        private let lock = NSLock()
        private var deniedAt: [String: Date] = [:]
        /// Re-ask after a while in case the user granted permission in System Settings.
        private let retryAfter: TimeInterval = 300

        func isDenied(_ bundleID: String) -> Bool {
            lock.lock()
            defer { lock.unlock() }
            guard let date = deniedAt[bundleID] else { return false }
            return Date().timeIntervalSince(date) < retryAfter
        }

        func markDenied(_ bundleID: String) {
            lock.lock()
            deniedAt[bundleID] = Date()
            lock.unlock()
        }
    }

    private static let denials = DenialCache()

    static func isSupported(bundleID: String) -> Bool {
        tabProperty[bundleID] != nil
    }

    private static func scriptSource(for bundleID: String) -> String? {
        guard let property = tabProperty[bundleID] else { return nil }
        return """
        with timeout of 2 seconds
            tell application id "\(bundleID)"
                if (count of windows) is 0 then return ""
                return URL of \(property) of front window
            end tell
        end timeout
        """
    }

    /// Returns the lowercased host of the active tab, or `nil` (no permission, no window, non-web page, error).
    static func activeTabHost(bundleID: String) async -> String? {
        guard let source = scriptSource(for: bundleID), !denials.isDenied(bundleID) else { return nil }

        return await withCheckedContinuation { (continuation: CheckedContinuation<String?, Never>) in
            queue.async {
                guard let script = NSAppleScript(source: source) else {
                    continuation.resume(returning: nil)
                    return
                }
                var errorInfo: NSDictionary?
                let result = script.executeAndReturnError(&errorInfo)
                if let errorInfo {
                    let code = (errorInfo["NSAppleScriptErrorNumber"] as? Int) ?? 0
                    if code == -1743 {
                        // errAEEventNotPermitted: Automation permission was not granted.
                        denials.markDenied(bundleID)
                    }
                    continuation.resume(returning: nil)
                    return
                }
                continuation.resume(returning: host(fromTabURL: result.stringValue))
            }
        }
    }

    static func host(fromTabURL raw: String?) -> String? {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
        let lower = raw.lowercased()
        guard lower.hasPrefix("http://") || lower.hasPrefix("https://") else { return nil }
        return ProtonPassFuzzySearch.normalizedBrowserHost(ProtonPassFuzzySearch.extractHost(from: raw))
    }
}

// MARK: - Manager Browser Context

extension ProtonPassManager {
    /// Records the app that was frontmost when the notch was invoked and, for browsers, resolves the
    /// active tab's host once for this activation.
    func captureFrontmostApp(_ appName: String?) {
        let appChanged = appName != frontmostAppName
        if appChanged {
            frontmostAppName = appName
            activeBrowserHost = nil
        }
        resolveBrowserHost(forAppNamed: appName)
        if appChanged {
            recomputeAndSyncSelection()
        }
    }

    func browserBundleIdentifier(forAppNamed name: String) -> String? {
        let workspace = NSWorkspace.shared
        if let front = workspace.frontmostApplication,
           front.localizedName == name,
           let id = front.bundleIdentifier {
            return id
        }
        return workspace.runningApplications.first {
            $0.localizedName == name && $0.activationPolicy == .regular && $0.bundleIdentifier != nil
        }?.bundleIdentifier
    }

    func resolveBrowserHost(forAppNamed appName: String?) {
        browserHostTask?.cancel()
        browserHostTask = nil

        guard Defaults[.protonPassMatchBrowserTab],
              let appName,
              ProtonPassSearchEngine.isBrowserAppName(appName),
              let bundleID = browserBundleIdentifier(forAppNamed: appName),
              ProtonPassBrowserTabResolver.isSupported(bundleID: bundleID) else {
            if activeBrowserHost != nil {
                activeBrowserHost = nil
                recomputeAndSyncSelection()
            }
            return
        }

        let token = UUID()
        browserHostToken = token
        browserHostTask = Task { [weak self] in
            let host = await ProtonPassBrowserTabResolver.activeTabHost(bundleID: bundleID)
            guard let self, !Task.isCancelled, self.browserHostToken == token else { return }
            guard self.activeBrowserHost != host else { return }
            self.activeBrowserHost = host
            // Re-rank; if the user has not picked anything yet, jump to the best match for this site.
            if self.selectionIsAutomatic {
                self.selectedItemId = nil
            }
            self.recomputeAndSyncSelection()
        }
    }
}
