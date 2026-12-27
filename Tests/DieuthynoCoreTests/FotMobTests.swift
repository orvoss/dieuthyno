import XCTest
@testable import DieuthynoCore

final class FotMobTests: XCTestCase {
    private static let referenceDate = Date(timeIntervalSince1970: 1_776_000_000) // 2026-04-12T13:20:00Z

    // MARK: - Team ID & URL Parsing

    func testParseTeamIDFromBareIDsAndFotMobURLs() {
        XCTAssertEqual(FotMobParser.parseTeamID(from: "8650"), 8650)
        XCTAssertEqual(FotMobParser.parseTeamID(from: "  9825 \n"), 9825)
        XCTAssertEqual(
            FotMobParser.parseTeamID(from: "https://www.fotmob.com/teams/8650/overview/liverpool"),
            8650
        )
        XCTAssertEqual(
            FotMobParser.parseTeamID(from: "https://www.fotmob.com/teams/8633/fixtures/real-madrid?tab=all"),
            8633
        )
        XCTAssertEqual(
            FotMobParser.parseTeamID(from: "https://www.fotmob.com/en-GB/teams/8634/overview/barcelona"),
            8634
        )
        XCTAssertEqual(
            FotMobParser.parseTeamID(from: "https://fotmob.com/teams/9823"),
            9823
        )
        XCTAssertEqual(
            FotMobParser.parseTeamID(from: "www.fotmob.com/teams/8456/overview/manchester-city"),
            8456
        )
        XCTAssertEqual(
            FotMobParser.parseTeamID(from: "https://www.fotmob.com/api/teams?id=10260"),
            10260
        )
        XCTAssertEqual(
            FotMobParser.parseTeamID(from: "https://www.fotmob.com/api/data/teams?id=10260"),
            10260
        )
    }

    func testParseTeamIDRejectsInvalidInputs() {
        XCTAssertNil(FotMobParser.parseTeamID(from: ""))
        XCTAssertNil(FotMobParser.parseTeamID(from: "   "))
        XCTAssertNil(FotMobParser.parseTeamID(from: "0"))
        XCTAssertNil(FotMobParser.parseTeamID(from: "-8650"))
        XCTAssertNil(FotMobParser.parseTeamID(from: "liverpool"))
        XCTAssertNil(FotMobParser.parseTeamID(from: "https://example.com/teams/8650/overview/liverpool"))
        XCTAssertNil(FotMobParser.parseTeamID(from: "https://www.fotmob.com/matches/4506321"))
        XCTAssertNil(FotMobParser.parseTeamID(from: "https://www.fotmob.com/teams/notanumber/overview"))
    }

    // MARK: - Team Payload Parsing (Live, Completed, Next, Postponed/Cancelled)

    func testParseLiveMatchAndNextFixturePayload() throws {
        let now = Self.isoDate("2026-04-12T16:45:00Z")
        let json = """
        {
          "details": {
            "id": 8650,
            "name": "Liverpool",
            "shortName": "LIV",
            "country": "ENG",
            "primaryColor": "#c8102e"
          },
          "fixtures": {
            "allFixtures": {
              "fixtures": [
                {
                  "id": 4506300,
                  "pageUrl": "/matches/chelsea-vs-liverpool/abc100#4506300",
                  "home": { "id": 8455, "name": "Chelsea", "shortName": "CHE", "score": 1 },
                  "away": { "id": 8650, "name": "Liverpool", "shortName": "LIV", "score": 3 },
                  "tournament": { "name": "Premier League", "leagueId": 47 },
                  "status": {
                    "utcTime": "2026-04-05T15:00:00.000Z",
                    "finished": true,
                    "started": true,
                    "cancelled": false,
                    "scoreStr": "1 - 3",
                    "reason": { "short": "FT", "long": "Full-Time" }
                  }
                },
                {
                  "id": "4506321",
                  "pageUrl": "/matches/liverpool-vs-arsenal/2tm123#4506321",
                  "home": { "id": 8650, "name": "Liverpool", "shortName": "LIV" },
                  "away": { "id": 9825, "name": "Arsenal", "shortName": "ARS" },
                  "tournament": { "name": "Premier League", "leagueId": 47 },
                  "status": {
                    "utcTime": "2026-04-12T15:30:00.000Z",
                    "finished": false,
                    "started": true,
                    "cancelled": false,
                    "ongoing": true,
                    "scoreStr": "2 - 1",
                    "liveTime": { "short": "67'", "long": "67:12" }
                  }
                },
                {
                  "id": "4506350",
                  "pageUrl": "/matches/manchester-city-vs-liverpool/xyz350#4506350",
                  "home": { "id": 8456, "name": "Manchester City", "shortName": "MCI" },
                  "away": { "id": 8650, "name": "Liverpool", "shortName": "LIV" },
                  "tournament": { "name": "Champions League", "leagueId": 42 },
                  "status": {
                    "utcTime": "2026-04-15T19:00:00Z",
                    "finished": false,
                    "started": false,
                    "cancelled": false
                  }
                }
              ]
            }
          }
        }
        """

        let snapshot = try FotMobParser.parseTeamSnapshot(from: Data(json.utf8), now: now)

        XCTAssertEqual(snapshot.team.id, 8650)
        XCTAssertEqual(snapshot.team.name, "Liverpool")
        XCTAssertEqual(snapshot.team.shortName, "LIV")
        XCTAssertEqual(snapshot.team.country, "ENG")
        XCTAssertEqual(snapshot.team.primaryColorHex, "#c8102e")
        XCTAssertEqual(
            snapshot.team.crestURL?.absoluteString,
            "https://images.fotmob.com/image_resources/logo/teamlogo/8650_small.png"
        )
        XCTAssertEqual(
            snapshot.team.pageURL?.absoluteString,
            "https://www.fotmob.com/teams/8650/overview"
        )

        XCTAssertTrue(snapshot.isLive)
        let live = try XCTUnwrap(snapshot.liveMatch)
        XCTAssertEqual(live.id, "4506321")
        XCTAssertEqual(live.home.score, 2)
        XCTAssertEqual(live.away.score, 1)
        XCTAssertEqual(live.status, .live(clock: "67'"))
        XCTAssertEqual(live.status.liveClockDisplay, "67'")
        XCTAssertEqual(live.tournamentName, "Premier League")
        XCTAssertTrue(live.isHome(teamID: 8650))
        XCTAssertEqual(live.venueBadge(forTeamID: 8650), "H")
        XCTAssertEqual(live.opponent(forTeamID: 8650).name, "Arsenal")
        XCTAssertNil(live.outcome(forTeamID: 8650)) // Not finished yet
        XCTAssertEqual(
            live.matchURL?.absoluteString,
            "https://www.fotmob.com/matches/liverpool-vs-arsenal/2tm123#4506321"
        )

        let next = try XCTUnwrap(snapshot.nextMatch)
        XCTAssertEqual(next.id, "4506350")
        XCTAssertEqual(next.status, .scheduled)
        XCTAssertFalse(next.isHome(teamID: 8650))
        XCTAssertEqual(next.venueBadge(forTeamID: 8650), "A")
        XCTAssertEqual(next.opponent(forTeamID: 8650).name, "Manchester City")
        XCTAssertEqual(next.tournamentName, "Champions League")
        XCTAssertEqual(next.kickoff, Self.isoDate("2026-04-15T19:00:00Z"))
    }

