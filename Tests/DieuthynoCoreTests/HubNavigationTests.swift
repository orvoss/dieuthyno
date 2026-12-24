import DieuthynoCore
import XCTest

final class HubNavigationTests: XCTestCase {
    // Grid with 4 columns:  a b c d / e f | g h i
    private let sections = [["a", "b", "c", "d", "e", "f"], [], ["g", "h", "i"]]

    private func next(_ id: String?, _ direction: HubNavigationDirection, columns: Int = 4) -> String? {
        HubGridNavigator.next(from: id, direction: direction, sections: sections, columns: columns)
    }

    func testMissingOrStaleHighlightStartsAtFirstItem() {
        XCTAssertEqual(next(nil, .down), "a")
        XCTAssertEqual(next("gone", .up), "a")
    }

    func testEmptyGridHasNoHighlight() {
        XCTAssertNil(HubGridNavigator.next(from: "a", direction: .down, sections: [[], []], columns: 4))
    }

    func testVerticalMovementCrossesSectionsAndClampsToShortRows() {
        XCTAssertEqual(next("b", .down), "f")
        XCTAssertEqual(next("d", .down), "f")
        XCTAssertEqual(next("f", .down), "h")
        XCTAssertEqual(next("i", .up), "f")
    }

    func testHorizontalMovementFollowsReadingOrder() {
        XCTAssertEqual(next("d", .right), "e")
        XCTAssertEqual(next("g", .left), "f")
    }

    func testMovementStopsAtEdges() {
        XCTAssertEqual(next("a", .left), "a")
        XCTAssertEqual(next("b", .up), "b")
        XCTAssertEqual(next("i", .right), "i")
        XCTAssertEqual(next("h", .down), "h")
    }

    func testSingleColumnSearchResults() {
        XCTAssertEqual(next("a", .down, columns: 1), "b")
        XCTAssertEqual(next("g", .up, columns: 1), "f")
    }

    // MARK: - Search

    private func descriptor(_ id: String, name: String = "Zzz") -> UtilityDescriptor {
        UtilityDescriptor(id: id, name: name, shortName: name, subtitle: "", symbolName: "star")
    }

    func testDefaultKeywordsCoverEverydayWords() {
        XCTAssertTrue(descriptor("quick-system-toggles").matches(searchText: "dark mode"))
        XCTAssertTrue(descriptor("quick-system-toggles").matches(searchText: "Lock Screen"))
        XCTAssertTrue(descriptor("quick-system-toggles").matches(searchText: "hidden files"))
        XCTAssertTrue(descriptor("keep-awake").matches(searchText: "caffeine"))
        XCTAssertTrue(descriptor("audio-control").matches(searchText: "microphone"))
        XCTAssertFalse(descriptor("unknown").matches(searchText: "caffeine"))
    }

    func testSearchRankPrefersNamesOverKeywords() {
        XCTAssertEqual(descriptor("notch", name: "Notch").searchRank(for: "not"), 0)
        XCTAssertEqual(descriptor("quick-note", name: "Quick Note").searchRank(for: "note"), 1)
        XCTAssertEqual(descriptor("keep-awake").searchRank(for: "caffeine"), 2)
        XCTAssertNil(descriptor("keep-awake").searchRank(for: "wombat"))
    }
}
