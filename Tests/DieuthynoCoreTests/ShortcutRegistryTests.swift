import XCTest
@testable import DieuthynoCore

@MainActor
final class ShortcutRegistryTests: XCTestCase {
    private let cmdShiftK = GlobalHotkey(keyCode: 40, modifiers: [.command, .shift])
    private let ctrlOptF = GlobalHotkey(keyCode: 3, modifiers: [.control, .option])
    private let cmdJ = GlobalHotkey(keyCode: 38, modifiers: [.command])
    /// Shift alone is not a primary modifier, so this is not a valid global shortcut.
    private let shiftOnly = GlobalHotkey(keyCode: 40, modifiers: [.shift])
    private let noModifiers = GlobalHotkey(keyCode: 40, modifiers: [])

    // MARK: - setBinding

    func testNewRegistryIsEmpty() {
        let registry = ShortcutRegistry()
        XCTAssertTrue(registry.bindings.isEmpty)
    }

    func testSetBindingStoresValidShortcut() {
        let registry = ShortcutRegistry()
        registry.setBinding(id: "keep-awake.toggle", ownerName: "Keep Awake", actionName: "Toggle", shortcut: cmdShiftK)

        XCTAssertEqual(registry.bindings.count, 1)
        let entry = registry.bindings["keep-awake.toggle"]
        XCTAssertEqual(entry?.id, "keep-awake.toggle")
        XCTAssertEqual(entry?.ownerName, "Keep Awake")
        XCTAssertEqual(entry?.actionName, "Toggle")
        XCTAssertEqual(entry?.shortcut, cmdShiftK)
    }

    func testSetBindingReplacesExistingBindingWithSameID() {
        let registry = ShortcutRegistry()
        registry.setBinding(id: "a", ownerName: "Owner", actionName: "Old", shortcut: cmdShiftK)
        registry.setBinding(id: "a", ownerName: "Owner2", actionName: "New", shortcut: ctrlOptF)

        XCTAssertEqual(registry.bindings.count, 1)
        XCTAssertEqual(registry.bindings["a"]?.ownerName, "Owner2")
        XCTAssertEqual(registry.bindings["a"]?.actionName, "New")
        XCTAssertEqual(registry.bindings["a"]?.shortcut, ctrlOptF)
    }

    func testSetBindingWithNilRemovesExistingBinding() {
        let registry = ShortcutRegistry()
        registry.setBinding(id: "a", ownerName: "Owner", actionName: "Action", shortcut: cmdShiftK)
        registry.setBinding(id: "a", ownerName: "Owner", actionName: "Action", shortcut: nil)

        XCTAssertNil(registry.bindings["a"])
        XCTAssertTrue(registry.bindings.isEmpty)
    }

    func testSetBindingWithInvalidShortcutRemovesExistingBinding() {
        let registry = ShortcutRegistry()
        registry.setBinding(id: "a", ownerName: "Owner", actionName: "Action", shortcut: cmdShiftK)
        registry.setBinding(id: "a", ownerName: "Owner", actionName: "Action", shortcut: shiftOnly)

        XCTAssertNil(registry.bindings["a"])
    }

    func testSetBindingWithInvalidShortcutDoesNotRegisterNewBinding() {
        let registry = ShortcutRegistry()
        registry.setBinding(id: "shift", ownerName: "Owner", actionName: "Action", shortcut: shiftOnly)
        registry.setBinding(id: "none", ownerName: "Owner", actionName: "Action", shortcut: noModifiers)
        registry.setBinding(id: "nil", ownerName: "Owner", actionName: "Action", shortcut: nil)

        XCTAssertTrue(registry.bindings.isEmpty)
    }

    func testClearingOneBindingLeavesOthersUntouched() {
        let registry = ShortcutRegistry()
        registry.setBinding(id: "a", ownerName: "A", actionName: "One", shortcut: cmdShiftK)
        registry.setBinding(id: "b", ownerName: "B", actionName: "Two", shortcut: ctrlOptF)
        registry.setBinding(id: "a", ownerName: "A", actionName: "One", shortcut: nil)

        XCTAssertEqual(Set(registry.bindings.keys), ["b"])
    }

    // MARK: - removeBinding / removeBindings(withPrefix:)

    func testRemoveBindingByID() {
        let registry = ShortcutRegistry()
        registry.setBinding(id: "a", ownerName: "A", actionName: "One", shortcut: cmdShiftK)
        registry.setBinding(id: "b", ownerName: "B", actionName: "Two", shortcut: ctrlOptF)

        registry.removeBinding(id: "a")

        XCTAssertEqual(Set(registry.bindings.keys), ["b"])
    }

