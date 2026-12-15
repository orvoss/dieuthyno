import XCTest
@testable import DieuthynoCore

final class CodableDefaultsStoreTests: XCTestCase {
    private struct Sample: Codable, Equatable, Sendable {
        var name: String
        var count: Int
        var enabled: Bool
    }

    private static let fallback = Sample(name: "fallback", count: -1, enabled: false)
    private static let key = "sample.config"

    private func makeDefaults() throws -> (defaults: UserDefaults, suiteName: String) {
        let suiteName = "com.orvoss.dieuthyno.test.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        return (defaults, suiteName)
    }

    func testSaveAndLoadRoundTrip() throws {
        let (defaults, suiteName) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = CodableDefaultsStore<Sample>(key: Self.key, defaults: defaults)
        let value = Sample(name: "dieuthyno", count: 42, enabled: true)

        XCTAssertTrue(store.save(value))
        XCTAssertEqual(store.load(default: Self.fallback), value)
    }

    func testSavedValueIsVisibleToSecondStoreWithSameKeyAndDefaults() throws {
        let (defaults, suiteName) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let value = Sample(name: "shared", count: 7, enabled: true)
        CodableDefaultsStore<Sample>(key: Self.key, defaults: defaults).save(value)

        let other = CodableDefaultsStore<Sample>(key: Self.key, defaults: defaults)
        XCTAssertEqual(other.load(default: Self.fallback), value)
    }

    func testKeyIsExposed() throws {
        let (defaults, suiteName) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = CodableDefaultsStore<Sample>(key: "custom.key", defaults: defaults)
        XCTAssertEqual(store.key, "custom.key")
    }

    func testSaveWritesJSONDataUnderKey() throws {
        let (defaults, suiteName) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = CodableDefaultsStore<Sample>(key: Self.key, defaults: defaults)
        let value = Sample(name: "json", count: 1, enabled: true)
        store.save(value)

        let data = try XCTUnwrap(defaults.data(forKey: Self.key))
        XCTAssertEqual(try JSONDecoder().decode(Sample.self, from: data), value)
    }

    func testSaveOverwritesPreviousValue() throws {
        let (defaults, suiteName) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = CodableDefaultsStore<Sample>(key: Self.key, defaults: defaults)
        store.save(Sample(name: "first", count: 1, enabled: false))
        let second = Sample(name: "second", count: 2, enabled: true)
        store.save(second)

        XCTAssertEqual(store.load(default: Self.fallback), second)
    }

    func testMissingKeyReturnsDefault() throws {
        let (defaults, suiteName) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = CodableDefaultsStore<Sample>(key: Self.key, defaults: defaults)
        XCTAssertEqual(store.load(default: Self.fallback), Self.fallback)
    }

    func testDefaultAutoclosureIsOnlyEvaluatedWhenNeeded() throws {
        let (defaults, suiteName) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = CodableDefaultsStore<Sample>(key: Self.key, defaults: defaults)
        var evaluations = 0
        func makeDefault() -> Sample {
            evaluations += 1
            return Self.fallback
        }

        store.save(Sample(name: "stored", count: 5, enabled: true))
        _ = store.load(default: makeDefault())
        XCTAssertEqual(evaluations, 0, "A successfully decoded value must not evaluate the default")

        store.remove()
        _ = store.load(default: makeDefault())
        XCTAssertEqual(evaluations, 1)
    }

    func testCorruptJSONFallsBackToDefaultWithoutCrashing() throws {
        let (defaults, suiteName) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        defaults.set(Data("{ this is not json".utf8), forKey: Self.key)
        let store = CodableDefaultsStore<Sample>(key: Self.key, defaults: defaults)

        XCTAssertEqual(store.load(default: Self.fallback), Self.fallback)
    }

