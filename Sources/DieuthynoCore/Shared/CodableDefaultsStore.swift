import Foundation
import OSLog

/// Generic `UserDefaults` persistence wrapper for `Codable` configurations.
/// Logs decode/encode failures via `OSLog.Logger` instead of silently wiping user settings.
public struct CodableDefaultsStore<Value: Codable & Sendable>: Sendable {
    public let key: String
    private let defaultsProvider: @Sendable () -> UserDefaults
    private let category: String

    public init(
        key: String,
        defaults: UserDefaults = .standard,
        category: String = "Persistence"
    ) {
        self.key = key
        // `UserDefaults` is thread-safe per Apple documentation.
        nonisolated(unsafe) let captured = defaults
        self.defaultsProvider = { captured }
        self.category = category
    }

    /// Loads and decodes `Value`, returning `defaultValue` when no data is stored or decoding fails.
    /// Decode errors are logged rather than silently discarded.
    public func load(default defaultValue: @autoclosure () -> Value) -> Value {
        let defaults = defaultsProvider()
        guard let data = defaults.data(forKey: key) else {
            return defaultValue()
        }
        do {
            return try JSONDecoder().decode(Value.self, from: data)
        } catch {
            let logger = DieuthynoLog.category(category)
            logger.error("Failed to decode UserDefaults key '\(self.key, privacy: .public)': \(error.localizedDescription, privacy: .public)")
            return defaultValue()
        }
    }

    /// Encodes and persists `value`, logging any encoding error without crashing.
    @discardableResult
    public func save(_ value: Value) -> Bool {
        do {
            let data = try JSONEncoder().encode(value)
            defaultsProvider().set(data, forKey: key)
            return true
        } catch {
            let logger = DieuthynoLog.category(category)
            logger.error("Failed to encode UserDefaults key '\(self.key, privacy: .public)': \(error.localizedDescription, privacy: .public)")
            return false
        }
    }

    public func remove() {
        defaultsProvider().removeObject(forKey: key)
    }
}
