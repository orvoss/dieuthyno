import QuartzCore
import XCTest
@testable import DieuthynoApp

@MainActor
final class FileShelfDropViewTests: XCTestCase {
    func testDropPulseScalesAroundTheCentre() {
        let transform = ShelfEmptyDropView.centeredScaleTransform(scale: 1.12, midX: 22, midY: 22)

        XCTAssertEqual(transform.m11 * 22 + transform.m41, 22, accuracy: 0.001)
        XCTAssertEqual(transform.m22 * 22 + transform.m42, 22, accuracy: 0.001)
    }
}