    func testValidJSONOfWrongShapeFallsBackToDefault() throws {
        let (defaults, suiteName) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        defaults.set(Data(#"{"name": 5, "count": "oops"}"#.utf8), forKey: Self.key)
        let store = CodableDefaultsStore<Sample>(key: Self.key, defaults: defaults)

        XCTAssertEqual(store.load(default: Self.fallback), Self.fallback)
    }

    func testEmptyDataFallsBackToDefault() throws {
        let (defaults, suiteName) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        defaults.set(Data(), forKey: Self.key)
        let store = CodableDefaultsStore<Sample>(key: Self.key, defaults: defaults)

        XCTAssertEqual(store.load(default: Self.fallback), Self.fallback)
    }

    func testCorruptDataDoesNotPreventSubsequentSave() throws {
        let (defaults, suiteName) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        defaults.set(Data("garbage".utf8), forKey: Self.key)
        let store = CodableDefaultsStore<Sample>(key: Self.key, defaults: defaults)
        XCTAssertEqual(store.load(default: Self.fallback), Self.fallback)

        let value = Sample(name: "recovered", count: 9, enabled: true)
        XCTAssertTrue(store.save(value))
        XCTAssertEqual(store.load(default: Self.fallback), value)
    }

    func testRemoveClearsStoredValue() throws {
        let (defaults, suiteName) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = CodableDefaultsStore<Sample>(key: Self.key, defaults: defaults)
        store.save(Sample(name: "temp", count: 3, enabled: true))
        XCTAssertNotNil(defaults.data(forKey: Self.key))

        store.remove()

        XCTAssertNil(defaults.data(forKey: Self.key))
        XCTAssertEqual(store.load(default: Self.fallback), Self.fallback)
    }

    func testRemoveOnMissingKeyIsNoOp() throws {
        let (defaults, suiteName) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = CodableDefaultsStore<Sample>(key: Self.key, defaults: defaults)
        store.remove()
        XCTAssertEqual(store.load(default: Self.fallback), Self.fallback)
    }

    func testRemoveOnlyAffectsOwnKey() throws {
        let (defaults, suiteName) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let storeA = CodableDefaultsStore<Sample>(key: "a", defaults: defaults)
        let storeB = CodableDefaultsStore<Sample>(key: "b", defaults: defaults)
        let valueA = Sample(name: "a", count: 1, enabled: true)
        let valueB = Sample(name: "b", count: 2, enabled: false)
        storeA.save(valueA)
        storeB.save(valueB)

        storeA.remove()

        XCTAssertEqual(storeA.load(default: Self.fallback), Self.fallback)
        XCTAssertEqual(storeB.load(default: Self.fallback), valueB)
    }

    func testStoresWithDifferentSuitesAreIsolated() throws {
        let first = try makeDefaults()
        let second = try makeDefaults()
        defer {
            first.defaults.removePersistentDomain(forName: first.suiteName)
            second.defaults.removePersistentDomain(forName: second.suiteName)
        }

        let value = Sample(name: "only-first", count: 1, enabled: true)
        CodableDefaultsStore<Sample>(key: Self.key, defaults: first.defaults).save(value)

        let secondStore = CodableDefaultsStore<Sample>(key: Self.key, defaults: second.defaults)
        XCTAssertEqual(secondStore.load(default: Self.fallback), Self.fallback)
    }

    func testRoundTripsCollectionsAndPrimitives() throws {
        let (defaults, suiteName) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let listStore = CodableDefaultsStore<[String]>(key: "list", defaults: defaults)
        XCTAssertTrue(listStore.save(["a", "b", "c"]))
        XCTAssertEqual(listStore.load(default: []), ["a", "b", "c"])

        let dictStore = CodableDefaultsStore<[String: Int]>(key: "dict", defaults: defaults)
        XCTAssertTrue(dictStore.save(["x": 1, "y": 2]))
        XCTAssertEqual(dictStore.load(default: [:]), ["x": 1, "y": 2])

        let emptyListStore = CodableDefaultsStore<[String]>(key: "empty", defaults: defaults)
        XCTAssertTrue(emptyListStore.save([]))
        XCTAssertEqual(emptyListStore.load(default: ["not-used"]), [])
    }

    func testCustomCategoryDoesNotAffectBehaviour() throws {
        let (defaults, suiteName) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = CodableDefaultsStore<Sample>(key: Self.key, defaults: defaults, category: "CustomCategory")
        defaults.set(Data("nope".utf8), forKey: Self.key)
        XCTAssertEqual(store.load(default: Self.fallback), Self.fallback)

        let value = Sample(name: "category", count: 4, enabled: true)
        XCTAssertTrue(store.save(value))
        XCTAssertEqual(store.load(default: Self.fallback), value)
    }
}
