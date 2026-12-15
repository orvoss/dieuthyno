import Foundation

/// Pure, deterministic logic for AirDrop auto-revert privacy timers, menu bar formatting,
/// and clipboard classification.
public enum AirDropStateMachine {
    /// Computes the auto-revert deadline when switching into `mode`.
    /// Returns `nil` when `mode != .everyone` or auto-revert is disabled.
    public static func revertDeadline(
        for mode: AirDropDiscoverableMode,
        configuration: AirDropConfiguration,
        now: Date = Date()
    ) -> Date? {
        guard mode == .everyone, configuration.autoRevertEveryoneEnabled else {
            return nil
        }
        let minutes = AirDropConfiguration.clampAutoRevertMinutes(configuration.autoRevertMinutes)
        return now.addingTimeInterval(TimeInterval(minutes * 60))
    }

    /// Reconciles an existing auto-revert deadline when configuration or observed mode changes.
    public static func reconciledRevertDeadline(
        currentMode: AirDropDiscoverableMode,
        existingDeadline: Date?,
        configuration: AirDropConfiguration,
        now: Date = Date()
    ) -> Date? {
        guard currentMode == .everyone, configuration.autoRevertEveryoneEnabled else {
            return nil
        }
        if let existingDeadline {
            return existingDeadline
        }
        return revertDeadline(for: currentMode, configuration: configuration, now: now)
    }

    /// Extends an active auto-revert deadline by `extraMinutes` (capped at `maxAutoRevertMinutes` from `now`).
    public static func extendedRevertDeadline(
        existingDeadline: Date?,
        extraMinutes: Int,
        now: Date = Date()
    ) -> Date {
        let base = max(existingDeadline ?? now, now)
        let candidate = base.addingTimeInterval(TimeInterval(max(1, extraMinutes) * 60))
        let maxAllowed = now.addingTimeInterval(TimeInterval(AirDropConfiguration.maxAutoRevertMinutes * 60))
        return min(candidate, maxAllowed)
    }

    /// Returns the remaining seconds until auto-revert, or `nil` when no deadline is set.
    public static func remainingSeconds(deadline: Date?, now: Date = Date()) -> TimeInterval? {
        guard let deadline else { return nil }
        return max(0, deadline.timeIntervalSince(now))
    }

    /// Returns the mode to revert to if the auto-revert timer has expired at `now`.
    public static func dueAutoRevertTarget(
        snapshot: AirDropStatusSnapshot,
        configuration: AirDropConfiguration,
        now: Date = Date()
    ) -> AirDropDiscoverableMode? {
        guard configuration.isEnabled,
              configuration.autoRevertEveryoneEnabled,
              snapshot.mode == .everyone,
              let deadline = snapshot.everyoneRevertDeadline,
              now >= deadline
        else {
            return nil
        }
        return AirDropConfiguration.normalizeAutoRevertTarget(configuration.autoRevertTargetMode)
    }

    /// Returns the mode to revert to when the Mac goes to sleep, or `nil` if no change is needed.
    public static func sleepRevertTarget(
        currentMode: AirDropDiscoverableMode,
        configuration: AirDropConfiguration
    ) -> AirDropDiscoverableMode? {
        guard configuration.isEnabled,
              configuration.revertEveryoneOnSleep,
              currentMode == .everyone
        else {
            return nil
        }
        return AirDropConfiguration.normalizeAutoRevertTarget(configuration.autoRevertTargetMode)
    }

    /// Formats a remaining duration as `m:ss` (under 1 hour) or `Xh Ym` (1 hour+) for the popover.
    public static func formatCountdown(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(ceil(seconds)))
        if total >= 3600 {
            let hours = total / 3600
            let mins = (total % 3600) / 60
            return mins > 0 ? "\(hours)h \(mins)m" : "\(hours)h"
        }
        let minutes = total / 60
        let secs = total % 60
        return String(format: "%d:%02d", minutes, secs)
    }

    /// Formats a compact remaining duration (`10m`, `<1m`, `1h 5m`) for the menu bar.
    public static func formatCompactCountdown(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(ceil(seconds)))
        if total < 60 {
            return "\(total)s"
        }
        let minutes = Int(ceil(Double(total) / 60.0))
        if minutes >= 60 {
            let hours = minutes / 60
            let rem = minutes % 60
            return rem > 0 ? "\(hours)h\(rem)m" : "\(hours)h"
        }
        return "\(minutes)m"
    }

    /// Formats the optional menu bar text next to the AirDrop icon when pinned.
    public static func formatMenuBarTitle(
        snapshot: AirDropStatusSnapshot,
        configuration: AirDropConfiguration,
        now: Date = Date()
    ) -> String? {
        guard configuration.isEnabled else { return nil }

        let activeRemaining = snapshot.mode == .everyone
            ? remainingSeconds(deadline: snapshot.everyoneRevertDeadline, now: now)
            : nil

        switch configuration.menuBarStyle {
        case .iconOnly:
            return nil
        case .countdownOnly:
            guard let activeRemaining, activeRemaining > 0 else { return nil }
            return formatCompactCountdown(activeRemaining)
        case .modeLabel:
            if snapshot.isRestrictedByPolicy {
                return "Blocked"
            }
            if let activeRemaining, activeRemaining > 0 {
                return "\(snapshot.mode.shortLabel) · \(formatCompactCountdown(activeRemaining))"
            }
            return snapshot.mode.shortLabel
        }
    }

    /// Formats the concise status line shown in the popover header, settings, and bridge.
    public static func formatStatusLine(
        snapshot: AirDropStatusSnapshot,
        configuration: AirDropConfiguration,
        now: Date = Date()
    ) -> String {
        guard configuration.isEnabled else {
            return "AirDrop utility off"
        }
        if snapshot.isRestrictedByPolicy {
            return "Disabled by system policy"
        }
        if snapshot.mode == .everyone,
           let remaining = remainingSeconds(deadline: snapshot.everyoneRevertDeadline, now: now),
           remaining > 0
        {
            return "Everyone · \(formatCountdown(remaining)) left"
        }
        return snapshot.mode.displayName
    }

    /// Classifies raw pasteboard content into a user-friendly `AirDropClipboardKind`.
    public static func classifyClipboard(
        fileNames: [String],
        hasImage: Bool,
        plainText: String?
    ) -> AirDropClipboardKind {
        let cleanedFiles = fileNames
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        if let first = cleanedFiles.first {
            return .files(count: cleanedFiles.count, firstName: first)
        }

        if hasImage {
            return .image
        }

        if let text = plainText?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
            if let url = parseShareableWebURL(from: text) {
                return .webURL(host: url.host ?? url.absoluteString)
            }
            let singleLine = text
                .replacingOccurrences(of: "\r\n", with: " ")
                .replacingOccurrences(of: "\n", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let preview = singleLine.count > 26
                ? String(singleLine.prefix(25)) + "…"
                : singleLine
            return .text(preview: preview)
        }

        return .empty
    }

    /// Parses a trimmed single-token `http` or `https` URL from plain text.
    public static func parseShareableWebURL(from text: String) -> URL? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !trimmed.contains(where: { $0.isWhitespace || $0.isNewline }),
              let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host,
              !host.isEmpty
        else {
            return nil
        }
        return url
    }
}
