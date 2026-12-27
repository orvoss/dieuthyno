import AppKit
import CoreGraphics
import Foundation
import DieuthynoCore
import QuickLookThumbnailing
import UniformTypeIdentifiers

/// Manages disk staging for transient drops, local-file inspection, thumbnails,
/// and strict temporary-file-only cleanup for File Shelf.
@MainActor
final class FileShelfStagingManager {
    let stagingDirectoryURL: URL

    private let fileManager: FileManager
    private let promiseOperationQueue: OperationQueue
    private var thumbnailCache: [String: NSImage] = [:]
    private var thumbnailCacheOrder: [String] = []
    private static let maxCachedThumbnails = 128

    init(
        stagingDirectoryURL: URL = FileShelfStore.defaultStagingDirectoryURL(),
        fileManager: FileManager = .default
    ) {
        self.stagingDirectoryURL = stagingDirectoryURL
        self.fileManager = fileManager

        let queue = OperationQueue()
        queue.name = "dieuthyno.fileShelf.filePromises"
        queue.qualityOfService = .userInitiated
        self.promiseOperationQueue = queue
    }

    // MARK: - Local File References (Never Duplicated)

    /// Creates a lightweight reference `ShelfItem` pointing directly at an existing local file or folder.
    /// Never copies the file. Only pass `isManagedTemporaryFile` for files inside the staging folder.
    func makeLocalShelfItem(
        for url: URL,
        autoExpireMinutes: Int,
        isManagedTemporaryFile: Bool = false,
        now: Date = Date()
    ) -> ShelfItem? {
        guard url.isFileURL else { return nil }
        let standardized = url.standardizedFileURL
        guard fileManager.fileExists(atPath: standardized.path) else { return nil }

        let values = try? standardized.resourceValues(
            forKeys: [.isDirectoryKey, .fileSizeKey, .localizedNameKey, .contentTypeKey]
        )
        let isDirectory = values?.isDirectory ?? false
        let kind: ShelfItemKind
        if isDirectory {
            kind = .folder
        } else if let contentType = values?.contentType, contentType.conforms(to: .image) {
            kind = .image
        } else {
            kind = .file
        }

        let byteSize: Int64? = isDirectory ? nil : values?.fileSize.map(Int64.init)
        let displayName = values?.localizedName ?? standardized.lastPathComponent

        return ShelfItem(
            fileURL: standardized,
            displayName: displayName,
            kind: kind,
            isManagedTemporaryFile: isManagedTemporaryFile,
            addedAt: now,
            expiresAt: ShelfItem.expirationDate(addedAt: now, autoExpireMinutes: autoExpireMinutes),
            byteSize: byteSize
        )
    }

    /// Builds local reference items for files synced in from the shared shelf, skipping URLs whose standardized
    /// path is in `excludingPaths` (already staged) and files that no longer exist.
    func makeLocalShelfItems(
        for urls: [URL],
        excludingPaths: Set<String>,
        autoExpireMinutes: Int,
        now: Date = Date()
    ) -> [ShelfItem] {
        var seen = excludingPaths
        return urls.compactMap { url in
            guard seen.insert(url.standardizedFileURL.path).inserted else { return nil }
            return makeLocalShelfItem(for: url, autoExpireMinutes: autoExpireMinutes, now: now)
        }
    }

    // MARK: - Transient Drops (Materialized in Managed Staging Directory)

    /// Writes dragged raw image data (PNG or TIFF) into the managed staging folder.
    func materializeImageData(
        _ data: Data,
        fileExtension: String,
        suggestedName: String? = nil,
        autoExpireMinutes: Int,
        now: Date = Date()
    ) -> ShelfItem? {
        guard !data.isEmpty, ensureStagingDirectoryExists() else { return nil }

        let cleanExtension = fileExtension.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let ext = cleanExtension.isEmpty ? "png" : cleanExtension
        let baseName = Self.sanitizedFilenameBase(suggestedName ?? "Dropped Image")
        let destination = uniqueStagingURL(baseName: baseName, pathExtension: ext)

        do {
            try data.write(to: destination, options: .atomic)
            return ShelfItem(
                fileURL: destination,
                displayName: destination.lastPathComponent,
                kind: .image,
                isManagedTemporaryFile: true,
                addedAt: now,
                expiresAt: ShelfItem.expirationDate(addedAt: now, autoExpireMinutes: autoExpireMinutes),
                byteSize: Int64(data.count)
            )
        } catch {
            return nil
        }
    }

