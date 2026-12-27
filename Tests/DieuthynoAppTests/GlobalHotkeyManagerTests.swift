import AppKit
import Foundation
import DieuthynoCore
import XCTest
@testable import DieuthynoApp

/// Thread-safe collector for suspension notifications (the observer block is `@Sendable`).
private final class SuspensionRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [Bool] = []

    func record(_ notification: Notification) {
        let value = notification.userInfo?[DieuthynoShortcutNotificationKey.isSuspended] as? Bool
        lock.lock()
        defer { lock.unlock() }
        if let value { storage.append(value) }
    }

    var values: [Bool] {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }
}

@MainActor
final class GlobalHotkeyManagerTests: XCTestCase {
    private let sampleHotkey = GlobalHotkey(keyCode: 46, modifiers: [.control, .option, .shift, .command])
    private let otherHotkey = GlobalHotkey(keyCode: 45, modifiers: [.control, .option, .shift, .command])

    private func uniqueBindingID() -> String {
        "test.hotkey.\(UUID().uuidString)"
    }

    // MARK: Metadata derivation

    func testExplicitOverridesWinOverDerivedValues() {
        let manager = GlobalHotkeyManager(
            ownerName: "Custom Owner",
            actionName: "Custom Action",
            bindingID: "custom.binding",
            file: "DieuthynoApp/ForceClickUtility.swift",
            property: "ocrHotkeyManager"
        )

        XCTAssertEqual(manager.ownerName, "Custom Owner")
        XCTAssertEqual(manager.actionName, "Custom Action")
        XCTAssertEqual(manager.bindingID, "custom.binding")
    }

    func testOwnerNameDerivedFromFileID() {
        func owner(_ file: String) -> String {
            GlobalHotkeyManager(bindingID: "owner.\(UUID().uuidString)", file: file, property: "hotkeyManager").ownerName
        }

        XCTAssertEqual(owner("DieuthynoApp/ForceClickUtility.swift"), "Force Click")
        XCTAssertEqual(owner("DieuthynoApp/AirDropUtility.swift"), "AirDrop")
        XCTAssertEqual(owner("DieuthynoApp/MouseFix.swift"), "Mouse Fix")
        XCTAssertEqual(owner("DieuthynoApp/OCRUtility.swift"), "OCR")
        XCTAssertEqual(owner("DieuthynoApp/Utility.swift"), "Utility")
        XCTAssertEqual(owner("Standalone.swift"), "Standalone")
        XCTAssertEqual(owner("DieuthynoApp/NoExtension"), "No Extension")
    }

    func testActionNameDerivedFromProperty() {
        func action(_ property: String) -> String {
            GlobalHotkeyManager(
                bindingID: "action.\(UUID().uuidString)",
                file: "DieuthynoApp/SampleUtility.swift",
                property: property
            ).actionName
        }

        XCTAssertEqual(action("hotkeyManager"), "Toggle Shortcut")
        XCTAssertEqual(action("HotkeyManager"), "Toggle Shortcut")
        XCTAssertEqual(action("hotkey"), "Toggle Shortcut")
        XCTAssertEqual(action("toggleHotkeyManager"), "Toggle Shortcut")
        XCTAssertEqual(action("ocrHotkeyManager"), "OCR")
        XCTAssertEqual(action("colorPickerHotkeyManager"), "Color Picker")
        XCTAssertEqual(action("snapLeftHotkeyManager"), "Snap Left")
        XCTAssertEqual(action("init()"), "Shortcut")
        XCTAssertEqual(action("testSomething()"), "Shortcut")
    }

    func testBindingIDDerivedFromFileStemAndProperty() {
        let manager = GlobalHotkeyManager(
            file: "DieuthynoApp/ForceClickUtility.swift",
            property: "hotkeyManager"
        )
        XCTAssertEqual(manager.bindingID, "hotkey.ForceClickUtility.hotkeyManager")
        XCTAssertEqual(manager.ownerName, "Force Click")
        XCTAssertEqual(manager.actionName, "Toggle Shortcut")
    }

    func testDefaultCallSiteMetadataUsesThisFile() {
        let manager = GlobalHotkeyManager()

        XCTAssertTrue(manager.bindingID.hasPrefix("hotkey.GlobalHotkeyManagerTests."))
        XCTAssertEqual(manager.ownerName, "Global Hotkey Manager Tests")
        // `#function` inside a test method is not a plain identifier.
        XCTAssertEqual(manager.actionName, "Shortcut")
    }

