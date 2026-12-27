import AppKit
import XCTest
@testable import DieuthynoNotch

final class NotchContentTests: XCTestCase {
    private var newYork: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        return calendar
    }

    private func date(_ month: Int, _ day: Int, _ hour: Int = 0) -> Date {
        newYork.date(from: DateComponents(year: 2027, month: month, day: day, hour: hour))!
    }

    func testMovingADraftAcrossADSTChangeKeepsItsClockTime() {
        var draft = CalendarEventDraft(forDay: date(3, 13), defaultCalendarID: "cal", now: date(1, 1), calendar: newYork)

        draft.moveToDay(date(3, 14), calendar: newYork)

        XCTAssertEqual(draft.startDate, date(3, 14, 9))
        XCTAssertEqual(draft.endDate, date(3, 14, 10))
    }

    func testMidnightToMidnightSpanIsWholeDays() {
        XCTAssertTrue(newYork.isMidnightToMidnight(from: date(3, 13), to: date(3, 14)))
        XCTAssertFalse(newYork.isMidnightToMidnight(from: date(3, 13), to: date(3, 13)))
        XCTAssertFalse(newYork.isMidnightToMidnight(from: date(3, 13), to: date(3, 13, 23)))
    }

    func testPinnedAccountStaysVisibleInTheClosedBar() {
        let providers = (1...5).map { index in
            AIProviderUsage(
                id: "account-\(index)",
                kind: .claude,
                primary: AIUsageWindow(usedPercent: 50, windowMinutes: 300, resetsAt: nil, resetDescription: nil),
                secondary: nil,
                tertiary: nil,
                cost: nil,
                planLabel: nil,
                accountEmail: nil,
                errorMessage: nil
            )
        }

        let bar = AIUsageManager.closedNotchBarProviders(valid: providers, pinned: "account-5", minPercent: 0)

        XCTAssertEqual(bar.map(\.id), ["account-1", "account-2", "account-3", "account-5", "account-4"])
    }

    func testDroppedBarePathBecomesAFileURL() {
        XCTAssertEqual(NSItemProvider.url(fromDroppedString: "/Users/a/file.txt")?.isFileURL, true)
        XCTAssertEqual(
            NSItemProvider.url(fromDroppedString: "https://example.com")?.absoluteString,
            "https://example.com"
        )
    }

    func testThumbnailKeyChangesWhenTheFileIsRewritten() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("NotchContentTests-\(UUID().uuidString).txt")
        defer { try? FileManager.default.removeItem(at: url) }
        try Data("old".utf8).write(to: url)
        let size = CGSize(width: 56, height: 56)
        let before = ThumbnailService.cacheKey(for: url, size: size)

        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSinceNow: 60)],
            ofItemAtPath: url.path
        )

        XCTAssertNotEqual(ThumbnailService.cacheKey(for: url, size: size), before)
    }

    func testTOTPFetchIsRepeatedWhenItCrossesAWindowBoundary() async {
        var times = [Date(timeIntervalSince1970: 59), Date(timeIntervalSince1970: 61)]
        var calls = 0

        let result = await ProtonPassCLIService.withinOneTOTPWindow(now: { times.removeFirst() }) {
            calls += 1
            return calls
        }

        XCTAssertEqual(result, 2)
    }

    @MainActor
    func testShareStillInProgressIsNotEndedByTheStartupTimeout() async throws {
        var finished = false
        let delegate = SharingLifecycleDelegate(id: UUID(), onEnd: {}, onBegin: {}, onFinish: { finished = true })
        let service = NSSharingService(title: "Test", image: NSImage(), alternateImage: nil) {}

        delegate.markServiceBegan()
        delegate.sharingService(service, willShareItems: [])
        try await Task.sleep(for: .milliseconds(2500))
        XCTAssertFalse(finished)

        delegate.sharingService(service, didShareItems: [])
        XCTAssertTrue(finished)
    }
}