    /// Writes a dragged web URL as a native macOS `.webloc` file in the managed staging folder.
    func materializeWebURL(
        _ webURL: URL,
        title: String? = nil,
        autoExpireMinutes: Int,
        now: Date = Date()
    ) -> ShelfItem? {
        guard let scheme = webURL.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              ensureStagingDirectoryExists()
        else { return nil }

        let rawTitle = (title?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 }
            ?? webURL.host
            ?? "Web Link"
        let baseName = Self.sanitizedFilenameBase(rawTitle)
        let destination = uniqueStagingURL(baseName: baseName, pathExtension: "webloc")

        let plist: [String: Any] = ["URL": webURL.absoluteString]
        do {
            let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            try data.write(to: destination, options: .atomic)
            return ShelfItem(
                fileURL: destination,
                displayName: rawTitle,
                kind: .url,
                isManagedTemporaryFile: true,
                addedAt: now,
                expiresAt: ShelfItem.expirationDate(addedAt: now, autoExpireMinutes: autoExpireMinutes),
                byteSize: Int64(data.count),
                sourceDescription: webURL.absoluteString
            )
        } catch {
            return nil
        }
    }

    /// Writes a dragged plain-text snippet as a UTF-8 `.txt` file in the managed staging folder.
    func materializeTextSnippet(
        _ text: String,
        autoExpireMinutes: Int,
        now: Date = Date()
    ) -> ShelfItem? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, ensureStagingDirectoryExists() else { return nil }

        let firstLine = trimmed
            .components(separatedBy: .newlines)
            .first { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            ?? "Text Snippet"
        let snippetTitle = String(firstLine.prefix(40)).trimmingCharacters(in: .whitespacesAndNewlines)
        let baseName = Self.sanitizedFilenameBase(snippetTitle.isEmpty ? "Text Snippet" : snippetTitle)
        let destination = uniqueStagingURL(baseName: baseName, pathExtension: "txt")

        guard let data = text.data(using: .utf8) else { return nil }
        do {
            try data.write(to: destination, options: .atomic)
            let preview = String(trimmed.prefix(120))
            return ShelfItem(
                fileURL: destination,
                displayName: "\(snippetTitle.isEmpty ? "Text Snippet" : snippetTitle).txt",
                kind: .textSnippet,
                isManagedTemporaryFile: true,
                addedAt: now,
                expiresAt: ShelfItem.expirationDate(addedAt: now, autoExpireMinutes: autoExpireMinutes),
                byteSize: Int64(data.count),
                sourceDescription: preview
            )
        } catch {
            return nil
        }
    }

    /// Materializes promised files asynchronously into a unique subfolder inside the managed staging folder.
    /// Invokes `onItemMaterialized` on the MainActor for each materialized file.
    func receivePromisedFiles(
        from receiver: NSFilePromiseReceiver,
        autoExpireMinutes: Int,
        onItemMaterialized: @escaping @MainActor (ShelfItem) -> Void
    ) {
        guard ensureStagingDirectoryExists() else { return }

        let batchDirectory = stagingDirectoryURL.appendingPathComponent(
            "promise-\(UUID().uuidString.prefix(8))",
            isDirectory: true
        )
        do {
            try fileManager.createDirectory(at: batchDirectory, withIntermediateDirectories: true)
        } catch {
            return
        }

        receiver.receivePromisedFiles(
            atDestination: batchDirectory,
            options: [:],
            operationQueue: promiseOperationQueue
        ) { fileURL, error in
            guard error == nil else { return }
            let standardized = fileURL.standardizedFileURL
            Task { @MainActor in
                let now = Date()
                let values = try? standardized.resourceValues(
                    forKeys: [.isDirectoryKey, .fileSizeKey, .localizedNameKey, .contentTypeKey]
                )
                let isDirectory = values?.isDirectory ?? false
                let kind: ShelfItemKind
                if isDirectory {
                    kind = .folder
                } else if let contentType = values?.contentType, contentType.conforms(to: .image) {
                    kind = .image
                } else {
                    kind = .file
                }
                let byteSize: Int64? = isDirectory ? nil : values?.fileSize.map(Int64.init)
                let item = ShelfItem(
                    fileURL: standardized,
                    displayName: values?.localizedName ?? standardized.lastPathComponent,
                    kind: kind,
                    isManagedTemporaryFile: true,
                    addedAt: now,
                    expiresAt: ShelfItem.expirationDate(addedAt: now, autoExpireMinutes: autoExpireMinutes),
                    byteSize: byteSize
                )
                onItemMaterialized(item)
            }
        }
    }

