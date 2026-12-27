import XCTest
@testable import DieuthynoNotch

@MainActor
final class OmniaTimelineTests: XCTestCase {
    private func message(_ index: Int, body: String = "hi") -> MatrixRawEvent {
        MatrixRawEvent(
            eventID: "$\(index)", type: "m.room.message", sender: "@me:example.org", stateKey: nil,
            originServerTs: Int64(index) * 1000, redacts: nil, content: ["body": .string(body)]
        )
    }

    private func makeRoom(events: Range<Int>) -> OmniaManager.RoomState {
        var room = OmniaManager.RoomState(roomID: "!room:example.org")
        for index in events.reversed() {
            room.eventsByID["$\(index)"] = message(index)
            room.timelineOrder.append("$\(index)")
        }
        room.prevBatch = "token"
        room.hasReachedStart = true
        return room
    }

    func testTrimmingRestartsPaginationSoNothingIsSkipped() {
        var room = makeRoom(events: 0..<410)
        room.sortAndTrimTimeline()

        XCTAssertEqual(room.timelineOrder.count, 400)
        XCTAssertEqual(room.timelineOrder.first, "$10")
        XCTAssertNil(room.eventsByID["$9"])
        XCTAssertNil(room.prevBatch)
        XCTAssertFalse(room.hasReachedStart)
    }

    func testRaisedLimitKeepsLoadedHistory() {
        var room = makeRoom(events: 0..<430)
        room.timelineLimit = 500
        room.sortAndTrimTimeline()

        XCTAssertEqual(room.timelineOrder.count, 430)
        XCTAssertEqual(room.timelineOrder.first, "$0")
        XCTAssertEqual(room.prevBatch, "token")
        XCTAssertTrue(room.hasReachedStart)
    }

    func testTrimmingKeepsTheTokenOfAnOpenGap() {
        var room = makeRoom(events: 0..<410)
        room.needsBackfill = true
        room.sortAndTrimTimeline()

        XCTAssertEqual(room.prevBatch, "token")
    }

    func testUnsentMessageIsOnlyConfirmedByANewerCopy() {
        var echo = OmniaManager.LocalEcho(
            txnID: "txn", roomID: "!room:example.org", body: "ok", msgtype: "m.text",
            timestamp: Date(timeIntervalSince1970: 10_000)
        )

        XCTAssertFalse(echo.mayBeConfirmed(by: message(5_000, body: "ok")), "an old message with the same text")
        XCTAssertTrue(echo.mayBeConfirmed(by: message(10_001, body: "ok")))
        XCTAssertTrue(echo.mayBeConfirmed(by: message(9_990, body: "ok")), "clocks can differ slightly")
        XCTAssertFalse(echo.mayBeConfirmed(by: message(10_001, body: "other")))

        echo.assignedEventID = "$sent"
        XCTAssertFalse(echo.mayBeConfirmed(by: message(10_001, body: "ok")))
    }
}