    func testTypeNameFromStoredPropertyInitializerReadsAsToggleShortcut() {
        let manager = GlobalHotkeyManager(
            bindingID: uniqueBindingID(),
            file: "DieuthynoApp/ForceClickUtility.swift",
            property: "ForceClickUtility"
        )
        XCTAssertEqual(manager.actionName, "Toggle Shortcut")
    }

    func testRegisteringNilDropsBindingLeftByFailedRegistration() {
        let id = uniqueBindingID()
        let manager = GlobalHotkeyManager(ownerName: "Sample", actionName: "Toggle", bindingID: id)
        defer { ShortcutRegistry.shared.removeBinding(id: id) }
        // The state after a failed Carbon registration: published binding, nothing registered.
        ShortcutRegistry.shared.setBinding(id: id, ownerName: "Sample", actionName: "Toggle", shortcut: sampleHotkey)

        XCTAssertTrue(manager.register(nil))

        XCTAssertNil(ShortcutRegistry.shared.bindings[id])
    }

    // MARK: Recording suspension

    func testRecordingSuspensionNestingRefcount() {
        XCTAssertFalse(GlobalHotkeyManager.isRecordingSuspended)

        GlobalHotkeyManager.beginRecordingSuspension()
        XCTAssertTrue(GlobalHotkeyManager.isRecordingSuspended)

        GlobalHotkeyManager.beginRecordingSuspension()
        XCTAssertTrue(GlobalHotkeyManager.isRecordingSuspended)

        GlobalHotkeyManager.endRecordingSuspension()
        XCTAssertTrue(GlobalHotkeyManager.isRecordingSuspended, "Outer suspension is still active")

        GlobalHotkeyManager.endRecordingSuspension()
        XCTAssertFalse(GlobalHotkeyManager.isRecordingSuspended)
    }

    func testUnbalancedEndRecordingSuspensionIsIgnored() {
        XCTAssertFalse(GlobalHotkeyManager.isRecordingSuspended)

        GlobalHotkeyManager.endRecordingSuspension()
        XCTAssertFalse(GlobalHotkeyManager.isRecordingSuspended)

        GlobalHotkeyManager.beginRecordingSuspension()
        defer { GlobalHotkeyManager.endRecordingSuspension() }
        XCTAssertTrue(GlobalHotkeyManager.isRecordingSuspended, "A stray end must not underflow the counter")
    }

    func testSuspensionNotificationsPostOnlyOnOutermostTransitions() {
        let recorder = SuspensionRecorder()
        let token = NotificationCenter.default.addObserver(
            forName: .dieuthynoShortcutRecordingSuspensionDidChange,
            object: nil,
            queue: nil
        ) { notification in
            recorder.record(notification)
        }
        defer { NotificationCenter.default.removeObserver(token) }

        GlobalHotkeyManager.beginRecordingSuspension()
        XCTAssertEqual(recorder.values, [true])

        GlobalHotkeyManager.beginRecordingSuspension()
        XCTAssertEqual(recorder.values, [true], "Nested begin does not re-post")

        GlobalHotkeyManager.endRecordingSuspension()
        XCTAssertEqual(recorder.values, [true], "Nested end does not post")

        GlobalHotkeyManager.endRecordingSuspension()
        XCTAssertEqual(recorder.values, [true, false])

        GlobalHotkeyManager.endRecordingSuspension()
        XCTAssertEqual(recorder.values, [true, false], "Unbalanced end posts nothing")
    }

    // MARK: Registration (suspended → no Carbon calls)

    func testRegisterPublishesBindingToShortcutRegistry() {
        GlobalHotkeyManager.beginRecordingSuspension()
        defer { GlobalHotkeyManager.endRecordingSuspension() }

        let id = uniqueBindingID()
        let manager = GlobalHotkeyManager(ownerName: "Sample", actionName: "Toggle", bindingID: id)
        defer {
            manager.unregister()
            ShortcutRegistry.shared.removeBinding(id: id)
        }

        XCTAssertNil(ShortcutRegistry.shared.bindings[id])
        XCTAssertTrue(manager.register(sampleHotkey))

        let entry = ShortcutRegistry.shared.bindings[id]
        XCTAssertEqual(entry?.id, id)
        XCTAssertEqual(entry?.ownerName, "Sample")
        XCTAssertEqual(entry?.actionName, "Toggle")
        XCTAssertEqual(entry?.shortcut, sampleHotkey)
    }

    func testRegisteringSameHotkeyAgainIsIdempotent() {
        GlobalHotkeyManager.beginRecordingSuspension()
        defer { GlobalHotkeyManager.endRecordingSuspension() }

        let id = uniqueBindingID()
        let manager = GlobalHotkeyManager(ownerName: "Sample", actionName: "Toggle", bindingID: id)
        defer {
            manager.unregister()
            ShortcutRegistry.shared.removeBinding(id: id)
        }

        XCTAssertTrue(manager.register(sampleHotkey))
        XCTAssertTrue(manager.register(sampleHotkey))
        XCTAssertEqual(ShortcutRegistry.shared.bindings[id]?.shortcut, sampleHotkey)
    }