    func testRemoveBindingWithUnknownIDIsNoOp() {
        let registry = ShortcutRegistry()
        registry.setBinding(id: "a", ownerName: "A", actionName: "One", shortcut: cmdShiftK)

        registry.removeBinding(id: "missing")

        XCTAssertEqual(Set(registry.bindings.keys), ["a"])
    }

    func testRemoveBindingsWithPrefix() {
        let registry = ShortcutRegistry()
        registry.setBinding(id: "window-snap.left", ownerName: "Window Snap", actionName: "Left", shortcut: cmdShiftK)
        registry.setBinding(id: "window-snap.right", ownerName: "Window Snap", actionName: "Right", shortcut: ctrlOptF)
        registry.setBinding(id: "keep-awake.toggle", ownerName: "Keep Awake", actionName: "Toggle", shortcut: cmdJ)

        registry.removeBindings(withPrefix: "window-snap.")

        XCTAssertEqual(Set(registry.bindings.keys), ["keep-awake.toggle"])
    }

    func testRemoveBindingsWithPrefixIsCaseSensitiveAndExact() {
        let registry = ShortcutRegistry()
        registry.setBinding(id: "Snap.left", ownerName: "A", actionName: "Left", shortcut: cmdShiftK)
        registry.setBinding(id: "snap.left", ownerName: "B", actionName: "Left", shortcut: ctrlOptF)
        registry.setBinding(id: "xsnap.left", ownerName: "C", actionName: "Left", shortcut: cmdJ)

        registry.removeBindings(withPrefix: "snap.")

        XCTAssertEqual(Set(registry.bindings.keys), ["Snap.left", "xsnap.left"])
    }

    func testRemoveBindingsWithNonMatchingPrefixKeepsEverything() {
        let registry = ShortcutRegistry()
        registry.setBinding(id: "a", ownerName: "A", actionName: "One", shortcut: cmdShiftK)

        registry.removeBindings(withPrefix: "zzz")

        XCTAssertEqual(registry.bindings.count, 1)
    }

    func testRemoveBindingsWithEmptyPrefixRemovesAll() {
        let registry = ShortcutRegistry()
        registry.setBinding(id: "a", ownerName: "A", actionName: "One", shortcut: cmdShiftK)
        registry.setBinding(id: "b", ownerName: "B", actionName: "Two", shortcut: ctrlOptF)

        registry.removeBindings(withPrefix: "")

        XCTAssertTrue(registry.bindings.isEmpty)
    }

    // MARK: - conflicts

    func testConflictsReturnsEmptyForNilOrInvalidShortcut() {
        let registry = ShortcutRegistry()
        registry.setBinding(id: "a", ownerName: "A", actionName: "One", shortcut: cmdShiftK)

        XCTAssertTrue(registry.conflicts(for: nil).isEmpty)
        XCTAssertTrue(registry.conflicts(for: shiftOnly).isEmpty)
        XCTAssertTrue(registry.conflicts(for: noModifiers).isEmpty)
    }

    func testConflictsReturnsEmptyWhenNoBindingMatches() {
        let registry = ShortcutRegistry()
        registry.setBinding(id: "a", ownerName: "A", actionName: "One", shortcut: cmdShiftK)

        XCTAssertTrue(registry.conflicts(for: ctrlOptF).isEmpty)
    }

    func testConflictsMatchRequiresIdenticalKeyAndModifiers() {
        let registry = ShortcutRegistry()
        registry.setBinding(id: "a", ownerName: "A", actionName: "One", shortcut: cmdShiftK)

        XCTAssertTrue(registry.conflicts(for: GlobalHotkey(keyCode: 40, modifiers: [.command])).isEmpty)
        XCTAssertTrue(registry.conflicts(for: GlobalHotkey(keyCode: 41, modifiers: [.command, .shift])).isEmpty)
        XCTAssertEqual(registry.conflicts(for: GlobalHotkey(keyCode: 40, modifiers: [.shift, .command])).map(\.id), ["a"])
    }

    func testConflictsAreSortedByOwnerThenAction() {
        let registry = ShortcutRegistry()
        registry.setBinding(id: "3", ownerName: "Zeta", actionName: "Alpha", shortcut: cmdShiftK)
        registry.setBinding(id: "2", ownerName: "Alpha", actionName: "Beta", shortcut: cmdShiftK)
        registry.setBinding(id: "1", ownerName: "Alpha", actionName: "Alpha", shortcut: cmdShiftK)
        registry.setBinding(id: "4", ownerName: "Mid", actionName: "Only", shortcut: cmdShiftK)
        registry.setBinding(id: "other", ownerName: "Aaa", actionName: "Aaa", shortcut: ctrlOptF)

        let result = registry.conflicts(for: cmdShiftK)

        XCTAssertEqual(result.map(\.id), ["1", "2", "4", "3"])
    }

