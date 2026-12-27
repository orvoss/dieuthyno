import Foundation
import XCTest
@testable import DieuthynoNotch

final class NotchMediaTests: XCTestCase {
    func testLyricsSearchURLKeepsQueryCharactersInsideTheirParameter() throws {
        let url = try XCTUnwrap(MusicManager.lyricsSearchURL(title: "1+1=2", artist: "Simon & Garfunkel"))
        let components = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false))

        XCTAssertEqual(components.queryItems, [
            URLQueryItem(name: "track_name", value: "1+1=2"),
            URLQueryItem(name: "artist_name", value: "Simon & Garfunkel")
        ])
        XCTAssertFalse(try XCTUnwrap(components.percentEncodedQuery).contains("+"))
    }

    func testFavoriteSurvivesAnUpdateForTheSameTrackOnly() {
        let favorite = PlaybackState(bundleIdentifier: "com.apple.Music", title: "A", isFavorite: true)
        let sameTrack = PlaybackState(bundleIdentifier: "com.apple.Music", isPlaying: true, title: "A")
        let nextTrack = PlaybackState(bundleIdentifier: "com.apple.Music", title: "B")

        XCTAssertTrue(sameTrack.carryingFavorite(from: favorite).isFavorite)
        XCTAssertFalse(nextTrack.carryingFavorite(from: favorite).isFavorite)
    }

    func testEmptyArtworkDataCountsAsNoArtwork() {
        XCTAssertNil(Data().nonEmpty)
        XCTAssertEqual(Data([1]).nonEmpty, Data([1]))
    }
}
