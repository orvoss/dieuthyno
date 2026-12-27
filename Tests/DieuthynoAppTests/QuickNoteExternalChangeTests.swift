import AppKit
import DieuthynoCore
import XCTest
@testable import DieuthynoApp

@MainActor
final class QuickNoteExternalChangeTests: XCTestCase {
    private func makeNoteURL() throws -> URL {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("QuickNoteExternalChangeTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        return folder.appendingPathComponent("note.md")
    }

    /// Shows the note so its editor exists, then types into it.
    private func openController(for noteURL: URL, typing text: String) throws -> QuickNoteWindowController {
        _ = NSApplication.shared
        let controller = QuickNoteWindowController(
            configuration: QuickNoteConfiguration(dismissOnBlur: false),
            store: QuickNoteStore(fileURL: noteURL)
        )
        controller.show()
        let panel = try XCTUnwrap(NSApplication.shared.windows.first { $0.delegate === controller })
        let textView = try XCTUnwrap(panel.contentView.flatMap(findTextView))
        textView.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
        return controller
    }

    private func findTextView(in view: NSView) -> NSTextView? {
        if let textView = view as? NSTextView { return textView }
        return view.subviews.lazy.compactMap { self.findTextView(in: $0) }.first
    }

    func testHiddenNotePicksUpAnOutsideEdit() throws {
        let noteURL = try makeNoteURL()
        let controller = try openController(for: noteURL, typing: "mine")
        defer { controller.tearDown() }
        controller.dismiss(.shutdown)

        try Data("edited elsewhere".utf8).write(to: noteURL)

        XCTAssertEqual(controller.currentText(), "edited elsewhere")
    }

    func testDeletedNoteFileIsWrittenAgainWhenShown() async throws {
        let noteURL = try makeNoteURL()
        let controller = try openController(for: noteURL, typing: "mine")
        defer { controller.tearDown() }
        controller.dismiss(.shutdown)
        try FileManager.default.removeItem(at: noteURL)

        controller.show()
        try await Task.sleep(for: .seconds(1))

        XCTAssertEqual(QuickNoteStore(fileURL: noteURL).load(), "mine")
    }

    func testResizingAVisibleNoteReportsItsNewPosition() throws {
        let noteURL = try makeNoteURL()
        let controller = try openController(for: noteURL, typing: "mine")
        defer { controller.tearDown() }
        var reported: QuickNoteRect?
        controller.onGeometryChange = { reported = $0 }

        controller.resizeVisiblePanel(width: 333, height: 222)

        XCTAssertEqual(reported?.height, 222)
    }
}