    func testConflictsExcludeSpecifiedID() {
        let registry = ShortcutRegistry()
        registry.setBinding(id: "self", ownerName: "A", actionName: "Self", shortcut: cmdShiftK)
        registry.setBinding(id: "other", ownerName: "B", actionName: "Other", shortcut: cmdShiftK)

        XCTAssertEqual(registry.conflicts(for: cmdShiftK, excluding: "self").map(\.id), ["other"])
        XCTAssertEqual(registry.conflicts(for: cmdShiftK, excluding: "other").map(\.id), ["self"])
        XCTAssertEqual(registry.conflicts(for: cmdShiftK, excluding: "unknown").map(\.id), ["self", "other"])
        XCTAssertEqual(registry.conflicts(for: cmdShiftK, excluding: nil).count, 2)
    }

    func testConflictsExcludingOnlyBindingReturnsEmpty() {
        let registry = ShortcutRegistry()
        registry.setBinding(id: "self", ownerName: "A", actionName: "Self", shortcut: cmdShiftK)

        XCTAssertTrue(registry.conflicts(for: cmdShiftK, excluding: "self").isEmpty)
    }

    // MARK: - conflictWarningMessage

    func testWarningMessageIsNilWithoutConflicts() {
        let registry = ShortcutRegistry()
        registry.setBinding(id: "a", ownerName: "A", actionName: "One", shortcut: cmdShiftK)

        XCTAssertNil(registry.conflictWarningMessage(for: ctrlOptF))
        XCTAssertNil(registry.conflictWarningMessage(for: nil))
        XCTAssertNil(registry.conflictWarningMessage(for: shiftOnly))
        XCTAssertNil(registry.conflictWarningMessage(for: cmdShiftK, excluding: "a"))
    }

    func testWarningMessageForSingleConflict() {
        let registry = ShortcutRegistry()
        registry.setBinding(id: "a", ownerName: "Keep Awake", actionName: "Toggle", shortcut: cmdShiftK)

        XCTAssertEqual(
            registry.conflictWarningMessage(for: cmdShiftK),
            "Conflicts with Keep Awake (Toggle)."
        )
    }

    func testWarningMessageForMultipleConflictsIsSortedAndCommaSeparated() {
        let registry = ShortcutRegistry()
        registry.setBinding(id: "b", ownerName: "Window Snap", actionName: "Left", shortcut: cmdShiftK)
        registry.setBinding(id: "a", ownerName: "Keep Awake", actionName: "Toggle", shortcut: cmdShiftK)
        registry.setBinding(id: "c", ownerName: "Window Snap", actionName: "Center", shortcut: cmdShiftK)

        XCTAssertEqual(
            registry.conflictWarningMessage(for: cmdShiftK),
            "Conflicts with Keep Awake (Toggle), Window Snap (Center), Window Snap (Left)."
        )
    }

    func testWarningMessageHonoursExcludedID() {
        let registry = ShortcutRegistry()
        registry.setBinding(id: "a", ownerName: "Keep Awake", actionName: "Toggle", shortcut: cmdShiftK)
        registry.setBinding(id: "b", ownerName: "Window Snap", actionName: "Left", shortcut: cmdShiftK)

        XCTAssertEqual(
            registry.conflictWarningMessage(for: cmdShiftK, excluding: "a"),
            "Conflicts with Window Snap (Left)."
        )
    }

    // MARK: - BindingEntry / GlobalHotkey

    func testBindingEntryIsEquatableAndIdentifiable() {
        let one = ShortcutRegistry.BindingEntry(id: "x", ownerName: "O", actionName: "A", shortcut: cmdShiftK)
        let same = ShortcutRegistry.BindingEntry(id: "x", ownerName: "O", actionName: "A", shortcut: cmdShiftK)
        let different = ShortcutRegistry.BindingEntry(id: "x", ownerName: "O", actionName: "A", shortcut: ctrlOptF)

        XCTAssertEqual(one, same)
        XCTAssertNotEqual(one, different)
        XCTAssertEqual(one.id, "x")
    }

    func testGlobalHotkeyValidity() {
        XCTAssertTrue(cmdShiftK.isValidGlobalShortcut)
        XCTAssertTrue(ctrlOptF.isValidGlobalShortcut)
        XCTAssertTrue(GlobalHotkey(keyCode: 0, modifiers: [.option]).isValidGlobalShortcut)
        XCTAssertFalse(shiftOnly.isValidGlobalShortcut)
        XCTAssertFalse(noModifiers.isValidGlobalShortcut)
    }

    func testSharedInstanceIsAvailableAndIndependentOfFreshRegistries() {
        let registry = ShortcutRegistry()
        registry.setBinding(id: "isolated.test.\(UUID().uuidString)", ownerName: "A", actionName: "One", shortcut: cmdShiftK)

        XCTAssertFalse(registry === ShortcutRegistry.shared)
        XCTAssertEqual(registry.bindings.count, 1)
    }
}
