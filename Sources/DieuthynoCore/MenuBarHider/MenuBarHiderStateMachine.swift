import Foundation

/// Reveal state for hidden third-party menu bar icons.
public enum MenuBarRevealState: String, Codable, Equatable, Hashable, Sendable {
    case collapsed
    case expandedHidden
    case expandedAll

    /// `true` when at least the primary hidden section is currently revealed.
    public var isExpanded: Bool {
        self != .collapsed
    }

    /// `true` when both the primary hidden section and the always-hidden section are revealed.
    public var showsAlwaysHidden: Bool {
        self == .expandedAll
    }
}

/// Target widths (in points) for the hidden and optional always-hidden `NSStatusItem` dividers.
public struct MenuBarDividerLengths: Equatable, Sendable {
    public let hidden: Double
    public let alwaysHidden: Double?

    public init(hidden: Double, alwaysHidden: Double?) {
        self.hidden = hidden
        self.alwaysHidden = alwaysHidden
    }
}

/// Result of validating left-to-right menu bar ordering of Menu Bar Hider status items
/// before expanding spacer dividers to 10,000pt.
public enum MenuBarDividerOrderStatus: Equatable, Sendable {
    case valid
    case hiddenDividerRightOfToggle
    case alwaysHiddenDividerRightOfHidden
}

/// Pure, deterministic state machine governing Menu Bar Hider reveal transitions,
/// divider spacer widths, and auto-rehide deadlines.
public struct MenuBarHiderStateMachine: Equatable, Sendable {
    /// Width of a visible divider item while its section is expanded.
    public static let compactDividerLength: Double = 16.0
    /// Transparent spacer width pushing icons to the left of the divider off-screen while collapsed.
    public static let collapsedSpacerLength: Double = 10_000.0

    /// Spacer width to use while collapsed. macOS 27 drops any status item whose window is wider
    /// than half the screen (measured on 27.4: 676pt of 1352pt, including 16pt of padding), which
    /// leaves every icon visible. There the spacer stays just under that limit, which is still wide
    /// enough to push the icons to its left out of the menu bar.
    public static func collapsedSpacerLength(screenWidth: Double?, limitsItemWidth: Bool) -> Double {
        guard limitsItemWidth else { return collapsedSpacerLength }
        let width = screenWidth.flatMap { $0.isFinite && $0 > 0 ? $0 : nil } ?? 1_280
        let windowPadding = 16.0
        let safetyMargin = 60.0
        return max(compactDividerLength, (width / 2).rounded(.down) - windowPadding - safetyMargin)
    }

    public private(set) var state: MenuBarRevealState
    public private(set) var scheduledAutoRehideDeadline: Date?

    public init(initialState: MenuBarRevealState = .collapsed) {
        self.state = initialState
        self.scheduledAutoRehideDeadline = nil
    }

    // MARK: - Divider Lengths

    /// Computes the width for the primary hidden divider in the given reveal state.
    public static func hiddenDividerLength(
        for state: MenuBarRevealState,
        collapsedLength: Double = collapsedSpacerLength
    ) -> Double {
        switch state {
        case .collapsed:
            return collapsedLength
        case .expandedHidden, .expandedAll:
            return compactDividerLength
        }
    }

    /// Computes the width for the optional always-hidden divider in the given reveal state.
    /// Returns `nil` when `useAlwaysHiddenSection` is `false`.
    public static func alwaysHiddenDividerLength(
        for state: MenuBarRevealState,
        useAlwaysHiddenSection: Bool,
        collapsedLength: Double = collapsedSpacerLength
    ) -> Double? {
        guard useAlwaysHiddenSection else { return nil }
        switch state {
        case .collapsed, .expandedHidden:
            return collapsedLength
        case .expandedAll:
            return compactDividerLength
        }
    }

    /// Current divider length for the primary hidden divider.
    public var hiddenDividerLength: Double {
        Self.hiddenDividerLength(for: state)
    }

    /// Current divider length for the optional always-hidden divider.
    public func alwaysHiddenDividerLength(useAlwaysHiddenSection: Bool) -> Double? {
        Self.alwaysHiddenDividerLength(for: state, useAlwaysHiddenSection: useAlwaysHiddenSection)
    }

    /// Current divider lengths for both sections based on configuration.
    public func dividerLengths(useAlwaysHiddenSection: Bool) -> MenuBarDividerLengths {
        MenuBarDividerLengths(
            hidden: Self.hiddenDividerLength(for: state),
            alwaysHidden: Self.alwaysHiddenDividerLength(
                for: state,
                useAlwaysHiddenSection: useAlwaysHiddenSection
            )
        )
    }

    /// Validates that status items are ordered left-to-right as:
    /// `[alwaysHiddenDivider (optional)] < [hiddenDivider] < [toggle]`.
    /// Prevents expanding a 10,000pt spacer to the right of the toggle (which would lock out
    /// both the toggle button and Dieuthyno itself).
    public static func validateDividerOrder(
        toggleMinX: Double?,
        hiddenDividerMinX: Double?,
        alwaysHiddenDividerMinX: Double?,
        useAlwaysHiddenSection: Bool
    ) -> MenuBarDividerOrderStatus {
        if let hiddenX = hiddenDividerMinX, let toggleX = toggleMinX, hiddenX >= toggleX {
            return .hiddenDividerRightOfToggle
        }
        if useAlwaysHiddenSection, let alwaysX = alwaysHiddenDividerMinX {
            if let hiddenX = hiddenDividerMinX, alwaysX >= hiddenX {
                return .alwaysHiddenDividerRightOfHidden
            }
            if let toggleX = toggleMinX, alwaysX >= toggleX {
                return .alwaysHiddenDividerRightOfHidden
            }
        }
        return .valid
    }

