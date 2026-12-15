import Foundation

/// Snapshot of macOS Mission Control / Spaces topology across connected displays.
public struct WindowSpaceTopology: Equatable, Sendable {
    public let activeSpaceIDs: Set<UInt64>
    public let inactiveUserSpaceIDs: Set<UInt64>
    public let inactiveFullscreenSpaceIDs: Set<UInt64>

    public init(
        activeSpaceIDs: Set<UInt64>,
        inactiveUserSpaceIDs: Set<UInt64> = [],
        inactiveFullscreenSpaceIDs: Set<UInt64> = []
    ) {
        self.activeSpaceIDs = activeSpaceIDs
        self.inactiveUserSpaceIDs = inactiveUserSpaceIDs
        self.inactiveFullscreenSpaceIDs = inactiveFullscreenSpaceIDs
    }

    public var inactiveSpaceIDs: Set<UInt64> {
        inactiveUserSpaceIDs.union(inactiveFullscreenSpaceIDs)
    }

    public var allUserAndFullscreenSpaceIDs: Set<UInt64> {
        activeSpaceIDs.union(inactiveSpaceIDs)
    }
}

/// Platform-independent snapshot of a CoreGraphics `CGWindowListCopyWindowInfo` entry.
public struct RawCGWindowInfo: Equatable, Sendable {
    public let windowID: UInt32
    public let pid: Int32
    public let title: String?
    public let bounds: WindowRect
    public let layer: Int
    public let alpha: Double
    public let isOnScreen: Bool
    public let zOrderIndex: Int

    public init(
        windowID: UInt32,
        pid: Int32,
        title: String? = nil,
        bounds: WindowRect,
        layer: Int = 0,
        alpha: Double = 1.0,
        isOnScreen: Bool = true,
        zOrderIndex: Int = 0
    ) {
        self.windowID = windowID
        self.pid = pid
        self.title = title
        self.bounds = bounds
        self.layer = layer
        self.alpha = alpha
        self.isOnScreen = isOnScreen
        self.zOrderIndex = zOrderIndex
    }
}

/// Platform-independent snapshot of an Accessibility `kAXWindowsAttribute` entry.
public struct RawAXWindowInfo: Equatable, Sendable {
    public let axIndex: Int
    public let directWindowID: UInt32?
    public let role: String?
    public let subrole: String?
    public let title: String
    public let frame: WindowRect?
    public let isMinimized: Bool

    public init(
        axIndex: Int,
        directWindowID: UInt32? = nil,
        role: String? = "AXWindow",
        subrole: String? = "AXStandardWindow",
        title: String = "",
        frame: WindowRect? = nil,
        isMinimized: Bool = false
    ) {
        self.axIndex = axIndex
        self.directWindowID = directWindowID
        self.role = role
        self.subrole = subrole
        self.title = title
        self.frame = frame
        self.isMinimized = isMinimized
    }
}

/// Platform-independent snapshot of a running regular application for window reconciliation.
public struct RunningAppSnapshot: Equatable, Sendable {
    public let pid: Int32
    public let bundleID: String?
    public let appName: String
    public let isHidden: Bool
    public let axQuerySucceeded: Bool
    public let axWindows: [RawAXWindowInfo]

    public init(
        pid: Int32,
        bundleID: String? = nil,
        appName: String,
        isHidden: Bool = false,
        axQuerySucceeded: Bool = true,
        axWindows: [RawAXWindowInfo] = []
    ) {
        self.pid = pid
        self.bundleID = bundleID
        self.appName = appName
        self.isHidden = isHidden
        self.axQuerySucceeded = axQuerySucceeded
        self.axWindows = axWindows
    }
}

/// Reconciled output pairing a `SwitcherWindowItem` with its source `axIndex` (when backed by AX)
/// and effective Quartz frame.
public struct ReconciledWindow: Equatable, Sendable {
    public let item: SwitcherWindowItem
    public let axIndex: Int?
    public let frame: WindowRect?

    public init(item: SwitcherWindowItem, axIndex: Int?, frame: WindowRect?) {
        self.item = item
        self.axIndex = axIndex
        self.frame = frame
    }
}

/// Reconciles Accessibility windows, CoreGraphics window-server entries, and macOS Space topology
/// into a deduplicated list of user-facing windows without ghost, overlay, or chrome duplicates.
public enum WindowEnumerationReconciler {
    public static let minimumWindowDimension: Double = 50.0
    public static let minimumAlpha: Double = 0.01

    private static let allowedAXSubroles: Set<String> = [
        "AXStandardWindow",
        "AXDialog"
    ]

