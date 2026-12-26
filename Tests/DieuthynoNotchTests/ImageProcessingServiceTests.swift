import AppKit
import PDFKit
import XCTest
@testable import DieuthynoNotch

final class ImageProcessingServiceTests: XCTestCase {
    func testCreatePDFSkipsUnreadableImages() async throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("ImageProcessingServiceTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        let corrupt = folder.appendingPathComponent("corrupt.jpg")
        try Data("not an image".utf8).write(to: corrupt)

        let bitmap = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 4, pixelsHigh: 4, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ))
        let valid = folder.appendingPathComponent("valid.png")
        try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: valid)

        let result = try await ImageProcessingService.shared.createPDF(from: [corrupt, valid])
        let pdfURL = try XCTUnwrap(result)
        defer { try? FileManager.default.removeItem(at: pdfURL) }

        XCTAssertEqual(PDFDocument(url: pdfURL)?.pageCount, 1)
    }
}