    func testParseLastCompletedResultAndOutcomesHomeAndAway() throws {
        let now = Self.isoDate("2026-04-12T12:00:00Z")
        let json = """
        {
          "details": { "id": "8650", "name": "Liverpool" },
          "overview": {
            "lastMatch": {
              "id": "5001",
              "home": { "id": 9825, "name": "Arsenal", "score": 2 },
              "away": { "id": 8650, "name": "Liverpool", "score": 2 },
              "tournament": { "name": "Premier League" },
              "status": {
                "utcTime": "2026-04-10T18:30:00.000Z",
                "started": true,
                "finished": true,
                "cancelled": false
              }
            },
            "nextMatch": {
              "id": "5002",
              "home": { "id": 8650, "name": "Liverpool" },
              "away": { "id": 8455, "name": "Chelsea" },
              "tournament": { "name": "FA Cup" },
              "status": {
                "utcTime": "2026-04-14T16:00:00Z",
                "started": false,
                "finished": false,
                "cancelled": false
              }
            }
          }
        }
        """

        let snapshot = try FotMobParser.parseTeamSnapshot(from: Data(json.utf8), now: now)
        XCTAssertFalse(snapshot.isLive)

        let last = try XCTUnwrap(snapshot.lastCompletedMatch)
        XCTAssertEqual(last.id, "5001")
        XCTAssertFalse(last.isHome(teamID: 8650))
        XCTAssertEqual(last.outcome(forTeamID: 8650), .draw)
        XCTAssertEqual(last.outcome(forTeamID: 8650)?.badgeText, "D")
        XCTAssertEqual(last.matchURL?.absoluteString, "https://www.fotmob.com/matches/5001")

        // Verify Home Win, Home Loss, Away Win, Away Loss directly
        let homeWin = makeMatch(id: "1", homeID: 8650, homeScore: 3, awayID: 9825, awayScore: 1, status: .finished)
        XCTAssertEqual(homeWin.outcome(forTeamID: 8650), .win)
        XCTAssertEqual(homeWin.outcome(forTeamID: 9825), .loss)

        let awayWin = makeMatch(id: "2", homeID: 9825, homeScore: 0, awayID: 8650, awayScore: 2, status: .finished)
        XCTAssertEqual(awayWin.outcome(forTeamID: 8650), .win)
        XCTAssertEqual(awayWin.outcome(forTeamID: 9825), .loss)

        let awayDraw = makeMatch(id: "3", homeID: 9825, homeScore: 1, awayID: 8650, awayScore: 1, status: .finished)
        XCTAssertEqual(awayDraw.outcome(forTeamID: 8650), .draw)
        XCTAssertEqual(awayDraw.outcome(forTeamID: 9825), .draw)
    }

    func testPostponedAndCancelledFixturesAreSkippedForLastAndNextSelection() throws {
        let now = Self.isoDate("2026-04-12T12:00:00Z")
        let json = """
        {
          "details": { "id": 8650, "name": "Liverpool" },
          "fixtures": {
            "allFixtures": {
              "fixtures": [
                {
                  "id": "101",
                  "home": { "id": 8650, "name": "Liverpool", "score": 2 },
                  "away": { "id": 8586, "name": "Tottenham", "score": 0 },
                  "status": {
                    "utcTime": "2026-04-06T14:00:00Z",
                    "started": true,
                    "finished": true,
                    "cancelled": false
                  }
                },
                {
                  "id": "102",
                  "home": { "id": 8650, "name": "Liverpool" },
                  "away": { "id": 8455, "name": "Chelsea" },
                  "status": {
                    "utcTime": "2026-04-11T14:00:00Z",
                    "started": false,
                    "finished": false,
                    "cancelled": true,
                    "reason": { "short": "PPD", "shortKey": "postponed_short", "long": "Postponed" }
                  }
                },
                {
                  "id": "103",
                  "home": { "id": 9825, "name": "Arsenal" },
                  "away": { "id": 8650, "name": "Liverpool" },
                  "status": {
                    "utcTime": "2026-04-13T14:00:00Z",
                    "started": false,
                    "finished": false,
                    "cancelled": true,
                    "reason": { "short": "Canc.", "long": "Cancelled" }
                  }
                },
                {
                  "id": "104",
                  "home": { "id": 8650, "name": "Liverpool" },
                  "away": { "id": 8456, "name": "Manchester City" },
                  "status": {
                    "utcTime": "2026-04-18T16:30:00Z",
                    "started": false,
                    "finished": false,
                    "cancelled": false
                  }
                }
              ]
            }
          }
        }
        """

        let snapshot = try FotMobParser.parseTeamSnapshot(from: Data(json.utf8), now: now)
        XCTAssertEqual(snapshot.currentOrLastMatch?.id, "101")
        XCTAssertEqual(snapshot.nextMatch?.id, "104")
    }

    func testDuplicateMatchMergesRicherFieldsFromOverviewAndAllFixtures() throws {
        let now = Self.isoDate("2026-04-12T16:00:00Z")
        let json = """
        {
          "details": { "id": 8650, "name": "Liverpool" },
          "fixtures": {
            "allFixtures": {
              "fixtures": [
                {
                  "id": "9001",
                  "pageUrl": "/matches/liverpool-vs-arsenal/rich#9001",
                  "home": { "id": 8650, "name": "Liverpool" },
                  "away": { "id": 9825, "name": "Arsenal" },
                  "tournament": { "name": "Premier League" },
                  "status": {
                    "utcTime": "2026-04-12T15:00:00Z",
                    "started": false,
                    "finished": false,
                    "cancelled": false
                  }
                }
              ]
            }
          },
          "overview": {
            "nextMatch": {
              "id": "9001",
              "home": { "id": 8650, "name": "Liverpool", "score": 1 },
              "away": { "id": 9825, "name": "Arsenal", "score": 0 },
              "status": {
                "utcTime": "2026-04-12T15:00:00Z",
                "started": true,
                "finished": false,
                "ongoing": true,
                "liveTime": { "short": "HT" }
              }
            }
          }
        }
        """

        let snapshot = try FotMobParser.parseTeamSnapshot(from: Data(json.utf8), now: now)
        let live = try XCTUnwrap(snapshot.liveMatch)
        XCTAssertEqual(live.id, "9001")
        XCTAssertEqual(live.status, .live(clock: "HT"))
        XCTAssertEqual(live.home.score, 1)
        XCTAssertEqual(live.away.score, 0)
        XCTAssertEqual(live.tournamentName, "Premier League")
        XCTAssertEqual(live.pagePath, "/matches/liverpool-vs-arsenal/rich#9001")
    }