    func testRegisteringDifferentHotkeyReplacesBinding() {
        GlobalHotkeyManager.beginRecordingSuspension()
        defer { GlobalHotkeyManager.endRecordingSuspension() }

        let id = uniqueBindingID()
        let manager = GlobalHotkeyManager(ownerName: "Sample", actionName: "Toggle", bindingID: id)
        defer {
            manager.unregister()
            ShortcutRegistry.shared.removeBinding(id: id)
        }

        XCTAssertTrue(manager.register(sampleHotkey))
        XCTAssertTrue(manager.register(otherHotkey))

        XCTAssertEqual(ShortcutRegistry.shared.bindings[id]?.shortcut, otherHotkey)
        XCTAssertTrue(ShortcutRegistry.shared.conflicts(for: sampleHotkey).isEmpty)
    }

    func testInvalidHotkeyIsNotPublished() {
        GlobalHotkeyManager.beginRecordingSuspension()
        defer { GlobalHotkeyManager.endRecordingSuspension() }

        let id = uniqueBindingID()
        let manager = GlobalHotkeyManager(ownerName: "Sample", actionName: "Toggle", bindingID: id)
        defer {
            manager.unregister()
            ShortcutRegistry.shared.removeBinding(id: id)
        }

        // Shift alone is not a valid global shortcut.
        let invalid = GlobalHotkey(keyCode: 3, modifiers: [.shift])
        XCTAssertFalse(invalid.isValidGlobalShortcut)
        XCTAssertTrue(manager.register(invalid))
        XCTAssertNil(ShortcutRegistry.shared.bindings[id])
    }

    func testRegisteringNilClearsExistingBinding() {
        GlobalHotkeyManager.beginRecordingSuspension()
        defer { GlobalHotkeyManager.endRecordingSuspension() }

        let id = uniqueBindingID()
        let manager = GlobalHotkeyManager(ownerName: "Sample", actionName: "Toggle", bindingID: id)
        defer {
            manager.unregister()
            ShortcutRegistry.shared.removeBinding(id: id)
        }

        XCTAssertTrue(manager.register(nil), "Registering nil on a fresh manager is a successful no-op")
        XCTAssertNil(ShortcutRegistry.shared.bindings[id])

        XCTAssertTrue(manager.register(sampleHotkey))
        XCTAssertNotNil(ShortcutRegistry.shared.bindings[id])

        XCTAssertTrue(manager.register(nil))
        XCTAssertNil(ShortcutRegistry.shared.bindings[id])
    }

    func testUnregisterRemovesBindingCleanly() {
        GlobalHotkeyManager.beginRecordingSuspension()
        defer { GlobalHotkeyManager.endRecordingSuspension() }

        let id = uniqueBindingID()
        let manager = GlobalHotkeyManager(ownerName: "Sample", actionName: "Toggle", bindingID: id)
        defer {
            manager.unregister()
            ShortcutRegistry.shared.removeBinding(id: id)
        }

        XCTAssertTrue(manager.register(sampleHotkey))
        XCTAssertNotNil(ShortcutRegistry.shared.bindings[id])

        manager.unregister()
        XCTAssertNil(ShortcutRegistry.shared.bindings[id])
        XCTAssertTrue(ShortcutRegistry.shared.conflicts(for: sampleHotkey).isEmpty)

        // Unregistering twice is harmless and the same hotkey can be registered again.
        manager.unregister()
        XCTAssertTrue(manager.register(sampleHotkey))
        XCTAssertEqual(ShortcutRegistry.shared.bindings[id]?.shortcut, sampleHotkey)
    }

    // MARK: Conflict detection

