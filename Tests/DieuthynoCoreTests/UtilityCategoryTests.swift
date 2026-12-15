import XCTest
@testable import DieuthynoCore

final class UtilityCategoryTests: XCTestCase {
    // MARK: - UtilityCategory

    func testAllCategoriesHaveNonEmptyTitleAndSymbolName() {
        XCTAssertEqual(UtilityCategory.allCases.count, 6)
        for category in UtilityCategory.allCases {
            XCTAssertFalse(category.title.isEmpty, "\(category) has an empty title")
            XCTAssertFalse(category.symbolName.isEmpty, "\(category) has an empty symbol name")
        }
    }

    func testCategoryTitlesAndSymbolsAreUnique() {
        let titles = UtilityCategory.allCases.map(\.title)
        let symbols = UtilityCategory.allCases.map(\.symbolName)
        XCTAssertEqual(Set(titles).count, titles.count)
        XCTAssertEqual(Set(symbols).count, symbols.count)
    }

    func testCategoryIDMatchesRawValue() {
        for category in UtilityCategory.allCases {
            XCTAssertEqual(category.id, category.rawValue)
        }
    }

    func testCategoryTitlesAreStable() {
        XCTAssertEqual(UtilityCategory.inputAndPointer.title, "Input & Pointer")
        XCTAssertEqual(UtilityCategory.windowsAndDisplay.title, "Windows & Display")
        XCTAssertEqual(UtilityCategory.powerAndHardware.title, "Power & Hardware")
        XCTAssertEqual(UtilityCategory.productivityAndFiles.title, "Productivity & Files")
        XCTAssertEqual(UtilityCategory.networkAndDevices.title, "Network & Devices")
        XCTAssertEqual(UtilityCategory.notch.title, "Notch")
    }

    func testCategoryCodableRoundTrip() throws {
        for category in UtilityCategory.allCases {
            let data = try JSONEncoder().encode(category)
            XCTAssertEqual(try JSONDecoder().decode(UtilityCategory.self, from: data), category)
        }
    }

    // MARK: - defaultCategory(for:)

    private static let expectedDefaultCategories: [(id: String, category: UtilityCategory)] = [
        ("force-click-middle-click", .inputAndPointer),
        ("mouse-fix", .inputAndPointer),
        ("key-remaps", .inputAndPointer),
        ("keyboard-lock", .inputAndPointer),
        ("window-snap", .windowsAndDisplay),
        ("window-switcher", .windowsAndDisplay),
        ("display-control", .windowsAndDisplay),
        ("menu-bar-hider", .windowsAndDisplay),
        ("battery-charge-limit", .powerAndHardware),
        ("system-telemetry", .powerAndHardware),
        ("usb-cable", .powerAndHardware),
        ("keep-awake", .powerAndHardware),
        ("audio-control", .powerAndHardware),
        ("file-shelf", .productivityAndFiles),
        ("maccy-clipboard", .productivityAndFiles),
        ("quick-note", .productivityAndFiles),
        ("quick-system-toggles", .productivityAndFiles),
        ("screen-capture-tools", .productivityAndFiles),
        ("fotmob", .productivityAndFiles),
        ("airdrop", .networkAndDevices),
        ("bluetooth", .networkAndDevices),
        ("tailscale", .networkAndDevices),
        ("deskflow", .networkAndDevices),
        ("speedtest", .networkAndDevices),
        ("notch", .notch),
    ]

    func testDefaultCategoryCoversAll25UtilityIDs() {
        XCTAssertEqual(Self.expectedDefaultCategories.count, 25)
        XCTAssertEqual(Set(Self.expectedDefaultCategories.map(\.id)).count, 25, "Test table has duplicate IDs")

        for (id, expected) in Self.expectedDefaultCategories {
            XCTAssertEqual(UtilityDescriptor.defaultCategory(for: id), expected, "Wrong default category for '\(id)'")
        }
    }

    func testEveryCategoryHasAtLeastOneDefaultUtility() {
        let covered = Set(Self.expectedDefaultCategories.map(\.category))
        XCTAssertEqual(covered, Set(UtilityCategory.allCases))
    }

    func testUnknownIDFallsBackToProductivityAndFiles() {
        XCTAssertEqual(UtilityDescriptor.defaultCategory(for: "does-not-exist"), .productivityAndFiles)
        XCTAssertEqual(UtilityDescriptor.defaultCategory(for: ""), .productivityAndFiles)
        // IDs are matched exactly, not case-insensitively.
        XCTAssertEqual(UtilityDescriptor.defaultCategory(for: "NOTCH"), .productivityAndFiles)
        XCTAssertEqual(UtilityDescriptor.defaultCategory(for: " notch"), .productivityAndFiles)
    }

    // MARK: - UtilityDescriptor category resolution

    func testDescriptorUsesDefaultCategoryWhenNoneGiven() {
        let descriptor = makeDescriptor(id: "bluetooth")
        XCTAssertEqual(descriptor.category, .networkAndDevices)
    }

    func testDescriptorUsesFallbackCategoryForUnknownID() {
        let descriptor = makeDescriptor(id: "brand-new-utility")
        XCTAssertEqual(descriptor.category, .productivityAndFiles)
    }

    func testExplicitCategoryOverridesDefault() {
        let descriptor = makeDescriptor(id: "bluetooth", category: .notch)
        XCTAssertEqual(descriptor.category, .notch)

        let unknown = makeDescriptor(id: "brand-new-utility", category: .powerAndHardware)
        XCTAssertEqual(unknown.category, .powerAndHardware)
    }