    func testParseInvalidJSONThrowsDecodingError() {
        XCTAssertThrowsError(try FotMobParser.parseTeamSnapshot(from: Data("not json".utf8))) { error in
            guard case FotMobError.decodingError = error else {
                XCTFail("Expected decodingError, got \(error)")
                return
            }
        }

        XCTAssertThrowsError(try FotMobParser.parseTeamSnapshot(from: Data("{}".utf8))) { error in
            guard case FotMobError.decodingError = error else {
                XCTFail("Expected decodingError for missing team details, got \(error)")
                return
            }
        }
    }

    func testParseTeamSnapshotFromNextDataHTMLPayload() throws {
        let now = Self.isoDate("2026-12-08T01:50:00Z")
        let html = """
        <!DOCTYPE html><html lang="en"><head><meta charset="utf-8"/></head><body>
        <script id="__NEXT_DATA__" type="application/json" crossorigin="anonymous">
        {
          "props": {
            "pageProps": {
              "fallback": {
                "team-10260": {
                  "details": {
                    "id": 10260,
                    "name": "Manchester United",
                    "shortName": "Man United",
                    "country": "ENG",
                    "teamColor": "#C70101"
                  },
                  "fixtures": {
                    "allFixtures": {
                      "lastMatch": {
                        "id": 5795551,
                        "pageUrl": "/matches/coventry-city-vs-manchester-united/2yo9qe#5795551",
                        "home": { "id": 10260, "name": "Man United", "score": 3 },
                        "away": { "id": 8669, "name": "Coventry", "score": 1 },
                        "notStarted": false,
                        "tournament": { "name": "Premier League", "leagueId": 47 },
                        "status": {
                          "utcTime": "2026-12-05T16:35:00.000Z",
                          "finished": true,
                          "started": true,
                          "cancelled": false,
                          "scoreStr": "3 - 1",
                          "reason": { "short": "FT", "long": "Full-Time" }
                        }
                      },
                      "nextMatch": {
                        "id": 6106292,
                        "pageUrl": "/matches/manchester-united-vs-rb-leipzig/86k1lsb#6106292",
                        "home": { "id": 10260, "name": "Man United", "score": 0 },
                        "away": { "id": 178475, "name": "RB Leipzig", "score": 0 },
                        "notStarted": true,
                        "tournament": { "name": "Champions League", "leagueId": 42 },
                        "status": {
                          "utcTime": "2026-12-08T20:00:00.000Z",
                          "started": false,
                          "cancelled": false,
                          "finished": false
                        }
                      },
                      "fixtures": []
                    }
                  }
                }
              }
            }
          },
          "page": "/teams/[...params]"
        }
        </script>
        </body></html>
        """

        let snapshot = try FotMobParser.parseTeamSnapshot(from: Data(html.utf8), now: now)
        XCTAssertEqual(snapshot.team.id, 10260)
        XCTAssertEqual(snapshot.team.name, "Manchester United")
        XCTAssertEqual(snapshot.team.shortName, "Man United")
        XCTAssertEqual(snapshot.team.country, "ENG")
        XCTAssertEqual(snapshot.team.primaryColorHex, "#C70101")
        XCTAssertFalse(snapshot.isLive)

        let last = try XCTUnwrap(snapshot.lastCompletedMatch)
        XCTAssertEqual(last.id, "5795551")
        XCTAssertEqual(last.home.score, 3)
        XCTAssertEqual(last.away.score, 1)
        XCTAssertEqual(last.outcome(forTeamID: 10260), .win)

        let next = try XCTUnwrap(snapshot.nextMatch)
        XCTAssertEqual(next.id, "6106292")
        XCTAssertEqual(next.status, .scheduled)
        XCTAssertNil(next.home.score)
        XCTAssertNil(next.away.score)
        XCTAssertEqual(next.tournamentName, "Champions League")
    }

    func testParseTeamSnapshotFromNextDataNullTeamThrowsTeamNotFound() {
        let html = """
        <!DOCTYPE html><html><body>
        <script id="__NEXT_DATA__" type="application/json" crossorigin="anonymous">
        {"props":{"pageProps":{"fallback":{"team-999999999":null}}},"page":"/teams/[...params]"}
        </script>
        </body></html>
        """

        XCTAssertThrowsError(try FotMobParser.parseTeamSnapshot(from: Data(html.utf8))) { error in
            XCTAssertEqual(error as? FotMobError, .teamNotFound)
        }
    }

    func testParseTeamSnapshotPrefersExpectedTeamKeyInNextDataFallback() throws {
        let now = Self.isoDate("2026-12-08T12:00:00Z")
        let html = """
        <!DOCTYPE html><html><body>
        <script id="__NEXT_DATA__" type="application/json">
        {
          "props": {
            "pageProps": {
              "fallback": {
                "team-100": {
                  "details": { "id": 100, "name": "Other Club", "shortName": "OTH" }
                },
                "team-8650": {
                  "details": { "id": 8650, "name": "Liverpool", "shortName": "LIV" }
                }
              }
            }
          },
          "page": "/teams/[...params]"
        }
        </script>
        </body></html>
        """

        let snapshot = try FotMobParser.parseTeamSnapshot(
            from: Data(html.utf8),
            expectedTeamID: 8650,
            now: now
        )
        XCTAssertEqual(snapshot.team.id, 8650)
        XCTAssertEqual(snapshot.team.name, "Liverpool")
    }

    func testParseHTMLWithoutNextDataThrowsDistinctDecodingError() {
        let html = "<!DOCTYPE html><html><body><h1>Just a moment…</h1></body></html>"
        XCTAssertThrowsError(try FotMobParser.parseTeamSnapshot(from: Data(html.utf8))) { error in
            guard case FotMobError.decodingError(let message) = error else {
                XCTFail("Expected decodingError, got \(error)")
                return
            }
            XCTAssertTrue(message.contains("__NEXT_DATA__"), "Expected distinct __NEXT_DATA__ message, got: \(message)")
        }
    }

