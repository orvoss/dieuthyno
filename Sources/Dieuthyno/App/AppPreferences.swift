import Foundation
import Observation
import DieuthynoCore

public enum MenuBarIconStyle: String, CaseIterable, Codable, Sendable, Identifiable {
    case grid
    case circleGrid
    case stack
    case diamond

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .grid: return "Grid"
        case .circleGrid: return "Dots"
        case .stack: return "Layers"
        case .diamond: return "Spark"
        }
    }

    public var symbolName: String {
        switch self {
        case .grid: return "square.grid.2x2"
        case .circleGrid: return "circle.grid.2x2"
        case .stack: return "square.stack.3d.up"
        case .diamond: return "sparkle"
        }
    }

    public var activeSymbolName: String {
        switch self {
        case .grid: return "square.grid.2x2.fill"
        case .circleGrid: return "circle.grid.2x2.fill"
        case .stack: return "square.stack.3d.up.fill"
        case .diamond: return "sparkle"
        }
    }
}

public enum UtilityTileClickBehavior: String, CaseIterable, Codable, Sendable, Identifiable {
    case openControls
    case quickToggle

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .openControls: return "Open Utility Controls"
        case .quickToggle: return "Toggle On / Off"
        }
    }

    public var hint: String {
        switch self {
        case .openControls:
            return "Click an icon to expand its controls. Right-click or Option-click to toggle immediately."
        case .quickToggle:
            return "Click an icon to toggle immediately. Right-click or Option-click to expand controls."
        }
    }
}

@MainActor
@Observable
public final class AppPreferences {
    private enum Keys {
        static let menuBarIcon = "dieuthyno.preferences.menuBarIcon"
        static let tileClickBehavior = "dieuthyno.preferences.tileClickBehavior"
        static let autoCloseAfterQuickToggle = "dieuthyno.preferences.autoCloseAfterQuickToggle"
        static let automaticallyCheckForUpdates = "dieuthyno.preferences.automaticallyCheckForUpdates"
        static let menuBarPinningState = "dieuthyno.preferences.menuBarPinningState"
        static let hideMenuBarIconWhenBoringNotchRunning = "dieuthyno.preferences.hideMenuBarIconWhenBoringNotchRunning"
        static let hiddenHubUtilityIDs = "dieuthyno.preferences.hiddenHubUtilityIDs"
        static let favoriteHubUtilityIDs = "dieuthyno.preferences.favoriteHubUtilityIDs"
        static let customHubOrder = "dieuthyno.preferences.customHubOrder"
        static let hubShortcut = "dieuthyno.preferences.hubShortcut"
    }

    private let defaults: UserDefaults
    private let pinningStore: CodableDefaultsStore<MenuBarPinningState>
    private let hubShortcutStore: CodableDefaultsStore<GlobalHotkey>

    public var menuBarIcon: MenuBarIconStyle {
        didSet {
            defaults.set(menuBarIcon.rawValue, forKey: Keys.menuBarIcon)
            onChanged?()
        }
    }

    public var tileClickBehavior: UtilityTileClickBehavior {
        didSet {
            defaults.set(tileClickBehavior.rawValue, forKey: Keys.tileClickBehavior)
            onChanged?()
        }
    }

    public var autoCloseAfterQuickToggle: Bool {
        didSet {
            defaults.set(autoCloseAfterQuickToggle, forKey: Keys.autoCloseAfterQuickToggle)
            onChanged?()
        }
    }

    public var automaticallyCheckForUpdates: Bool {
        didSet {
            defaults.set(automaticallyCheckForUpdates, forKey: Keys.automaticallyCheckForUpdates)
            onAutoUpdatesChanged?(automaticallyCheckForUpdates)
            onChanged?()
        }
    }

    /// Per-utility individual menu bar visibility state (empty by default so dieuthyno keeps one icon).
    public var pinningState: MenuBarPinningState {
        didSet {
            guard pinningState != oldValue else { return }
            pinningStore.save(pinningState)
            onChanged?()
        }
    }

    public func isUtilityPinned(_ utilityID: String) -> Bool {
        pinningState.isPinned(utilityID)
    }

    public func isUtilityEffectivelyPinned(_ utilityID: String) -> Bool {
        pinningState.isEffectivelyPinned(utilityID)
    }

    public func setUtilityPinned(_ pinned: Bool, id utilityID: String) {
        if pinned && !pinningState.isEnabled {
            pinningState.isEnabled = true
        }
        pinningState.setPinned(pinned, for: utilityID)
    }

    public func toggleUtilityPinned(_ utilityID: String) {
        let next = !isUtilityEffectivelyPinned(utilityID)
        setUtilityPinned(next, id: utilityID)
    }

    public func unpinAllUtilities() {
        pinningState.unpinAll()
    }

    /// Opt-in: hides the main dieuthyno menu bar icon while boring.notch is running.
    public var hideMenuBarIconWhenBoringNotchRunning: Bool {
        didSet {
            guard hideMenuBarIconWhenBoringNotchRunning != oldValue else { return }
            defaults.set(hideMenuBarIconWhenBoringNotchRunning, forKey: Keys.hideMenuBarIconWhenBoringNotchRunning)
            onChanged?()
        }
    }

    // MARK: - Menu Bar Hub Customization

    /// Utilities the user chose to hide from the Menu Bar Hub tile grid.
    public var hiddenHubUtilityIDs: Set<String> {
        didSet {
            guard hiddenHubUtilityIDs != oldValue else { return }
            defaults.set(Array(hiddenHubUtilityIDs).sorted(), forKey: Keys.hiddenHubUtilityIDs)
            onChanged?()
        }
    }