    /// Computes divider lengths clamped safely to `compactDividerLength` whenever the corresponding
    /// divider is out of order, refusing to expand a 10,000pt spacer that could lock out controls.
    public static func safeDividerLengths(
        for state: MenuBarRevealState,
        useAlwaysHiddenSection: Bool,
        orderStatus: MenuBarDividerOrderStatus,
        collapsedLength: Double = collapsedSpacerLength
    ) -> MenuBarDividerLengths {
        let desiredHidden = hiddenDividerLength(for: state, collapsedLength: collapsedLength)
        let desiredAlwaysHidden = alwaysHiddenDividerLength(
            for: state,
            useAlwaysHiddenSection: useAlwaysHiddenSection,
            collapsedLength: collapsedLength
        )

        switch orderStatus {
        case .valid:
            return MenuBarDividerLengths(hidden: desiredHidden, alwaysHidden: desiredAlwaysHidden)
        case .hiddenDividerRightOfToggle:
            return MenuBarDividerLengths(
                hidden: compactDividerLength,
                alwaysHidden: useAlwaysHiddenSection ? compactDividerLength : nil
            )
        case .alwaysHiddenDividerRightOfHidden:
            return MenuBarDividerLengths(
                hidden: desiredHidden,
                alwaysHidden: useAlwaysHiddenSection ? compactDividerLength : nil
            )
        }
    }

    // MARK: - Transitions

    /// Expands dividers for initial setup (e.g. first enable) so dividers are immediately visible
    /// for `⌘`-dragging icons into place.
    @discardableResult
    public mutating func expandForSetup(useAlwaysHiddenSection: Bool) -> MenuBarRevealState {
        state = useAlwaysHiddenSection ? .expandedAll : .expandedHidden
        scheduledAutoRehideDeadline = nil
        return state
    }

    /// Toggles between collapsed and showing the primary hidden icons.
    /// Calling this from either `.expandedHidden` or `.expandedAll` collapses back to `.collapsed`.
    @discardableResult
    public mutating func toggleHidden() -> MenuBarRevealState {
        switch state {
        case .collapsed:
            state = .expandedHidden
        case .expandedHidden, .expandedAll:
            state = .collapsed
            scheduledAutoRehideDeadline = nil
        }
        return state
    }

    /// Toggles revealing all icons (including the always-hidden tier when enabled).
    /// When `useAlwaysHiddenSection` is `false`, falls back to `toggleHidden()`.
    @discardableResult
    public mutating func toggleAll(useAlwaysHiddenSection: Bool = true) -> MenuBarRevealState {
        guard useAlwaysHiddenSection else {
            return toggleHidden()
        }
        switch state {
        case .collapsed, .expandedHidden:
            state = .expandedAll
        case .expandedAll:
            state = .collapsed
            scheduledAutoRehideDeadline = nil
        }
        return state
    }

    /// Immediately collapses all hidden sections and clears any pending auto-rehide deadline.
    @discardableResult
    public mutating func collapse() -> MenuBarRevealState {
        state = .collapsed
        scheduledAutoRehideDeadline = nil
        return state
    }

    /// Expands the primary hidden section when triggered by hovering over the toggle item.
    /// If already expanded (either hidden or all), preserves the current expanded state.
    @discardableResult
    public mutating func expandFromHover() -> MenuBarRevealState {
        if state == .collapsed {
            state = .expandedHidden
        }
        return state
    }

    /// Reconciles the current state when the always-hidden section setting changes.
    @discardableResult
    public mutating func reconcile(useAlwaysHiddenSection: Bool) -> MenuBarRevealState {
        if !useAlwaysHiddenSection && state == .expandedAll {
            state = .expandedHidden
        }
        return state
    }

    // MARK: - Auto-Rehide

    /// Whether an auto-rehide timer should be scheduled for the current state and configuration.
    public func shouldScheduleAutoRehide(config: MenuBarHiderConfiguration) -> Bool {
        config.autoRehideEnabled && state.isExpanded
    }

    /// Computes the auto-rehide deadline relative to `now`, or `nil` if auto-rehide should not be scheduled.
    public func autoRehideDeadline(now: Date, config: MenuBarHiderConfiguration) -> Date? {
        guard shouldScheduleAutoRehide(config: config) else {
            return nil
        }
        let delay = MenuBarHiderConfiguration.clampAutoRehideDelay(config.autoRehideDelaySeconds)
        return now.addingTimeInterval(delay)
    }

    /// Schedules (or clears) the stored `scheduledAutoRehideDeadline` based on `now` and `config`.
    @discardableResult
    public mutating func scheduleAutoRehide(now: Date, config: MenuBarHiderConfiguration) -> Date? {
        let deadline = autoRehideDeadline(now: now, config: config)
        self.scheduledAutoRehideDeadline = deadline
        return deadline
    }

    /// Clears any active auto-rehide deadline without changing the reveal state.
    public mutating func clearAutoRehideDeadline() {
        scheduledAutoRehideDeadline = nil
    }

    /// Evaluates whether the scheduled auto-rehide deadline has elapsed at `now`.
    /// Collapses to `.collapsed` and returns `true` when auto-rehide fires.
    @discardableResult
    public mutating func evaluateAutoRehide(now: Date) -> Bool {
        guard state.isExpanded, let deadline = scheduledAutoRehideDeadline, now >= deadline else {
            return false
        }
        state = .collapsed
        scheduledAutoRehideDeadline = nil
        return true
    }
}