    func testMergeMatchesPrefersFinishedOverStaleLiveAndPreservesFinishedScore() throws {
        let now = Self.isoDate("2026-04-12T18:00:00Z")
        // Finished in allFixtures (2-1), stale live in overview (1-1) -> finished 2-1 must win.
        let finishedFirstJSON = """
        {
          "details": { "id": 8650, "name": "Liverpool" },
          "fixtures": {
            "allFixtures": {
              "fixtures": [
                {
                  "id": "9100",
                  "home": { "id": 8650, "name": "Liverpool", "score": 2 },
                  "away": { "id": 9825, "name": "Arsenal", "score": 1 },
                  "status": {
                    "utcTime": "2026-04-12T15:00:00Z",
                    "started": true,
                    "finished": true,
                    "cancelled": false,
                    "reason": { "short": "FT" }
                  }
                }
              ]
            }
          },
          "overview": {
            "lastMatch": {
              "id": "9100",
              "home": { "id": 8650, "name": "Liverpool", "score": 1 },
              "away": { "id": 9825, "name": "Arsenal", "score": 1 },
              "status": {
                "utcTime": "2026-04-12T15:00:00Z",
                "started": true,
                "finished": false,
                "ongoing": true,
                "liveTime": { "short": "88'" }
              }
            }
          }
        }
        """

        let snapshot1 = try FotMobParser.parseTeamSnapshot(from: Data(finishedFirstJSON.utf8), now: now)
        XCTAssertFalse(snapshot1.isLive)
        let match1 = try XCTUnwrap(snapshot1.lastCompletedMatch)
        XCTAssertEqual(match1.status, .finished)
        XCTAssertEqual(match1.home.score, 2)
        XCTAssertEqual(match1.away.score, 1)

        // Reverse ordering: stale live in allFixtures (1-1), finished in overview (2-1) -> finished 2-1 must still win.
        let liveFirstJSON = """
        {
          "details": { "id": 8650, "name": "Liverpool" },
          "fixtures": {
            "allFixtures": {
              "fixtures": [
                {
                  "id": "9101",
                  "home": { "id": 8650, "name": "Liverpool", "score": 1 },
                  "away": { "id": 9825, "name": "Arsenal", "score": 1 },
                  "status": {
                    "utcTime": "2026-04-12T15:00:00Z",
                    "started": true,
                    "finished": false,
                    "ongoing": true,
                    "liveTime": { "short": "88'" }
                  }
                }
              ]
            }
          },
          "overview": {
            "lastMatch": {
              "id": "9101",
              "home": { "id": 8650, "name": "Liverpool", "score": 2 },
              "away": { "id": 9825, "name": "Arsenal", "score": 1 },
              "status": {
                "utcTime": "2026-04-12T15:00:00Z",
                "started": true,
                "finished": true,
                "cancelled": false,
                "reason": { "short": "FT" }
              }
            }
          }
        }
        """

        let snapshot2 = try FotMobParser.parseTeamSnapshot(from: Data(liveFirstJSON.utf8), now: now)
        XCTAssertFalse(snapshot2.isLive)
        let match2 = try XCTUnwrap(snapshot2.lastCompletedMatch)
        XCTAssertEqual(match2.status, .finished)
        XCTAssertEqual(match2.home.score, 2)
        XCTAssertEqual(match2.away.score, 1)
    }

    // MARK: - Search Suggestions Parsing

    func testParseSearchSuggestionsModernGroupedFormat() throws {
        let json = """
        [
          {
            "title": { "key": "teams", "value": "Teams" },
            "suggestions": [
              {
                "type": "team",
                "id": "8650",
                "name": "Liverpool",
                "shortName": "LIV",
                "leagueName": "Premier League",
                "countryCode": "ENG"
              },
              {
                "type": "team",
                "id": 8650,
                "name": "Liverpool Duplicate"
              },
              {
                "type": "team",
                "id": 9825,
                "name": "Arsenal",
                "leagueName": "Premier League",
                "countryCode": "ENG"
              }
            ]
          },
          {
            "title": { "key": "players", "value": "Players" },
            "suggestions": [
              {
                "type": "player",
                "id": "292462",
                "name": "Mohamed Salah"
              }
            ]
          }
        ]
        """

        let results = try FotMobParser.parseSearchResults(from: Data(json.utf8))
        XCTAssertEqual(results.count, 2)
        XCTAssertEqual(results[0].id, 8650)
        XCTAssertEqual(results[0].name, "Liverpool")
        XCTAssertEqual(results[0].shortName, "LIV")
        XCTAssertEqual(results[0].subtitle, "Premier League · ENG")
        XCTAssertEqual(results[1].id, 9825)
        XCTAssertEqual(results[1].name, "Arsenal")
    }

    func testParseSearchSuggestionsLegacyTeamSuggestFormat() throws {
        let json = """
        {
          "teamSuggest": [
            {
              "options": [
                {
                  "text": "Real Madrid|8633",
                  "payload": {
                    "id": 8633,
                    "countryCode": "ESP",
                    "leagueName": "LaLiga"
                  }
                }
              ]
            }
          ]
        }
        """

        let results = try FotMobParser.parseSearchResults(from: Data(json.utf8))
        XCTAssertEqual(results.count, 1)
        XCTAssertEqual(results[0].id, 8633)
        XCTAssertEqual(results[0].name, "Real Madrid")
        XCTAssertEqual(results[0].country, "ESP")
    }

    func testParseSearchSuggestionsDataAPIMixedAllGroupFormat() throws {
        let json = """
        [
          {
            "title": { "key": "all", "value": "All" },
            "suggestions": [
              {
                "type": "team",
                "id": "10260",
                "score": 300998,
                "name": "Manchester United",
                "leagueId": 47,
                "leagueName": "Premier League"
              },
              {
                "type": "match",
                "id": "6106292",
                "leagueName": "Champions League",
                "homeTeamId": "10260",
                "homeTeamName": "Manchester United",
                "awayTeamId": "178475",
                "awayTeamName": "RB Leipzig"
              }
            ]
          },
          {
            "title": { "key": "teams", "value": "Teams" },
            "suggestions": [
              {
                "type": "team",
                "id": "10260",
                "name": "Manchester United",
                "leagueName": "Premier League"
              },
              {
                "type": "team",
                "id": "954396",
                "name": "Manchester United (W)",
                "leagueName": "WSL"
              }
            ]
          }
        ]
        """

        let results = try FotMobParser.parseSearchResults(from: Data(json.utf8))
        XCTAssertEqual(results.count, 2)
        XCTAssertEqual(results[0].id, 10260)
        XCTAssertEqual(results[0].name, "Manchester United")
        XCTAssertEqual(results[0].leagueName, "Premier League")
        XCTAssertEqual(results[1].id, 954396)
        XCTAssertEqual(results[1].name, "Manchester United (W)")
    }

    // MARK: - Score String & Countdown Formatting

    func testParseScoreStringVariants() {
        XCTAssertEqual(FotMobParser.parseScoreString("2 - 1")?.home, 2)
        XCTAssertEqual(FotMobParser.parseScoreString("2 - 1")?.away, 1)
        XCTAssertEqual(FotMobParser.parseScoreString("0-0")?.home, 0)
        XCTAssertEqual(FotMobParser.parseScoreString("0-0")?.away, 0)
        XCTAssertEqual(FotMobParser.parseScoreString("1 – 1 (4 - 3)")?.home, 1)
        XCTAssertEqual(FotMobParser.parseScoreString("1 – 1 (4 - 3)")?.away, 1)
        XCTAssertNil(FotMobParser.parseScoreString("vs"))
        XCTAssertNil(FotMobParser.parseScoreString(nil))
    }