    /// Materializes a batch of promised files for a Quick Send drop and invokes `onBatchComplete`
    /// on the MainActor with all successfully materialized file URLs inside the managed staging folder.
    func receivePromisedFilesBatch(
        from receivers: [NSFilePromiseReceiver],
        onBatchComplete: @escaping @MainActor ([URL]) -> Void
    ) {
        guard !receivers.isEmpty, ensureStagingDirectoryExists() else {
            onBatchComplete([])
            return
        }

        let batchDirectory = stagingDirectoryURL.appendingPathComponent(
            "promise-\(UUID().uuidString.prefix(8))",
            isDirectory: true
        )
        do {
            try fileManager.createDirectory(at: batchDirectory, withIntermediateDirectories: true)
        } catch {
            onBatchComplete([])
            return
        }

        // `fileNames` is only filled in once `receivePromisedFiles` has been called, so the expected
        // count grows as the receivers are started.
        final class BatchCollector: @unchecked Sendable {
            let lock = NSLock()
            var expected = 0
            var received = 0
            var allStarted = false
            var urls: [URL] = []
            var didComplete = false

            /// Call with `lock` held. Returns the URLs the first time the batch is complete.
            func takeCompletedURLs() -> [URL]? {
                guard allStarted, received >= expected, !didComplete else { return nil }
                didComplete = true
                return urls
            }
        }
        let collector = BatchCollector()

        for receiver in receivers {
            receiver.receivePromisedFiles(
                atDestination: batchDirectory,
                options: [:],
                operationQueue: promiseOperationQueue
            ) { fileURL, error in
                collector.lock.lock()
                if error == nil {
                    collector.urls.append(fileURL.standardizedFileURL)
                }
                collector.received += 1
                let completedURLs = collector.takeCompletedURLs()
                collector.lock.unlock()

                if let completedURLs {
                    Task { @MainActor in
                        onBatchComplete(completedURLs)
                    }
                }
            }
            collector.lock.lock()
            collector.expected += max(1, receiver.fileNames.count)
            collector.lock.unlock()
        }

        collector.lock.lock()
        collector.allStarted = true
        let completedURLs = collector.takeCompletedURLs()
        collector.lock.unlock()
        if let completedURLs {
            Task { @MainActor in
                onBatchComplete(completedURLs)
            }
        }
    }

    // MARK: - Strict Managed-Temp-Only Cleanup

    /// Deletes ONLY files physically located inside `stagingDirectoryURL`.
    /// Original user files outside the staging directory are strictly ignored.
    func deleteManagedTemporaryFiles(_ urls: [URL]) {
        for url in urls {
            guard FileShelfStore.isURLInsideManagedStagingDirectory(url, stagingDirectory: stagingDirectoryURL) else {
                continue
            }
            let standardized = url.standardizedFileURL
            try? fileManager.removeItem(at: standardized)
            invalidateThumbnail(forPath: standardized.path)

            // Clean up empty per-promise parent subfolders inside the staging directory.
            let parent = standardized.deletingLastPathComponent()
            if FileShelfStore.isURLInsideManagedStagingDirectory(parent, stagingDirectory: stagingDirectoryURL),
               parent.lastPathComponent.hasPrefix("promise-"),
               let remaining = try? fileManager.contentsOfDirectory(atPath: parent.path),
               remaining.isEmpty
            {
                try? fileManager.removeItem(at: parent)
            }
        }
    }

    /// Items for every file in the staging folder that isn't in `excludingPaths`. Used to put files back on the
    /// shelf when the saved item list is unreadable.
    func recoverStagedItems(excludingPaths: Set<String>, autoExpireMinutes: Int) -> [ShelfItem] {
        func visibleContents(of directory: URL) -> [URL] {
            ((try? fileManager.contentsOfDirectory(atPath: directory.path)) ?? [])
                .filter { !$0.hasPrefix(".") }
                .sorted()
                .map { directory.appendingPathComponent($0) }
        }
        return visibleContents(of: stagingDirectoryURL)
            .flatMap { $0.lastPathComponent.hasPrefix("promise-") ? visibleContents(of: $0) : [$0] }
            .filter { !excludingPaths.contains($0.standardizedFileURL.path) }
            .compactMap {
                makeLocalShelfItem(for: $0, autoExpireMinutes: autoExpireMinutes, isManagedTemporaryFile: true)
            }
    }

