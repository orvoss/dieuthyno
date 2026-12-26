import Foundation

/// Logical category of an item staged on the File Shelf.
public enum ShelfItemKind: String, Codable, CaseIterable, Equatable, Hashable, Sendable {
    case file
    case folder
    case image
    case url
    case textSnippet

    public var symbolName: String {
        switch self {
        case .file: return "doc.fill"
        case .folder: return "folder.fill"
        case .image: return "photo.fill"
        case .url: return "link"
        case .textSnippet: return "text.alignleft"
        }
    }

    public var displayName: String {
        switch self {
        case .file: return "File"
        case .folder: return "Folder"
        case .image: return "Image"
        case .url: return "Web Link"
        case .textSnippet: return "Text Snippet"
        }
    }
}

/// A single item staged on the File Shelf.
///
/// Local files and folders are stored as lightweight URL references (`isManagedTemporaryFile == false`)
/// and are never duplicated or deleted by dieuthyno. Materialized drops (promised files, pasted/dragged
/// raw image data, web URLs, and text snippets) live inside the managed temporary staging folder
/// (`isManagedTemporaryFile == true`) and are automatically deleted when removed, expired, or cleared.
public struct ShelfItem: Codable, Identifiable, Equatable, Hashable, Sendable {
    public let id: UUID
    public let fileURL: URL
    public var displayName: String
    public let kind: ShelfItemKind
    public let isManagedTemporaryFile: Bool
    public let addedAt: Date
    public var expiresAt: Date?
    public var groupID: UUID?
    public let byteSize: Int64?
    public let sourceDescription: String?

    public init(
        id: UUID = UUID(),
        fileURL: URL,
        displayName: String? = nil,
        kind: ShelfItemKind = .file,
        isManagedTemporaryFile: Bool = false,
        addedAt: Date = Date(),
        expiresAt: Date? = nil,
        groupID: UUID? = nil,
        byteSize: Int64? = nil,
        sourceDescription: String? = nil
    ) {
        self.id = id
        self.fileURL = fileURL
        let trimmed = displayName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        self.displayName = trimmed.isEmpty ? fileURL.lastPathComponent : trimmed
        self.kind = kind
        self.isManagedTemporaryFile = isManagedTemporaryFile
        self.addedAt = addedAt
        self.expiresAt = expiresAt
        self.groupID = groupID
        self.byteSize = byteSize
        self.sourceDescription = sourceDescription
    }

    /// Standardized file path key used for deduplication.
    public var normalizedFilePath: String {
        fileURL.standardizedFileURL.path
    }

    public var isDirectory: Bool {
        kind == .folder
    }

    public var fileExtension: String {
        fileURL.pathExtension.lowercased()
    }

    public func isExpired(at now: Date) -> Bool {
        guard let expiresAt else { return false }
        return now >= expiresAt
    }

    public static func expirationDate(addedAt: Date, autoExpireMinutes: Int) -> Date? {
        guard autoExpireMinutes > 0 else { return nil }
        return addedAt.addingTimeInterval(TimeInterval(autoExpireMinutes) * 60)
    }

    public var formattedByteSize: String? {
        guard let byteSize, byteSize >= 0 else { return nil }
        return Self.formatByteCount(byteSize)
    }

    public static func formatByteCount(_ bytes: Int64) -> String {
        let clamped = max(0, bytes)
        let units = ["B", "KB", "MB", "GB", "TB"]
        var value = Double(clamped)
        var unitIndex = 0
        // 999.5 and up would round to "1000", so move to the next unit instead.
        while value >= 999.5 && unitIndex < units.count - 1 {
            value /= 1000
            unitIndex += 1
        }
        if unitIndex == 0 {
            return "\(clamped) B"
        }
        if value >= 100 {
            return String(format: "%.0f %@", value, units[unitIndex])
        }
        return String(format: "%.1f %@", value, units[unitIndex])
    }
}

/// A grouped collection of two or more staged items sharing a `groupID`.
public struct ShelfStack: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let items: [ShelfItem]

    public init(id: UUID, items: [ShelfItem]) {
        self.id = id
        self.items = items
    }

    public var count: Int {
        items.count
    }

    public var title: String {
        guard let first = items.first else { return "Empty Stack" }
        if items.count == 1 {
            return first.displayName
        }
        return "\(first.displayName) +\(items.count - 1)"
    }

    public var subtitle: String {
        let countText = "\(items.count) items"
        if totalByteSize > 0 {
            return "\(countText) · \(ShelfItem.formatByteCount(totalByteSize))"
        }
        return countText
    }

    public var totalByteSize: Int64 {
        items.reduce(0) { $0 + ($1.byteSize ?? 0) }
    }

    public var addedAt: Date {
        items.map(\.addedAt).max() ?? Date.distantPast
    }
}

/// Ordered presentation unit in the File Shelf: either an individual item or a grouped stack.
public enum ShelfDisplayEntry: Identifiable, Equatable, Sendable {
    case single(ShelfItem)
    case stack(ShelfStack)

    public var id: UUID {
        switch self {
        case .single(let item):
            return item.id
        case .stack(let stack):
            return stack.id
        }
    }

    public var items: [ShelfItem] {
        switch self {
        case .single(let item):
            return [item]
        case .stack(let stack):
            return stack.items
        }
    }

    public var isStack: Bool {
        if case .stack = self { return true }
        return false
    }
}

/// Result of removing, expiring, or clearing items from `FileShelfStore`.
///
/// `managedTemporaryURLsToDelete` strictly includes ONLY URLs whose `ShelfItem` had
/// `isManagedTemporaryFile == true`. Original user files are never included.
public struct ShelfCleanupPlan: Equatable, Sendable {
    public static let empty = ShelfCleanupPlan(removedItems: [])

    public let removedItems: [ShelfItem]
    public let managedTemporaryURLsToDelete: [URL]

    public init(removedItems: [ShelfItem]) {
        self.removedItems = removedItems
        self.managedTemporaryURLsToDelete = removedItems
            .filter { $0.isManagedTemporaryFile }
            .map(\.fileURL)
    }

    public var isEmpty: Bool {
        removedItems.isEmpty
    }
}