    func testCountdownFormatting() {
        let now = Self.referenceDate
        XCTAssertEqual(
            FotMobParser.formatCountdown(until: now.addingTimeInterval((2 * 24 + 4) * 3600), from: now),
            "in 2d 4h"
        )
        XCTAssertEqual(
            FotMobParser.formatCountdown(until: now.addingTimeInterval(3 * 24 * 3600), from: now),
            "in 3d"
        )
        XCTAssertEqual(
            FotMobParser.formatCountdown(until: now.addingTimeInterval(3 * 3600 + 15 * 60), from: now),
            "in 3h 15m"
        )
        XCTAssertEqual(
            FotMobParser.formatCountdown(until: now.addingTimeInterval(2 * 3600), from: now),
            "in 2h"
        )
        XCTAssertEqual(
            FotMobParser.formatCountdown(until: now.addingTimeInterval(45 * 60), from: now),
            "in 45m"
        )
        XCTAssertEqual(
            FotMobParser.formatCountdown(until: now.addingTimeInterval(30), from: now),
            "in <1m"
        )
        XCTAssertEqual(
            FotMobParser.formatCountdown(until: now.addingTimeInterval(-10), from: now),
            "Starting now"
        )
        XCTAssertEqual(
            FotMobParser.formatCountdown(until: now.addingTimeInterval(-120), from: now),
            "Kickoff passed"
        )
    }

    // MARK: - Menu Bar Formatting & Abbreviations

    func testTeamAbbreviationGeneration() {
        XCTAssertEqual(FotMobTeam.abbreviation(name: "Liverpool", shortName: nil), "LIV")
        XCTAssertEqual(FotMobTeam.abbreviation(name: "Liverpool", shortName: "LIV"), "LIV")
        XCTAssertEqual(FotMobTeam.abbreviation(name: "Manchester City", shortName: nil), "MCI")
        XCTAssertEqual(FotMobTeam.abbreviation(name: "FC Barcelona", shortName: nil), "BAR")
        XCTAssertEqual(FotMobTeam.abbreviation(name: "Paris Saint-Germain", shortName: nil), "PSG")
        XCTAssertEqual(FotMobTeam.abbreviation(name: "Real Madrid", shortName: nil), "RMA")
    }

    func testMenuBarTitleFormattingAcrossStyles() {
        let now = Self.referenceDate
        let team = FotMobTeam(id: 8650, name: "Liverpool", shortName: "LIV")

        let liveMatch = FotMobMatch(
            id: "1",
            home: FotMobMatchSide(id: 8650, name: "Liverpool", shortName: "LIV", score: 2),
            away: FotMobMatchSide(id: 9825, name: "Arsenal", shortName: "ARS", score: 1),
            status: .live(clock: "67'"),
            kickoff: now.addingTimeInterval(-4000)
        )
        let liveSnapshot = FotMobTeamSnapshot(team: team, currentOrLastMatch: liveMatch, nextMatch: nil, fetchedAt: now)

        XCTAssertEqual(
            FotMobParser.formatMenuBarTitle(snapshot: liveSnapshot, style: .liveOrNext, now: now),
            "LIV 2-1 ARS 67'"
        )
        XCTAssertEqual(
            FotMobParser.formatMenuBarTitle(snapshot: liveSnapshot, style: .liveOnly, now: now),
            "LIV 2-1 ARS 67'"
        )
        XCTAssertEqual(
            FotMobParser.formatMenuBarTitle(snapshot: liveSnapshot, style: .lastAndNext, now: now),
            "LIV 2-1 ARS 67'"
        )
        XCTAssertNil(
            FotMobParser.formatMenuBarTitle(snapshot: liveSnapshot, style: .iconOnly, now: now)
        )

        // Between matches (last finished + next scheduled)
        let lastMatch = FotMobMatch(
            id: "2",
            home: FotMobMatchSide(id: 8650, name: "Liverpool", shortName: "LIV", score: 2),
            away: FotMobMatchSide(id: 9825, name: "Arsenal", shortName: "ARS", score: 1),
            status: .finished,
            kickoff: now.addingTimeInterval(-4 * 24 * 3600)
        )
        let nextMatch = FotMobMatch(
            id: "3",
            home: FotMobMatchSide(id: 8455, name: "Chelsea", shortName: "CHE"),
            away: FotMobMatchSide(id: 8650, name: "Liverpool", shortName: "LIV"),
            status: .scheduled,
            kickoff: now.addingTimeInterval(2 * 24 * 3600 + 3600)
        )
        let idleSnapshot = FotMobTeamSnapshot(
            team: team,
            currentOrLastMatch: lastMatch,
            nextMatch: nextMatch,
            fetchedAt: now
        )

        XCTAssertNil(FotMobParser.formatMenuBarTitle(snapshot: idleSnapshot, style: .liveOnly, now: now))
        XCTAssertNil(FotMobParser.formatMenuBarTitle(snapshot: idleSnapshot, style: .iconOnly, now: now))
        XCTAssertEqual(
            FotMobParser.formatMenuBarTitle(snapshot: idleSnapshot, style: .liveOrNext, now: now),
            "@ CHE 2d"
        )
        XCTAssertEqual(
            FotMobParser.formatMenuBarTitle(snapshot: idleSnapshot, style: .lastAndNext, now: now),
            "W 2-1 ARS · @ CHE 2d"
        )

        // Nil clock on live match defaults to "LIVE"
        let liveNoClock = FotMobMatch(
            id: "4",
            home: FotMobMatchSide(id: 8650, name: "Liverpool", shortName: "LIV", score: 0),
            away: FotMobMatchSide(id: 9825, name: "Arsenal", shortName: "ARS", score: 0),
            status: .live(clock: nil)
        )
        let noClockSnapshot = FotMobTeamSnapshot(team: team, currentOrLastMatch: liveNoClock, nextMatch: nil, fetchedAt: now)
        XCTAssertEqual(
            FotMobParser.formatMenuBarTitle(snapshot: noClockSnapshot, style: .liveOrNext, now: now),
            "LIV 0-0 ARS LIVE"
        )
    }

    // MARK: - Adaptive Polling Policy & Error Backoff

    func testPollingPolicyLiveMatchUsesConfiguredLiveRefresh() {
        let now = Self.referenceDate
        let team = FotMobTeam(id: 8650, name: "Liverpool")
        let liveMatch = makeMatch(id: "1", homeID: 8650, homeScore: 1, awayID: 9825, awayScore: 0, status: .live(clock: "90+3'"))
        let snapshot = FotMobTeamSnapshot(team: team, currentOrLastMatch: liveMatch, nextMatch: nil, fetchedAt: now)

        let defaultConfig = FotMobConfiguration()
        let defaultDecision = FotMobPollingPolicy.nextPollDecision(snapshot: snapshot, configuration: defaultConfig, now: now)
        XCTAssertEqual(defaultDecision, FotMobPollingDecision(interval: 45, phase: .live))

        let fastConfig = FotMobConfiguration(liveRefreshSeconds: 30)
        let fastDecision = FotMobPollingPolicy.nextPollDecision(snapshot: snapshot, configuration: fastConfig, now: now)
        XCTAssertEqual(fastDecision, FotMobPollingDecision(interval: 30, phase: .live))
    }