    func testTwoManagersWithSameShortcutConflict() {
        GlobalHotkeyManager.beginRecordingSuspension()
        defer { GlobalHotkeyManager.endRecordingSuspension() }

        let idA = uniqueBindingID()
        let idB = uniqueBindingID()
        let managerA = GlobalHotkeyManager(ownerName: "Alpha", actionName: "Toggle", bindingID: idA)
        let managerB = GlobalHotkeyManager(ownerName: "Beta", actionName: "Capture", bindingID: idB)
        defer {
            managerA.unregister()
            managerB.unregister()
            ShortcutRegistry.shared.removeBinding(id: idA)
            ShortcutRegistry.shared.removeBinding(id: idB)
        }

        XCTAssertTrue(managerA.register(sampleHotkey))
        XCTAssertTrue(managerB.register(sampleHotkey), "Registration succeeds; conflicts are reported via the registry")

        let conflictsForA = ShortcutRegistry.shared.conflicts(for: sampleHotkey, excluding: idA)
        XCTAssertEqual(conflictsForA.map(\.id), [idB])
        XCTAssertEqual(
            ShortcutRegistry.shared.conflictWarningMessage(for: sampleHotkey, excluding: idA),
            "Conflicts with Beta (Capture)."
        )

        let conflictsForB = ShortcutRegistry.shared.conflicts(for: sampleHotkey, excluding: idB)
        XCTAssertEqual(conflictsForB.map(\.id), [idA])
        XCTAssertEqual(
            ShortcutRegistry.shared.conflictWarningMessage(for: sampleHotkey, excluding: idB),
            "Conflicts with Alpha (Toggle)."
        )

        XCTAssertEqual(
            ShortcutRegistry.shared.conflictWarningMessage(for: sampleHotkey),
            "Conflicts with Alpha (Toggle), Beta (Capture)."
        )
    }

    func testDifferentShortcutsDoNotConflict() {
        GlobalHotkeyManager.beginRecordingSuspension()
        defer { GlobalHotkeyManager.endRecordingSuspension() }

        let idA = uniqueBindingID()
        let idB = uniqueBindingID()
        let managerA = GlobalHotkeyManager(ownerName: "Alpha", actionName: "Toggle", bindingID: idA)
        let managerB = GlobalHotkeyManager(ownerName: "Beta", actionName: "Capture", bindingID: idB)
        defer {
            managerA.unregister()
            managerB.unregister()
            ShortcutRegistry.shared.removeBinding(id: idA)
            ShortcutRegistry.shared.removeBinding(id: idB)
        }

        XCTAssertTrue(managerA.register(sampleHotkey))
        XCTAssertTrue(managerB.register(otherHotkey))

        XCTAssertTrue(ShortcutRegistry.shared.conflicts(for: sampleHotkey, excluding: idA).isEmpty)
        XCTAssertNil(ShortcutRegistry.shared.conflictWarningMessage(for: otherHotkey, excluding: idB))
    }

    func testUnregisteringOneManagerResolvesConflict() {
        GlobalHotkeyManager.beginRecordingSuspension()
        defer { GlobalHotkeyManager.endRecordingSuspension() }

        let idA = uniqueBindingID()
        let idB = uniqueBindingID()
        let managerA = GlobalHotkeyManager(ownerName: "Alpha", actionName: "Toggle", bindingID: idA)
        let managerB = GlobalHotkeyManager(ownerName: "Beta", actionName: "Capture", bindingID: idB)
        defer {
            managerA.unregister()
            managerB.unregister()
            ShortcutRegistry.shared.removeBinding(id: idA)
            ShortcutRegistry.shared.removeBinding(id: idB)
        }

        XCTAssertTrue(managerA.register(sampleHotkey))
        XCTAssertTrue(managerB.register(sampleHotkey))
        XCTAssertFalse(ShortcutRegistry.shared.conflicts(for: sampleHotkey, excluding: idA).isEmpty)

        managerB.unregister()

        XCTAssertTrue(ShortcutRegistry.shared.conflicts(for: sampleHotkey, excluding: idA).isEmpty)
        XCTAssertNil(ShortcutRegistry.shared.bindings[idB])
        XCTAssertNotNil(ShortcutRegistry.shared.bindings[idA], "The other manager keeps its binding")
    }

    // MARK: Callback and modifiers

    func testOnHotKeyPressedCallbackIsStoredAndInvocable() {
        let manager = GlobalHotkeyManager(bindingID: uniqueBindingID())
        XCTAssertNil(manager.onHotKeyPressed)

        var pressCount = 0
        manager.onHotKeyPressed = { pressCount += 1 }
        manager.onHotKeyPressed?()
        manager.onHotKeyPressed?()

        XCTAssertEqual(pressCount, 2)
    }

    func testModifiersFromNSEventFlags() {
        XCTAssertEqual(GlobalHotkey.Modifiers(nsEventFlags: []), [])
        XCTAssertEqual(GlobalHotkey.Modifiers(nsEventFlags: [.command]), [.command])
        XCTAssertEqual(
            GlobalHotkey.Modifiers(nsEventFlags: [.command, .option, .control, .shift]),
            [.command, .option, .control, .shift]
        )
        XCTAssertEqual(
            GlobalHotkey.Modifiers(nsEventFlags: [.shift, .capsLock, .function]),
            [.shift],
            "Unsupported flags are ignored"
        )
    }
}
