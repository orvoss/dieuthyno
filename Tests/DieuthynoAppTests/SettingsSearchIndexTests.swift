import DieuthynoCore
import DieuthynoNotch
import Foundation
import XCTest
@testable import DieuthynoApp

final class SettingsSearchIndexTests: XCTestCase {
    private func search(_ query: String) -> [SettingsSearchEntry] {
        SettingsSearchIndex.search(query) { page in
            switch page {
            case .general: return "General"
            case .utilitiesOverview: return "Utilities"
            case .utility(let id): return id.replacingOccurrences(of: "-", with: " ")
            case .notch(let tab): return "Notch \(tab)"
            }
        }
    }

    // MARK: Matching

    func testShortcutSearchFindsMenuBarHiderToggle() {
        for query in ["shortcut", "keybind", "hotkey", "hider shortcut", "chevron"] {
            XCTAssertTrue(
                search(query).contains { $0.page == .utility("menu-bar-hider") && $0.title == "Toggle Hidden Icons" },
                "\"\(query)\" should find the Menu Bar Hider shortcut"
            )
        }
    }

    func testTitlePrefixRanksFirst() {
        XCTAssertEqual(search("launch").first?.title, "Launch at Login")
        XCTAssertEqual(search("DARK").first?.title, "Dark Mode")
    }

    func testPageNameAloneListsNoSettings() {
        let entries = [
            SettingsSearchEntry(page: .general, section: "Sound", title: "Volume", keywords: [])
        ]
        XCTAssertTrue(SettingsSearchIndex.search("general", in: entries) { _ in "General" }.isEmpty)
        XCTAssertEqual(SettingsSearchIndex.search("general volume", in: entries) { _ in "General" }, entries)
    }

    func testBlankAndUnknownQueriesFindNothing() {
        XCTAssertTrue(search("   ").isEmpty)
        XCTAssertTrue(search("zzzznotasetting").isEmpty)
    }

    // MARK: Index matches the real pages

    func testEntriesAreUnique() {
        XCTAssertEqual(Set(SettingsSearchIndex.entries).count, SettingsSearchIndex.entries.count)
    }

    func testNotchEntriesPointAtVisibleTabs() {
        for case .notch(let tabID) in SettingsSearchIndex.entries.map(\.page) {
            guard let tab = NotchSettingsTab(rawValue: tabID) else {
                XCTFail("Unknown Notch tab \(tabID)")
                continue
            }
            XCTAssertTrue(NotchSettingsTab.primaryTabs.contains(tab), "\(tabID) isn't in the tab bar")
        }
    }

    func testTitlesAndSectionsExistInPageSource() throws {
        let sources = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources")
        var cache: [SettingsSearchPage: String] = [:]

        for entry in SettingsSearchIndex.entries {
            let source: String
            if let cached = cache[entry.page] {
                source = cached
            } else {
                source = try pageSource(entry.page, sources: sources)
                cache[entry.page] = source
            }
            XCTAssertTrue(
                source.contains("\"\(entry.title)\""),
                "\"\(entry.title)\" is no longer on \(entry.page)"
            )
            if let section = entry.section {
                XCTAssertTrue(
                    source.contains("SettingsGroup(\"\(section)\")")
                        || source.contains("SettingsSectionTitle(\"\(section)\")"),
                    "Section \"\(section)\" on \(entry.page) can't be jumped to"
                )
            }
        }
    }

    private func pageSource(_ page: SettingsSearchPage, sources: URL) throws -> String {
        let utilities = sources.appendingPathComponent("Dieuthyno/Utilities")
        let components = sources.appendingPathComponent("Dieuthyno/UI/Components")
        let shared = ["MenuBarPinningControls.swift", "ProtectionIndicatorSettingsSection.swift"]
            .map { components.appendingPathComponent($0) }
        let files: [URL]

        switch page {
        case .general:
            files = [sources.appendingPathComponent("Dieuthyno/UI/Settings/GeneralSettingsView.swift")]
        case .utilitiesOverview:
            files = shared
        case .utility(let id):
            let folder = try XCTUnwrap(
                FileManager.default.contentsOfDirectory(at: utilities, includingPropertiesForKeys: nil).first {
                    let name = $0.lastPathComponent
                    let utility = try? String(
                        contentsOf: $0.appendingPathComponent("\(name)Utility.swift"),
                        encoding: .utf8
                    )
                    return utility?.contains("        id: \"\(id)\",") == true
                },
                "No utility has the ID \(id)"
            )
            files = [folder.appendingPathComponent("\(folder.lastPathComponent)SettingsView.swift")] + shared
        case .notch(let tab):
            let name: String
            switch tab {
            case "hud": name = "HUD"
            case "aiUsage": name = "AIUsage"
            default: name = String(tab.prefix(1)).uppercased() + String(tab.dropFirst())
            }
            files = [
                sources.appendingPathComponent(
                    "DieuthynoNotch/components/Settings/Tabs/\(name)SettingsTab.swift"
                )
            ]
        }
        return try files.map { try String(contentsOf: $0, encoding: .utf8) }.joined(separator: "\n")
    }
}

@MainActor
final class SettingsNavigationTests: XCTestCase {
    func testRevealOpensPageAndTargetsSection() throws {
        let navigation = SettingsNavigationState()
        let entry = try XCTUnwrap(
            SettingsSearchIndex.entries.first { $0.title == "Toggle Hidden Icons" }
        )

        navigation.reveal(entry)

        XCTAssertEqual(navigation.selection, .utility("menu-bar-hider"))
        XCTAssertEqual(navigation.revealRequest?.sectionTitle, "Global Shortcut")
    }

    func testShowClearsSearchThatCouldHideThePage() {
        let navigation = SettingsNavigationState()
        navigation.searchText = "bluetooth"

        navigation.show(.utility("speedtest"))

        XCTAssertEqual(navigation.searchText, "")
        XCTAssertEqual(navigation.selection, .utility("speedtest"))
        XCTAssertNil(navigation.revealRequest)
    }

    func testMenuBarHiderShortcutIsEditableFromSharedList() throws {
        let suiteName = "dieuthyno.tests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let utility = MenuBarHiderUtility(defaults: defaults)
        let hotkey = GlobalHotkey(keyCode: 11, modifiers: [.control, .option])

        let shortcut = try XCTUnwrap(utility.settingsShortcuts.first)
        shortcut.shortcut.wrappedValue = hotkey

        XCTAssertEqual(utility.configuration.toggleShortcut, hotkey)
        XCTAssertEqual(utility.settingsShortcuts.first?.shortcut.wrappedValue, hotkey)
    }
}