    func testPollingPolicyKickoffImminentWindowBeforeAndAfterKickoff() {
        let now = Self.referenceDate
        let team = FotMobTeam(id: 8650, name: "Liverpool")
        let config = FotMobConfiguration()

        // 10 minutes before kickoff -> 60s
        let tenMinBefore = makeMatch(id: "1", homeID: 8650, awayID: 9825, status: .scheduled, kickoff: now.addingTimeInterval(10 * 60))
        let snapBefore = FotMobTeamSnapshot(team: team, currentOrLastMatch: nil, nextMatch: tenMinBefore, fetchedAt: now)
        XCTAssertEqual(
            FotMobPollingPolicy.nextPollDecision(snapshot: snapBefore, configuration: config, now: now),
            FotMobPollingDecision(interval: 60, phase: .kickoffImminent)
        )

        // 90 minutes after scheduled kickoff (still not marked finished) -> 60s
        let ninetyMinAfter = makeMatch(id: "2", homeID: 8650, awayID: 9825, status: .scheduled, kickoff: now.addingTimeInterval(-90 * 60))
        let snapAfter = FotMobTeamSnapshot(team: team, currentOrLastMatch: nil, nextMatch: ninetyMinAfter, fetchedAt: now)
        XCTAssertEqual(
            FotMobPollingPolicy.nextPollDecision(snapshot: snapAfter, configuration: config, now: now),
            FotMobPollingDecision(interval: 60, phase: .kickoffImminent)
        )

        // 135 minutes after scheduled kickoff -> falls back to idle
        let tooLongAfter = makeMatch(id: "3", homeID: 8650, awayID: 9825, status: .scheduled, kickoff: now.addingTimeInterval(-135 * 60))
        let snapStale = FotMobTeamSnapshot(team: team, currentOrLastMatch: nil, nextMatch: tooLongAfter, fetchedAt: now)
        XCTAssertEqual(
            FotMobPollingPolicy.nextPollDecision(snapshot: snapStale, configuration: config, now: now),
            FotMobPollingDecision(interval: 3600, phase: .idle)
        )
    }

    func testPollingPolicyMatchDayAndIdleWindows() {
        let now = Self.referenceDate
        let team = FotMobTeam(id: 8650, name: "Liverpool")
        let config = FotMobConfiguration(idleRefreshMinutes: 60)

        // 6 hours away -> 15 min (900s)
        let matchDay = makeMatch(id: "1", homeID: 8650, awayID: 9825, status: .scheduled, kickoff: now.addingTimeInterval(6 * 3600))
        let matchDaySnap = FotMobTeamSnapshot(team: team, currentOrLastMatch: nil, nextMatch: matchDay, fetchedAt: now)
        XCTAssertEqual(
            FotMobPollingPolicy.nextPollDecision(snapshot: matchDaySnap, configuration: config, now: now),
            FotMobPollingDecision(interval: 900, phase: .matchDay)
        )

        // 3 days away -> idle (60m = 3600s)
        let farAway = makeMatch(id: "2", homeID: 8650, awayID: 9825, status: .scheduled, kickoff: now.addingTimeInterval(72 * 3600))
        let idleSnap = FotMobTeamSnapshot(team: team, currentOrLastMatch: nil, nextMatch: farAway, fetchedAt: now)
        XCTAssertEqual(
            FotMobPollingPolicy.nextPollDecision(snapshot: idleSnap, configuration: config, now: now),
            FotMobPollingDecision(interval: 3600, phase: .idle)
        )

        // Custom idle interval (30m -> 1800s)
        let customIdleConfig = FotMobConfiguration(idleRefreshMinutes: 30)
        XCTAssertEqual(
            FotMobPollingPolicy.nextPollInterval(snapshot: idleSnap, configuration: customIdleConfig, now: now),
            1800
        )
    }

    func testPollingPolicyErrorBackoffProgression() {
        let now = Self.referenceDate
        let config = FotMobConfiguration()

        XCTAssertEqual(
            FotMobPollingPolicy.nextPollDecision(snapshot: nil, configuration: config, consecutiveFailures: 1, now: now),
            FotMobPollingDecision(interval: 120, phase: .errorBackoff(attempt: 1))
        )
        XCTAssertEqual(
            FotMobPollingPolicy.nextPollDecision(snapshot: nil, configuration: config, consecutiveFailures: 2, now: now),
            FotMobPollingDecision(interval: 300, phase: .errorBackoff(attempt: 2))
        )
        XCTAssertEqual(
            FotMobPollingPolicy.nextPollDecision(snapshot: nil, configuration: config, consecutiveFailures: 3, now: now),
            FotMobPollingDecision(interval: 900, phase: .errorBackoff(attempt: 3))
        )
        XCTAssertEqual(
            FotMobPollingPolicy.nextPollDecision(snapshot: nil, configuration: config, consecutiveFailures: 6, now: now),
            FotMobPollingDecision(interval: 900, phase: .errorBackoff(attempt: 6))
        )
    }

    // MARK: - Configuration, Endpoints, & Codable Round-Trips

    func testConfigurationClampingAndCodableRoundTrip() throws {
        var config = FotMobConfiguration(
            isEnabled: true,
            selectedTeamID: 8650,
            selectedTeamName: "Liverpool",
            selectedTeamShortName: "LIV",
            menuBarStyle: .lastAndNext,
            liveRefreshSeconds: 10,   // clamped up to 30
            idleRefreshMinutes: 500   // clamped down to 240
        )
        XCTAssertEqual(config.liveRefreshSeconds, 30)
        XCTAssertEqual(config.idleRefreshMinutes, 240)
        XCTAssertTrue(config.hasSelectedTeam)

        config.liveRefreshSeconds = 999
        config.idleRefreshMinutes = 1
        XCTAssertEqual(config.liveRefreshSeconds, 60)
        XCTAssertEqual(config.idleRefreshMinutes, 15)

        let data = try JSONEncoder().encode(config)
        let decoded = try JSONDecoder().decode(FotMobConfiguration.self, from: data)
        XCTAssertEqual(decoded, config)

        // Empty JSON decodes cleanly with defaults
        let defaultsDecoded = try JSONDecoder().decode(FotMobConfiguration.self, from: Data("{}".utf8))
        XCTAssertEqual(defaultsDecoded, FotMobConfiguration())
        XCTAssertEqual(defaultsDecoded.menuBarStyle, .iconOnly)
    }