    /// Returns whether an AX element's role/subrole qualify as a user-switchable window.
    public static func isEligibleAXWindow(role: String?, subrole: String?) -> Bool {
        if role == nil && subrole == nil {
            return false
        }
        if let role, role != "AXWindow" {
            return false
        }
        if let subrole {
            return allowedAXSubroles.contains(subrole)
        }
        return true
    }

    public static func itemID(forWindowID windowID: UInt32) -> String {
        "wid:\(windowID)"
    }

    /// Reconciles per-app AX windows and CoreGraphics window records into deduplicated entries.
    public static func reconcile(
        apps: [RunningAppSnapshot],
        cgWindows: [RawCGWindowInfo],
        normalWindowLayer: Int = 0,
        spaceTopology: WindowSpaceTopology? = nil,
        spacesForWindow: (UInt32) -> Set<UInt64>? = { _ in nil },
        displayIDForRect: (WindowRect) -> UInt32? = { _ in nil }
    ) -> [ReconciledWindow] {
        var allCGByID: [UInt32: RawCGWindowInfo] = [:]
        allCGByID.reserveCapacity(cgWindows.count)
        var normalCGByID: [UInt32: RawCGWindowInfo] = [:]
        var normalCGByPID: [Int32: [RawCGWindowInfo]] = [:]

        for record in cgWindows where record.windowID != 0 {
            if allCGByID[record.windowID] == nil {
                allCGByID[record.windowID] = record
            }
            guard record.layer == normalWindowLayer, record.alpha > minimumAlpha else {
                continue
            }
            if normalCGByID[record.windowID] == nil {
                normalCGByID[record.windowID] = record
                normalCGByPID[record.pid, default: []].append(record)
            }
        }

        var results: [ReconciledWindow] = []
        var handledWindowIDs: Set<UInt32> = []
        var emittedItemIDs: Set<String> = []
        var seenPIDs: Set<Int32> = []

        for app in apps {
            guard seenPIDs.insert(app.pid).inserted else { continue }
            let appNormalCG = normalCGByPID[app.pid] ?? []

            // 1. Process AX windows first. Claim any direct CGWindowID *before* filtering so
            // rejected AX elements (floating panels, sheets, AXUnknown chrome, tiny helpers,
            // transparent overlays) can never be resurrected by the CoreGraphics fallback.
            for ax in app.axWindows {
                if let directWID = ax.directWindowID {
                    guard handledWindowIDs.insert(directWID).inserted else {
                        continue
                    }
                }

                guard isEligibleAXWindow(role: ax.role, subrole: ax.subrole) else {
                    continue
                }

                if !ax.isMinimized, let axFrame = ax.frame,
                   (axFrame.width < minimumWindowDimension || axFrame.height < minimumWindowDimension) {
                    continue
                }

                if let directWID = ax.directWindowID,
                   let rawCG = allCGByID[directWID],
                   !ax.isMinimized && !app.isHidden {
                    if rawCG.alpha <= minimumAlpha || rawCG.layer != normalWindowLayer {
                        continue
                    }
                }

                let matchedCG: RawCGWindowInfo?
                if let directWID = ax.directWindowID {
                    matchedCG = normalCGByID[directWID]
                } else {
                    matchedCG = fallbackMatchCGWindow(
                        axTitle: ax.title,
                        axFrame: ax.frame,
                        candidates: appNormalCG,
                        alreadyHandled: handledWindowIDs
                    )
                    if let wid = matchedCG?.windowID {
                        guard handledWindowIDs.insert(wid).inserted else {
                            continue
                        }
                    }
                }

                // Skip ordered-out / unmapped AX ghost windows that are neither minimized nor
                // hidden, not on screen, and belong to no user or fullscreen Space.
                var cachedSpaces: Set<UInt64>?
                if !ax.isMinimized && !app.isHidden,
                   let matchedCG,
                   !matchedCG.isOnScreen,
                   let topology = spaceTopology {
                    let winSpaces = spacesForWindow(matchedCG.windowID)
                    cachedSpaces = winSpaces
                    if let winSpaces,
                       winSpaces.intersection(topology.allUserAndFullscreenSpaceIDs).isEmpty {
                        continue
                    }
                }

                let resolvedWID = ax.directWindowID ?? matchedCG?.windowID
                let effectiveBounds = matchedCG?.bounds ?? ax.frame
                let title = !ax.title.isEmpty ? ax.title : (matchedCG?.title ?? "")
                let zOrder = matchedCG?.zOrderIndex ?? Int.max

                let isOnCurrentSpace: Bool
                if ax.isMinimized || app.isHidden {
                    isOnCurrentSpace = true
                } else if let matchedCG {
                    if matchedCG.isOnScreen {
                        isOnCurrentSpace = true
                    } else if let topology = spaceTopology {
                        let winSpaces = cachedSpaces ?? spacesForWindow(matchedCG.windowID)
                        if let winSpaces {
                            isOnCurrentSpace = !winSpaces.intersection(topology.activeSpaceIDs).isEmpty
                        } else {
                            isOnCurrentSpace = false
                        }
                    } else {
                        isOnCurrentSpace = false
                    }
                } else {
                    isOnCurrentSpace = true
                }

                let displayID = effectiveBounds.flatMap(displayIDForRect)
                let id = resolvedWID.map(Self.itemID(forWindowID:)) ?? "ax:\(app.pid):\(ax.axIndex):\(title)"
                guard emittedItemIDs.insert(id).inserted else {
                    continue
                }

                let item = SwitcherWindowItem(
                    id: id,
                    windowID: resolvedWID,
                    pid: app.pid,
                    bundleID: app.bundleID,
                    appName: app.appName,
                    title: title,
                    isMinimized: ax.isMinimized,
                    isHidden: app.isHidden,
                    isOnCurrentSpace: isOnCurrentSpace,
                    displayID: displayID,
                    zOrderIndex: zOrder,
                    lastActivatedAt: 0
                )
                results.append(ReconciledWindow(item: item, axIndex: ax.axIndex, frame: effectiveBounds))
            }

            // 2. Include remaining unmatched CGWindowList entries ONLY when they represent
            // real windows living exclusively on inactive Spaces (or on-screen windows of an
            // app whose AX query failed). This prevents ordered-out/closed NSWindows, hidden
            // Electron/Chromium helper windows, inactive native tabs, and active-Space
            // overlays/toolbars from duplicating real windows.
            var unmatchedCandidates: [UnmatchedCGCandidate] = []
            for record in appNormalCG where !handledWindowIDs.contains(record.windowID) {
                guard record.bounds.width >= minimumWindowDimension,
                      record.bounds.height >= minimumWindowDimension else {
                    continue
                }

                if let topology = spaceTopology {
                    guard let winSpaces = spacesForWindow(record.windowID) else {
                        continue
                    }
                    let inactiveSpaces = winSpaces.intersection(topology.inactiveSpaceIDs)
                    let activeSpaces = winSpaces.intersection(topology.activeSpaceIDs)

                    if app.axQuerySucceeded {
                        guard !inactiveSpaces.isEmpty && activeSpaces.isEmpty else {
                            continue
                        }
                    } else {
                        let isActiveVisible = !activeSpaces.isEmpty && record.isOnScreen
                        guard isActiveVisible || !inactiveSpaces.isEmpty else {
                            continue
                        }
                    }

                    let isOnFullscreen = !inactiveSpaces.intersection(topology.inactiveFullscreenSpaceIDs).isEmpty
                    unmatchedCandidates.append(
                        UnmatchedCGCandidate(
                            record: record,
                            inactiveSpaces: inactiveSpaces,
                            isOnFullscreenSpace: isOnFullscreen,
                            isOnCurrentSpace: !activeSpaces.isEmpty && record.isOnScreen
                        )
                    )
                } else {
                    // Without Space topology we cannot distinguish inactive-Space windows from
                    // ordered-out/hidden/closed/inactive-tab windows; only fall back to visible
                    // on-screen CG windows when the AX query itself failed.
                    guard !app.axQuerySucceeded && record.isOnScreen else {
                        continue
                    }
                    unmatchedCandidates.append(
                        UnmatchedCGCandidate(
                            record: record,
                            inactiveSpaces: [],
                            isOnFullscreenSpace: false,
                            isOnCurrentSpace: true
                        )
                    )
                }
            }

            let deduplicated = deduplicateUnmatchedCandidates(unmatchedCandidates)
            for candidate in deduplicated {
                let record = candidate.record
                guard handledWindowIDs.insert(record.windowID).inserted else { continue }
                let id = Self.itemID(forWindowID: record.windowID)
                guard emittedItemIDs.insert(id).inserted else { continue }

                let displayID = displayIDForRect(record.bounds)
                let item = SwitcherWindowItem(
                    id: id,
                    windowID: record.windowID,
                    pid: app.pid,
                    bundleID: app.bundleID,
                    appName: app.appName,
                    title: record.title ?? "",
                    isMinimized: false,
                    isHidden: app.isHidden,
                    isOnCurrentSpace: candidate.isOnCurrentSpace,
                    displayID: displayID,
                    zOrderIndex: record.zOrderIndex,
                    lastActivatedAt: 0
                )
                results.append(ReconciledWindow(item: item, axIndex: nil, frame: record.bounds))
            }
        }

        return results
    }