    /// Utilities the user starred; shown first in the hub, in this order.
    public var favoriteHubUtilityIDs: [String] {
        didSet {
            guard favoriteHubUtilityIDs != oldValue else { return }
            defaults.set(favoriteHubUtilityIDs, forKey: Keys.favoriteHubUtilityIDs)
            onChanged?()
        }
    }

    /// Optional user-defined hub order (utilities not listed keep registration order).
    public var customHubOrder: [String] {
        didSet {
            guard customHubOrder != oldValue else { return }
            defaults.set(customHubOrder, forKey: Keys.customHubOrder)
            onChanged?()
        }
    }

    /// Optional global shortcut that opens or closes the hub. Unset by default.
    public var hubShortcut: GlobalHotkey? {
        didSet {
            guard hubShortcut != oldValue else { return }
            if let hubShortcut {
                hubShortcutStore.save(hubShortcut)
            } else {
                hubShortcutStore.remove()
            }
            onHubShortcutChanged?()
        }
    }

    /// `true` when macOS refused `hubShortcut`. Not persisted; set by whoever registers the shortcut.
    public var hubShortcutRegistrationFailed: Bool = false

    public func isUtilityHiddenInHub(_ utilityID: String) -> Bool {
        hiddenHubUtilityIDs.contains(utilityID)
    }

    public func setUtilityHiddenInHub(_ hidden: Bool, id utilityID: String) {
        if hidden {
            hiddenHubUtilityIDs.insert(utilityID)
        } else {
            hiddenHubUtilityIDs.remove(utilityID)
        }
    }

    public func unhideAllHubUtilities() {
        hiddenHubUtilityIDs.removeAll()
    }

    public func isUtilityFavoriteInHub(_ utilityID: String) -> Bool {
        favoriteHubUtilityIDs.contains(utilityID)
    }

    public func toggleUtilityFavoriteInHub(_ utilityID: String) {
        if let index = favoriteHubUtilityIDs.firstIndex(of: utilityID) {
            favoriteHubUtilityIDs.remove(at: index)
        } else {
            favoriteHubUtilityIDs.append(utilityID)
        }
    }

    /// Orders hub entries: favorites first (favorite order), then `customHubOrder`,
    /// then the rest in registration order. Hidden utilities are dropped unless `includeHidden`.
    public func orderedHubEntries(
        from entries: [RegisteredUtility],
        includeHidden: Bool = false
    ) -> [RegisteredUtility] {
        let visible = includeHidden
            ? entries
            : entries.filter { !hiddenHubUtilityIDs.contains($0.id) }

        var byID: [String: RegisteredUtility] = [:]
        for entry in visible where byID[entry.id] == nil {
            byID[entry.id] = entry
        }

        var result: [RegisteredUtility] = []
        var placed = Set<String>()

        func place(_ ids: [String]) {
            for id in ids where !placed.contains(id) {
                if let entry = byID[id] {
                    result.append(entry)
                    placed.insert(id)
                }
            }
        }

        place(favoriteHubUtilityIDs)
        place(customHubOrder)
        place(visible.map(\.id))
        return result
    }

    public var onChanged: (() -> Void)?
    public var onAutoUpdatesChanged: ((Bool) -> Void)?
    public var onHubShortcutChanged: (() -> Void)?

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.pinningStore = CodableDefaultsStore<MenuBarPinningState>(
            key: Keys.menuBarPinningState,
            defaults: defaults,
            category: "AppPreferences"
        )
        let hubShortcutStore = CodableDefaultsStore<GlobalHotkey>(
            key: Keys.hubShortcut,
            defaults: defaults,
            category: "AppPreferences"
        )
        self.hubShortcutStore = hubShortcutStore
        self.hubShortcut = defaults.data(forKey: Keys.hubShortcut)
            .flatMap { try? JSONDecoder().decode(GlobalHotkey.self, from: $0) }

        if let rawIcon = defaults.string(forKey: Keys.menuBarIcon),
           let parsed = MenuBarIconStyle(rawValue: rawIcon) {
            self.menuBarIcon = parsed
        } else {
            self.menuBarIcon = .grid
        }

        if let rawBehavior = defaults.string(forKey: Keys.tileClickBehavior),
           let parsed = UtilityTileClickBehavior(rawValue: rawBehavior) {
            self.tileClickBehavior = parsed
        } else {
            self.tileClickBehavior = .openControls
        }

        self.autoCloseAfterQuickToggle = defaults.bool(forKey: Keys.autoCloseAfterQuickToggle)

        if defaults.object(forKey: Keys.automaticallyCheckForUpdates) == nil {
            self.automaticallyCheckForUpdates = true
        } else {
            self.automaticallyCheckForUpdates = defaults.bool(forKey: Keys.automaticallyCheckForUpdates)
        }

        self.pinningState = pinningStore
            .load(default: MenuBarPinningState())
            .normalizedForPerUtilityToggles()

        self.hideMenuBarIconWhenBoringNotchRunning = defaults.bool(
            forKey: Keys.hideMenuBarIconWhenBoringNotchRunning
        )

        self.hiddenHubUtilityIDs = Set(defaults.stringArray(forKey: Keys.hiddenHubUtilityIDs) ?? [])
        self.favoriteHubUtilityIDs = defaults.stringArray(forKey: Keys.favoriteHubUtilityIDs) ?? []
        self.customHubOrder = defaults.stringArray(forKey: Keys.customHubOrder) ?? []
    }
}