    func testSnapshotCodableRoundTripAndEndpoints() throws {
        let now = Self.referenceDate
        let team = FotMobTeam(id: 8650, name: "Liverpool", shortName: "LIV", country: "ENG", primaryColorHex: "#c8102e")
        let match = FotMobMatch(
            id: "4506321",
            home: FotMobMatchSide(id: 8650, name: "Liverpool", shortName: "LIV", score: 2),
            away: FotMobMatchSide(id: 9825, name: "Arsenal", shortName: "ARS", score: 1),
            status: .live(clock: "67'"),
            kickoff: now,
            tournamentName: "Premier League",
            pagePath: "/matches/liverpool-vs-arsenal/2tm123#4506321",
            reasonShort: nil
        )
        let snapshot = FotMobTeamSnapshot(team: team, currentOrLastMatch: match, nextMatch: nil, fetchedAt: now)

        let data = try JSONEncoder().encode(snapshot)
        let decoded = try JSONDecoder().decode(FotMobTeamSnapshot.self, from: data)
        XCTAssertEqual(decoded, snapshot)

        XCTAssertEqual(
            FotMobEndpoints.teamDataURL(teamID: 8650)?.absoluteString,
            "https://www.fotmob.com/teams/8650/fixtures"
        )
        XCTAssertNil(FotMobEndpoints.teamDataURL(teamID: 0))
        XCTAssertEqual(
            FotMobEndpoints.searchSuggestURL(query: "Real Madrid")?.absoluteString,
            "https://www.fotmob.com/api/data/search/suggest?term=Real%20Madrid"
        )
        XCTAssertNil(FotMobEndpoints.searchSuggestURL(query: "   "))
        XCTAssertFalse(FotMobTeamSearchResult.popularTeams.isEmpty)
    }

    func testProtocolIsolatedMockDataSource() async throws {
        let payload = """
        {
          "details": { "id": 9825, "name": "Arsenal", "shortName": "ARS" },
          "overview": {}
        }
        """
        let mock = MockFotMobDataSource(
            teamPayload: Data(payload.utf8),
            searchPayload: Data("[]".utf8)
        )
        let fetched = try await mock.fetchTeamData(teamID: 9825)
        let snapshot = try FotMobParser.parseTeamSnapshot(from: fetched, now: Self.referenceDate)
        XCTAssertEqual(snapshot.team.id, 9825)
        XCTAssertEqual(snapshot.team.name, "Arsenal")

        let searchData = try await mock.searchTeams(query: "Arsenal")
        let searchResults = try FotMobParser.parseSearchResults(from: searchData)
        XCTAssertTrue(searchResults.isEmpty)
    }

    // MARK: - Notification Centre Widget Support

    func testWidgetDeepLinkParsing() {
        XCTAssertEqual(FotMobDeepLink.parse(FotMobWidgetConstants.settingsURL), .settings)
        XCTAssertEqual(FotMobDeepLink.parse(FotMobWidgetConstants.openURL), .open)
        XCTAssertEqual(FotMobDeepLink.parse(FotMobWidgetConstants.refreshURL), .refresh)
        XCTAssertEqual(FotMobDeepLink.parse(URL(string: "dieuthyno://fotmob")!), .open)
        XCTAssertEqual(FotMobDeepLink.parse(URL(string: "DIEUTHYNO://FotMob/Settings")!), .settings)
        XCTAssertNil(FotMobDeepLink.parse(URL(string: "https://www.fotmob.com/teams/8650/overview")!))
        XCTAssertNil(FotMobDeepLink.parse(URL(string: "dieuthyno://other/settings")!))
        XCTAssertNil(FotMobDeepLink.parse(URL(string: "dieuthyno://fotmob/unknown")!))
    }

    func testWidgetStateMatchingSnapshotPrimaryURLAndReferencedTeams() {
        let now = Self.referenceDate
        let team = FotMobTeam(id: 8650, name: "Liverpool", shortName: "LIV")
        let liveMatch = FotMobMatch(
            id: "4506321",
            home: FotMobMatchSide(id: 8650, name: "Liverpool", shortName: "LIV", score: 2),
            away: FotMobMatchSide(id: 9825, name: "Arsenal", shortName: "ARS", score: 1),
            status: .live(clock: "67'"),
            kickoff: now.addingTimeInterval(-4000),
            pagePath: "/matches/liverpool-vs-arsenal/abc#4506321"
        )
        let nextMatch = FotMobMatch(
            id: "4506350",
            home: FotMobMatchSide(id: 8456, name: "Manchester City", shortName: "MCI"),
            away: FotMobMatchSide(id: 8650, name: "Liverpool", shortName: "LIV"),
            status: .scheduled,
            kickoff: now.addingTimeInterval(3 * 86_400)
        )
        let snapshot = FotMobTeamSnapshot(
            team: team,
            currentOrLastMatch: liveMatch,
            nextMatch: nextMatch,
            fetchedAt: now
        )

        let liveState = FotMobWidgetState(
            configuration: FotMobConfiguration(isEnabled: true, selectedTeamID: 8650, selectedTeamName: "Liverpool"),
            snapshot: snapshot,
            updatedAt: now
        )
        XCTAssertEqual(liveState.matchingSnapshot, snapshot)
        XCTAssertEqual(liveState.primaryActionURL, liveMatch.matchURL)
        XCTAssertEqual(liveState.referencedTeamIDs, [8650, 9825, 8456])

        // Mismatched team ignores stale snapshot and falls back to team page URL
        let mismatchedState = FotMobWidgetState(
            configuration: FotMobConfiguration(isEnabled: true, selectedTeamID: 8633, selectedTeamName: "Real Madrid"),
            snapshot: snapshot,
            updatedAt: now
        )
        XCTAssertNil(mismatchedState.matchingSnapshot)
        XCTAssertEqual(mismatchedState.primaryActionURL, FotMobTeam.pageURL(forTeamID: 8633))
        XCTAssertEqual(mismatchedState.referencedTeamIDs, [8633])

        // Disabled or no team selected routes to settings deep link
        let disabledState = FotMobWidgetState(
            configuration: FotMobConfiguration(isEnabled: false, selectedTeamID: 8650),
            snapshot: snapshot,
            updatedAt: now
        )
        XCTAssertEqual(disabledState.primaryActionURL, FotMobWidgetConstants.settingsURL)

        let noTeamState = FotMobWidgetState(
            configuration: FotMobConfiguration(isEnabled: true, selectedTeamID: nil),
            snapshot: nil,
            updatedAt: now
        )
        XCTAssertEqual(noTeamState.primaryActionURL, FotMobWidgetConstants.settingsURL)
    }