    // MARK: - Private Helpers

    private struct UnmatchedCGCandidate {
        let record: RawCGWindowInfo
        let inactiveSpaces: Set<UInt64>
        let isOnFullscreenSpace: Bool
        let isOnCurrentSpace: Bool
    }

    private static func hasMeaningfulTitle(_ title: String?) -> Bool {
        guard let trimmed = title?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty,
              trimmed != "Item-0" else {
            return false
        }
        return true
    }

    /// Removes fullscreen toolbar chrome (`NSToolbarFullScreenWindow`), overlapping fullscreen
    /// backdrops/overlays, and untitled duplicate overlay windows sharing the same Space.
    private static func deduplicateUnmatchedCandidates(
        _ candidates: [UnmatchedCGCandidate]
    ) -> [UnmatchedCGCandidate] {
        guard candidates.count > 1 else { return candidates }

        let prioritized = candidates.sorted { lhs, rhs in
            let lhsTitled = hasMeaningfulTitle(lhs.record.title)
            let rhsTitled = hasMeaningfulTitle(rhs.record.title)
            if lhsTitled != rhsTitled {
                return lhsTitled
            }
            let lhsArea = lhs.record.bounds.area
            let rhsArea = rhs.record.bounds.area
            if lhsArea != rhsArea {
                return lhsArea > rhsArea
            }
            if lhs.record.zOrderIndex != rhs.record.zOrderIndex {
                return lhs.record.zOrderIndex < rhs.record.zOrderIndex
            }
            return lhs.record.windowID < rhs.record.windowID
        }

        var accepted: [UnmatchedCGCandidate] = []
        accepted.reserveCapacity(prioritized.count)

        for candidate in prioritized {
            let isDuplicateChrome = accepted.contains { existing in
                let sharesSpace: Bool
                if candidate.inactiveSpaces.isEmpty && existing.inactiveSpaces.isEmpty {
                    sharesSpace = true
                } else {
                    sharesSpace = !candidate.inactiveSpaces.isDisjoint(with: existing.inactiveSpaces)
                }
                guard sharesSpace else { return false }

                let candidateArea = candidate.record.bounds.area
                let overlapRatio = candidateArea > 0
                    ? candidate.record.bounds.intersectionArea(with: existing.record.bounds) / candidateArea
                    : 0

                // On a Fullscreen Space, NSToolbarFullScreenWindow and fullscreen overlays overlap
                // the primary fullscreen window of the same PID (Split View windows sit side-by-side
                // with zero overlap and are both kept).
                if candidate.isOnFullscreenSpace && existing.isOnFullscreenSpace && overlapRatio >= 0.75 {
                    return true
                }

                // Thin top-edge toolbar/titlebar chrome strip overlapping a larger window.
                if candidate.record.bounds.height <= 120,
                   overlapRatio >= 0.75,
                   abs(candidate.record.bounds.y - existing.record.bounds.y) <= 8,
                   !hasMeaningfulTitle(candidate.record.title) {
                    return true
                }

                // Untitled/system-titled duplicate overlay matching an already-accepted titled
                // window's exact frame on the same Space.
                if candidate.record.bounds.approxEqual(to: existing.record.bounds, tolerance: 4.0),
                   hasMeaningfulTitle(existing.record.title),
                   !hasMeaningfulTitle(candidate.record.title) {
                    return true
                }

                return false
            }

            if !isDuplicateChrome {
                accepted.append(candidate)
            }
        }

        return accepted.sorted { lhs, rhs in
            if lhs.record.zOrderIndex != rhs.record.zOrderIndex {
                return lhs.record.zOrderIndex < rhs.record.zOrderIndex
            }
            return lhs.record.windowID < rhs.record.windowID
        }
    }

    private static func fallbackMatchCGWindow(
        axTitle: String,
        axFrame: WindowRect?,
        candidates: [RawCGWindowInfo],
        alreadyHandled: Set<UInt32>
    ) -> RawCGWindowInfo? {
        let unmatched = candidates.filter { !alreadyHandled.contains($0.windowID) }
        guard !unmatched.isEmpty else { return nil }

        if let axFrame {
            if let exact = unmatched.first(where: { record in
                record.bounds.approxEqual(to: axFrame, tolerance: 4.0)
                    && (!axTitle.isEmpty && record.title == axTitle)
            }) {
                return exact
            }
            if let frameMatch = unmatched.first(where: { $0.bounds.approxEqual(to: axFrame, tolerance: 4.0) }) {
                return frameMatch
            }
        }

        if !axTitle.isEmpty, let titleMatch = unmatched.first(where: { $0.title == axTitle }) {
            return titleMatch
        }

        return nil
    }
}
