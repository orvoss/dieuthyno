import Foundation
import OSLog

/// Centralized `OSLog.Logger` factory for all dieuthyno targets (`DieuthynoCore`, `DieuthynoNotch`, `Dieuthyno`).
/// Standardizes structured logging under `com.orvoss.dieuthyno` so issues are diagnosable via Console.app.
public enum DieuthynoLog {
    public static let subsystem = "com.orvoss.dieuthyno"

    public static let app = Logger(subsystem: subsystem, category: "App")
    public static let bridge = Logger(subsystem: subsystem, category: "Bridge")
    public static let eventTap = Logger(subsystem: subsystem, category: "EventTap")
    public static let notch = Logger(subsystem: subsystem, category: "Notch")
    public static let persistence = Logger(subsystem: subsystem, category: "Persistence")
    public static let permissions = Logger(subsystem: subsystem, category: "Permissions")
    public static let power = Logger(subsystem: subsystem, category: "Power")
    public static let shelf = Logger(subsystem: subsystem, category: "Shelf")
    public static let shortcuts = Logger(subsystem: subsystem, category: "Shortcuts")
    public static let updater = Logger(subsystem: subsystem, category: "Updater")

    public static func category(_ name: String) -> Logger {
        Logger(subsystem: subsystem, category: name)
    }
}