    func testWidgetStoreRoundTripCrestCacheAndFresherSnapshotSelection() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("dieuthyno-fotmob-widget-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = FotMobWidgetStore(baseDirectoryURL: tempDir)
        XCTAssertNil(store.loadState())
        XCTAssertNil(store.loadCrestData(forTeamID: 8650))

        let now = Self.referenceDate
        let team = FotMobTeam(id: 8650, name: "Liverpool", shortName: "LIV")
        let olderSnapshot = FotMobTeamSnapshot(team: team, currentOrLastMatch: nil, nextMatch: nil, fetchedAt: now)
        let newerSnapshot = FotMobTeamSnapshot(
            team: team,
            currentOrLastMatch: makeMatch(id: "9", homeID: 8650, homeScore: 1, awayID: 9825, awayScore: 0, status: .finished),
            nextMatch: nil,
            fetchedAt: now.addingTimeInterval(120)
        )
        let otherTeamSnapshot = FotMobTeamSnapshot(
            team: FotMobTeam(id: 9825, name: "Arsenal", shortName: "ARS"),
            currentOrLastMatch: nil,
            nextMatch: nil,
            fetchedAt: now.addingTimeInterval(600)
        )

        let state = FotMobWidgetState(
            configuration: FotMobConfiguration(isEnabled: true, selectedTeamID: 8650, selectedTeamName: "Liverpool"),
            snapshot: olderSnapshot,
            updatedAt: now
        )
        try store.saveState(state)
        XCTAssertEqual(store.loadState(), state)
        XCTAssertEqual(store.loadBestAvailableState(hostDefaultsSuiteName: nil), state)

        let fakePNG = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A])
        try store.saveCrestData(fakePNG, forTeamID: 8650)
        XCTAssertEqual(store.loadCrestData(forTeamID: 8650), fakePNG)

        XCTAssertEqual(
            FotMobWidgetStore.selectFresherSnapshot(primary: olderSnapshot, secondary: newerSnapshot, expectedTeamID: 8650),
            newerSnapshot
        )
        XCTAssertEqual(
            FotMobWidgetStore.selectFresherSnapshot(primary: olderSnapshot, secondary: otherTeamSnapshot, expectedTeamID: 8650),
            olderSnapshot
        )
    }

    func testWidgetTimelinePolicyRefreshStalenessAndEntryDates() {
        let now = Self.referenceDate
        let team = FotMobTeam(id: 8650, name: "Liverpool", shortName: "LIV")
        let config = FotMobConfiguration(
            isEnabled: true,
            selectedTeamID: 8650,
            selectedTeamName: "Liverpool",
            liveRefreshSeconds: 45,
            idleRefreshMinutes: 60
        )

        // Disabled / unselected team -> never reload
        XCTAssertNil(
            FotMobWidgetTimelinePolicy.nextReloadDate(
                state: FotMobWidgetState(configuration: FotMobConfiguration(isEnabled: false, selectedTeamID: 8650), snapshot: nil, updatedAt: now),
                snapshot: nil,
                now: now
            )
        )
        XCTAssertNil(
            FotMobWidgetTimelinePolicy.nextReloadDate(
                state: FotMobWidgetState(configuration: FotMobConfiguration(isEnabled: true, selectedTeamID: nil), snapshot: nil, updatedAt: now),
                snapshot: nil,
                now: now
            )
        )

        // Live match uses budget-friendly minimum 120s reload
        let liveMatch = makeMatch(id: "live", homeID: 8650, homeScore: 1, awayID: 9825, awayScore: 0, status: .live(clock: "55'"))
        let liveSnapshot = FotMobTeamSnapshot(team: team, currentOrLastMatch: liveMatch, nextMatch: nil, fetchedAt: now.addingTimeInterval(-50))
        let state = FotMobWidgetState(configuration: config, snapshot: liveSnapshot, updatedAt: now)
        XCTAssertTrue(FotMobWidgetTimelinePolicy.shouldFetchFreshData(snapshot: liveSnapshot, configuration: config, now: now))
        XCTAssertEqual(
            FotMobWidgetTimelinePolicy.nextReloadDate(state: state, snapshot: liveSnapshot, now: now),
            now.addingTimeInterval(FotMobWidgetTimelinePolicy.minLiveReloadSeconds)
        )

        // Fetch failure schedules retry in 5 minutes
        XCTAssertEqual(
            FotMobWidgetTimelinePolicy.nextReloadDate(state: state, snapshot: liveSnapshot, fetchFailed: true, now: now),
            now.addingTimeInterval(FotMobWidgetTimelinePolicy.errorRetrySeconds)
        )

        // Upcoming match within 2 hours schedules imminent/match-day reload and intermediate entry dates
        let kickoff = now.addingTimeInterval(20 * 60)
        let upcomingMatch = makeMatch(id: "next", homeID: 8650, awayID: 9825, status: .scheduled, kickoff: kickoff)
        let upcomingSnapshot = FotMobTeamSnapshot(team: team, currentOrLastMatch: nil, nextMatch: upcomingMatch, fetchedAt: now.addingTimeInterval(-30))
        XCTAssertFalse(FotMobWidgetTimelinePolicy.shouldFetchFreshData(snapshot: upcomingSnapshot, configuration: config, now: now))
        let reloadDate = FotMobWidgetTimelinePolicy.nextReloadDate(state: state, snapshot: upcomingSnapshot, now: now)
        // Imminent window starts 15m before kickoff = now + 5m, which is earlier than 15m match-day cadence
        XCTAssertEqual(reloadDate, now.addingTimeInterval(5 * 60))

        let entries = FotMobWidgetTimelinePolicy.entryDates(snapshot: upcomingSnapshot, now: now, reloadDate: reloadDate)
        XCTAssertEqual(entries.first, now)
        XCTAssertGreaterThan(entries.count, 1)
    }

    // MARK: - Helpers

    private static func isoDate(_ value: String) -> Date {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        guard let date = formatter.date(from: value) else {
            fatalError("Invalid test ISO date: \(value)")
        }
        return date
    }

    private func makeMatch(
        id: String,
        homeID: Int,
        homeScore: Int? = nil,
        awayID: Int,
        awayScore: Int? = nil,
        status: FotMobMatchStatus,
        kickoff: Date? = nil
    ) -> FotMobMatch {
        FotMobMatch(
            id: id,
            home: FotMobMatchSide(id: homeID, name: "Team \(homeID)", score: homeScore),
            away: FotMobMatchSide(id: awayID, name: "Team \(awayID)", score: awayScore),
            status: status,
            kickoff: kickoff
        )
    }
}

private struct MockFotMobDataSource: FotMobDataSource {
    let teamPayload: Data
    let searchPayload: Data

    func fetchTeamData(teamID: Int) async throws -> Data {
        teamPayload
    }

    func searchTeams(query: String) async throws -> Data {
        searchPayload
    }

    func testParseRejectsAnotherTeamsFallbackPayload() {
        let json = #"{"props":{"pageProps":{"fallback":{"team-100":{"details":{"id":100,"name":"Other Club"}}}}}}"#

        XCTAssertThrowsError(try FotMobParser.parseTeamSnapshot(from: Data(json.utf8), expectedTeamID: 8650)) { error in
            guard case FotMobError.teamNotFound = error else {
                XCTFail("Expected teamNotFound, got \(error)")
                return
            }
        }
    }

    func testRecognisesFotMobWebLinks() {
        XCTAssertTrue(FotMobDeepLink.isFotMobWebURL(URL(string: "https://www.fotmob.com/matches/5001")!))
        XCTAssertFalse(FotMobDeepLink.isFotMobWebURL(URL(string: "https://notfotmob.com/matches/5001")!))
        XCTAssertFalse(FotMobDeepLink.isFotMobWebURL(FotMobWidgetConstants.openURL))
    }
}