    func testDescriptorStoresAllFields() {
        let descriptor = UtilityDescriptor(
            id: "keep-awake",
            name: "Keep Awake",
            shortName: "Awake",
            subtitle: "Prevent sleep",
            symbolName: "cup.and.saucer",
            searchKeywords: ["caffeinate", "sleep"]
        )
        XCTAssertEqual(descriptor.id, "keep-awake")
        XCTAssertEqual(descriptor.name, "Keep Awake")
        XCTAssertEqual(descriptor.shortName, "Awake")
        XCTAssertEqual(descriptor.subtitle, "Prevent sleep")
        XCTAssertEqual(descriptor.symbolName, "cup.and.saucer")
        XCTAssertEqual(descriptor.category, .powerAndHardware)
        XCTAssertEqual(descriptor.searchKeywords, ["caffeinate", "sleep"])
    }

    // MARK: - matches(searchText:)

    private func makeDescriptor(
        id: String = "bluetooth",
        category: UtilityCategory? = nil,
        keywords: [String] = []
    ) -> UtilityDescriptor {
        UtilityDescriptor(
            id: id,
            name: "Quokka Manager",
            shortName: "Quokk",
            subtitle: "Handles wombat tasks",
            symbolName: "star",
            category: category,
            searchKeywords: keywords
        )
    }

    func testEmptyAndWhitespaceQueriesMatchEverything() {
        let descriptor = makeDescriptor()
        XCTAssertTrue(descriptor.matches(searchText: ""))
        XCTAssertTrue(descriptor.matches(searchText: "   "))
        XCTAssertTrue(descriptor.matches(searchText: "\n\t "))
    }

    func testMatchesNameCaseInsensitively() {
        let descriptor = makeDescriptor()
        XCTAssertTrue(descriptor.matches(searchText: "quokka manager"))
        XCTAssertTrue(descriptor.matches(searchText: "QUOKKA"))
        XCTAssertTrue(descriptor.matches(searchText: "kka Man"))
    }

    func testMatchesShortName() {
        let descriptor = UtilityDescriptor(
            id: "x", name: "Alpha", shortName: "Zingle", subtitle: "Beta", symbolName: "star"
        )
        XCTAssertTrue(descriptor.matches(searchText: "zing"))
        XCTAssertTrue(descriptor.matches(searchText: "ZINGLE"))
    }

    func testMatchesSubtitle() {
        let descriptor = makeDescriptor()
        XCTAssertTrue(descriptor.matches(searchText: "wombat"))
        XCTAssertTrue(descriptor.matches(searchText: "WOMBAT TASKS"))
    }

    func testMatchesCategoryTitle() {
        let descriptor = makeDescriptor(id: "bluetooth")
        XCTAssertEqual(descriptor.category, .networkAndDevices)
        XCTAssertTrue(descriptor.matches(searchText: "network"))
        XCTAssertTrue(descriptor.matches(searchText: "NETWORK & devices"))

        let notch = makeDescriptor(id: "notch")
        XCTAssertTrue(notch.matches(searchText: "notch"))
    }

    func testMatchesExplicitCategoryTitleNotDefault() {
        let descriptor = makeDescriptor(id: "bluetooth", category: .notch)
        XCTAssertTrue(descriptor.matches(searchText: "notch"))
        XCTAssertFalse(descriptor.matches(searchText: "network"))
    }

    func testMatchesSearchKeywords() {
        let descriptor = makeDescriptor(keywords: ["Caffeinate", "insomnia"])
        XCTAssertTrue(descriptor.matches(searchText: "caffeinate"))
        XCTAssertTrue(descriptor.matches(searchText: "INSOM"))
    }

    func testQueryIsTrimmedBeforeMatching() {
        let descriptor = makeDescriptor()
        XCTAssertTrue(descriptor.matches(searchText: "  quokka  "))
        XCTAssertTrue(descriptor.matches(searchText: "\nwombat\n"))
    }

    func testNonMatchingQueryReturnsFalse() {
        let descriptor = makeDescriptor(keywords: ["alpha"])
        XCTAssertFalse(descriptor.matches(searchText: "zzz-no-match"))
        XCTAssertFalse(descriptor.matches(searchText: "beta"))
    }

    func testKeywordsAreNotMatchedWhenAbsent() {
        let descriptor = makeDescriptor(keywords: [])
        XCTAssertFalse(descriptor.matches(searchText: "caffeinate"))
    }

    func testDescriptorIDIsNotSearchable() {
        let descriptor = UtilityDescriptor(
            id: "secret-identifier",
            name: "Alpha",
            shortName: "A",
            subtitle: "Beta",
            symbolName: "star"
        )
        XCTAssertFalse(descriptor.matches(searchText: "secret-identifier"))
    }

    // MARK: - UtilityHealthState

    func testHealthStateProperties() {
        XCTAssertTrue(UtilityHealthState.active.isHealthyActive)
        XCTAssertFalse(UtilityHealthState.disabled.isHealthyActive)
        XCTAssertFalse(UtilityHealthState.needsPermission("x").isHealthyActive)
        XCTAssertFalse(UtilityHealthState.error("x").isHealthyActive)

        XCTAssertFalse(UtilityHealthState.active.needsAttention)
        XCTAssertFalse(UtilityHealthState.disabled.needsAttention)
        XCTAssertTrue(UtilityHealthState.needsPermission("x").needsAttention)
        XCTAssertTrue(UtilityHealthState.error("x").needsAttention)
    }

    func testHealthStateStatusLabels() {
        XCTAssertEqual(UtilityHealthState.active.statusLabel, "Active")
        XCTAssertEqual(UtilityHealthState.disabled.statusLabel, "Off")
        XCTAssertEqual(UtilityHealthState.needsPermission("Grant Accessibility").statusLabel, "Grant Accessibility")
        XCTAssertEqual(UtilityHealthState.error("Helper missing").statusLabel, "Helper missing")
    }
}
