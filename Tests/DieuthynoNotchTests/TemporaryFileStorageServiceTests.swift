import XCTest
@testable import DieuthynoNotch

final class TemporaryFileStorageServiceTests: XCTestCase {
    func testCreateZipKeepsAnItemNamedLikeTheArchive() async throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("TemporaryFileStorageServiceTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let nested = folder.appendingPathComponent("Archive.zip")
        let notes = folder.appendingPathComponent("notes.txt")
        try Data("pretend archive".utf8).write(to: nested)
        try Data("notes".utf8).write(to: notes)

        let result = await TemporaryFileStorageService.shared.createZip(from: [nested, notes])
        let archive = try XCTUnwrap(result)
        defer { try? FileManager.default.removeItem(at: archive.deletingLastPathComponent()) }

        let listing = Process()
        let output = Pipe()
        listing.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        listing.arguments = ["-Z1", archive.path]
        listing.standardOutput = output
        try listing.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        listing.waitUntilExit()

        let names = Set(String(decoding: data, as: UTF8.self).split(separator: "\n").map(String.init))
        XCTAssertTrue(names.isSuperset(of: ["Archive.zip", "notes.txt"]), "\(names)")
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: archive.deletingLastPathComponent().path)
        XCTAssertEqual(leftovers, ["Archive.zip"])
    }
}
