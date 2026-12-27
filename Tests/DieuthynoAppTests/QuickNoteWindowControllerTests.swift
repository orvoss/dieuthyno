import AppKit
import DieuthynoCore
import XCTest
@testable import DieuthynoApp

@MainActor
final class QuickNoteWindowControllerTests: XCTestCase {
    private func makeFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("QuickNoteWindowControllerTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
            try? FileManager.default.removeItem(at: folder)
        }
        return folder
    }

    /// Shows the note so its editor exists.
    private func openController(for url: URL) throws -> (QuickNoteWindowController, NSTextView) {
        _ = NSApplication.shared
        let controller = QuickNoteWindowController(
            configuration: QuickNoteConfiguration(dismissOnBlur: false),
            store: QuickNoteStore(fileURL: url)
        )
        controller.show()
        let panel = try XCTUnwrap(NSApplication.shared.windows.first { $0.delegate === controller })
        return (controller, try XCTUnwrap(panel.contentView.flatMap(findTextView)))
    }

    private func findTextView(in view: NSView) -> NSTextView? {
        if let textView = view as? NSTextView { return textView }
        return view.subviews.lazy.compactMap { self.findTextView(in: $0) }.first
    }

    private func type(_ text: String, into textView: NSTextView) {
        textView.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
    }

    func testSwitchingFilesKeepsTextThatCouldNotBeSaved() throws {
        let locked = try makeFolder()
        let other = try makeFolder().appendingPathComponent("other.md")
        try Data("other note".utf8).write(to: other)
        let (controller, textView) = try openController(for: locked.appendingPathComponent("note.md"))
        defer { controller.tearDown() }

        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: locked.path)
        type("unsaved", into: textView)

        let target = QuickNoteStore(fileURL: other)
        XCTAssertThrowsError(try controller.switchStore(to: target))
        XCTAssertEqual(controller.currentText(), "unsaved")

        try controller.switchStore(to: target, discardingUnsavedText: true)
        XCTAssertEqual(controller.currentText(), "other note")
    }

    func testSwitchingToNewFileRescuesTextThatCouldNotBeSaved() throws {
        let locked = try makeFolder()
        let target = QuickNoteStore(fileURL: try makeFolder().appendingPathComponent("new.md"))
        let (controller, textView) = try openController(for: locked.appendingPathComponent("note.md"))
        defer { controller.tearDown() }

        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: locked.path)
        type("unsaved", into: textView)
        try controller.switchStore(to: target)

        XCTAssertEqual(try target.loadOrThrow(), "unsaved")
    }

    func testSwitchingToNonUTF8FileIsRefused() throws {
        let folder = try makeFolder()
        let latin1 = folder.appendingPathComponent("latin1.txt")
        let original = Data([0x63, 0x61, 0x66, 0xE9])
        try original.write(to: latin1)
        let (controller, textView) = try openController(for: folder.appendingPathComponent("note.md"))
        defer { controller.tearDown() }

        XCTAssertThrowsError(try controller.switchStore(to: QuickNoteStore(fileURL: latin1)))
        type("still my note", into: textView)
        XCTAssertTrue(controller.flushSave())

        XCTAssertEqual(try Data(contentsOf: latin1), original)
        XCTAssertEqual(QuickNoteStore(fileURL: folder.appendingPathComponent("note.md")).load(), "still my note")
    }

    func testTypingIsBlockedUntilAFailedReadRecovers() throws {
        // A directory at the note path exists but can't be read as a file.
        let url = try makeFolder().appendingPathComponent("note.md")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        let (controller, textView) = try openController(for: url)
        defer { controller.tearDown() }

        type("lost", into: textView)
        XCTAssertEqual(textView.string, "")

        try FileManager.default.removeItem(at: url)
        try Data("saved note".utf8).write(to: url)
        controller.dismiss(.shutdown)
        controller.show()
        XCTAssertEqual(textView.string, "saved note")

        type("!", into: textView)
        XCTAssertTrue(controller.flushSave())
        XCTAssertEqual(QuickNoteStore(fileURL: url).load(), "saved note!")
    }
}