    /// Removes orphaned files left behind inside `stagingDirectoryURL` that are no longer referenced
    /// by any staged `ShelfItem`.
    func cleanOrphanedStagingFiles(keeping activeURLs: Set<URL>) {
        guard fileManager.fileExists(atPath: stagingDirectoryURL.path) else { return }
        let activePaths = Set(activeURLs.map { $0.resolvingSymlinksInPath().standardizedFileURL.path })

        guard let topLevel = try? fileManager.contentsOfDirectory(
            at: stagingDirectoryURL,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: []
        ) else { return }

        for entry in topLevel {
            guard FileShelfStore.isURLInsideManagedStagingDirectory(entry, stagingDirectory: stagingDirectoryURL) else {
                continue
            }
            let entryPath = entry.resolvingSymlinksInPath().standardizedFileURL.path
            let isDirectory = (try? entry.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false

            if isDirectory && entry.lastPathComponent.hasPrefix("promise-") {
                let prefix = entryPath.hasSuffix("/") ? entryPath : entryPath + "/"
                let hasActiveDescendant = activePaths.contains { $0.hasPrefix(prefix) }
                if !hasActiveDescendant {
                    try? fileManager.removeItem(at: entry)
                }
            } else if !activePaths.contains(entryPath) {
                try? fileManager.removeItem(at: entry)
            }
        }
    }

    // MARK: - Thumbnails

    /// Returns a crisp Quick Look thumbnail for `item`, falling back to `NSWorkspace.shared.icon(forFile:)`.
    func thumbnail(for item: ShelfItem, size: CGSize, scale: CGFloat) async -> NSImage {
        let key = "\(item.normalizedFilePath)|\(Int(size.width))x\(Int(size.height))"
        if let cached = thumbnailCache[key] {
            return cached
        }

        let fallbackIcon = NSWorkspace.shared.icon(forFile: item.fileURL.path)
        fallbackIcon.size = size

        guard item.kind != .folder, fileManager.fileExists(atPath: item.fileURL.path) else {
            cacheThumbnail(fallbackIcon, forKey: key)
            return fallbackIcon
        }

        let request = QLThumbnailGenerator.Request(
            fileAt: item.fileURL,
            size: size,
            scale: max(1, scale),
            representationTypes: .thumbnail
        )

        let cgImage: CGImage? = await withCheckedContinuation { continuation in
            QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { representation, _ in
                continuation.resume(returning: representation?.cgImage)
            }
        }

        let image: NSImage
        if let cgImage {
            image = NSImage(cgImage: cgImage, size: size)
        } else {
            image = fallbackIcon
        }

        cacheThumbnail(image, forKey: key)
        return image
    }

    func fallbackIcon(for item: ShelfItem, size: CGSize) -> NSImage {
        let icon = NSWorkspace.shared.icon(forFile: item.fileURL.path)
        icon.size = size
        return icon
    }

    // MARK: - Private

    private func ensureStagingDirectoryExists() -> Bool {
        if fileManager.fileExists(atPath: stagingDirectoryURL.path) {
            return true
        }
        do {
            try FileShelfStore.createStagingDirectoryIfNeeded(at: stagingDirectoryURL, fileManager: fileManager)
            return true
        } catch {
            return false
        }
    }

    private func uniqueStagingURL(baseName: String, pathExtension: String) -> URL {
        let suffix = String(UUID().uuidString.prefix(6)).lowercased()
        let filename = "\(baseName)-\(suffix).\(pathExtension)"
        return stagingDirectoryURL.appendingPathComponent(filename, isDirectory: false)
    }

    private func cacheThumbnail(_ image: NSImage, forKey key: String) {
        if thumbnailCache[key] == nil {
            thumbnailCacheOrder.append(key)
        }
        thumbnailCache[key] = image
        while thumbnailCacheOrder.count > Self.maxCachedThumbnails {
            let evicted = thumbnailCacheOrder.removeFirst()
            thumbnailCache.removeValue(forKey: evicted)
        }
    }

    private func invalidateThumbnail(forPath path: String) {
        let prefix = path + "|"
        thumbnailCacheOrder.removeAll { key in
            if key.hasPrefix(prefix) {
                thumbnailCache.removeValue(forKey: key)
                return true
            }
            return false
        }
    }

    private static func sanitizedFilenameBase(_ raw: String) -> String {
        let forbidden = CharacterSet(charactersIn: "/:\\?%*|\"<>")
        let replaced = raw
            .components(separatedBy: forbidden)
            .joined(separator: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let collapsed = replaced
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        let clipped = String(collapsed.prefix(48)).trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        return clipped.isEmpty ? "Staged Item" : clipped
    }
}
