//
//  MaccyModels.swift
//  boringNotch
//
//  Models for the Maccy clipboard manager integration.
//

import Foundation

enum MaccyDatabaseSource: String, Equatable, Sendable {
    case appStore
    case direct
    case custom
    case notFound

    var displayName: String {
        switch self {
        case .appStore: return "Mac App Store"
        case .direct: return "Direct / Homebrew"
        case .custom: return "Custom Path"
        case .notFound: return "Not Found"
        }
    }
}

enum MaccyItemKind: String, CaseIterable, Identifiable, Equatable, Sendable {
    case text
    case link
    case image
    case file

    var id: String { rawValue }

    var label: String {
        switch self {
        case .text: return "Text"
        case .link: return "Link"
        case .image: return "Image"
        case .file: return "File"
        }
    }

    var iconName: String {
        switch self {
        case .text: return "doc.text"
        case .link: return "link"
        case .image: return "photo"
        case .file: return "doc"
        }
    }
}

enum MaccyFilter: String, CaseIterable, Identifiable, Equatable, Sendable {
    case all
    case pinned
    case text
    case images
    case links
    case files

    var id: String { rawValue }

    var label: String {
        switch self {
        case .all: return "All"
        case .pinned: return "Pinned"
        case .text: return "Text"
        case .images: return "Images"
        case .links: return "Links"
        case .files: return "Files"
        }
    }

    var iconName: String {
        switch self {
        case .all: return "tray.full"
        case .pinned: return "pin.fill"
        case .text: return "doc.text"
        case .images: return "photo"
        case .links: return "link"
        case .files: return "doc"
        }
    }

    func matches(_ item: MaccyClipboardItem) -> Bool {
        switch self {
        case .all: return true
        case .pinned: return item.isPinned
        case .text: return item.kind == .text
        case .images: return item.kind == .image
        case .links: return item.kind == .link
        case .files: return item.kind == .file
        }
    }
}

struct MaccyContent: Equatable, Sendable {
    let type: String
    let value: Data
}

struct MaccyClipboardItem: Identifiable, Equatable, Sendable {
    let id: Int64
    let title: String
    let applicationBundleID: String?
    let firstCopiedAt: Date
    let lastCopiedAt: Date
    let pin: String?
    let numberOfCopies: Int
    let contents: [MaccyContent]

    let kind: MaccyItemKind
    let plainText: String?
    let urlString: String?
    let fileURLs: [URL]
    let imageData: Data?
    let displayTitle: String
    let searchBlob: String

    var isPinned: Bool {
        guard let pin else { return false }
        return !pin.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    init(
        id: Int64,
        title: String,
        applicationBundleID: String?,
        firstCopiedAt: Date,
        lastCopiedAt: Date,
        pin: String?,
        numberOfCopies: Int,
        contents: [MaccyContent]
    ) {
        self.id = id
        self.title = title
        self.applicationBundleID = applicationBundleID
        self.firstCopiedAt = firstCopiedAt
        self.lastCopiedAt = lastCopiedAt
        self.pin = pin
        self.numberOfCopies = max(1, numberOfCopies)
        self.contents = contents

        let extractedFiles = Self.extractFileURLs(from: contents)
        let extractedImage = Self.extractImageData(from: contents)
        let extractedText = Self.extractPlainText(from: contents, fallbackTitle: title)
        let extractedURL = Self.extractWebURL(from: extractedText)

        self.fileURLs = extractedFiles
        self.imageData = extractedImage
        self.plainText = extractedText
        self.urlString = extractedURL

        if !extractedFiles.isEmpty {
            self.kind = .file
        } else if extractedImage != nil {
            self.kind = .image
        } else if extractedURL != nil {
            self.kind = .link
        } else {
            self.kind = .text
        }

        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanTitle.isEmpty {
            self.displayTitle = cleanTitle
        } else if let firstFile = extractedFiles.first {
            self.displayTitle = extractedFiles.count == 1
                ? firstFile.lastPathComponent
                : "\(firstFile.lastPathComponent) (+\(extractedFiles.count - 1))"
        } else if extractedImage != nil {
            self.displayTitle = "Image"
        } else if let text = extractedText?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
            self.displayTitle = text
        } else {
            self.displayTitle = "Clipboard Item"
        }

        var parts: [String] = [self.displayTitle]
        if let text = extractedText, text != self.displayTitle {
            parts.append(String(text.prefix(1000)))
        }
        if let app = applicationBundleID {
            parts.append(app)
        }
        for url in extractedFiles {
            parts.append(url.lastPathComponent)
            parts.append(url.path)
        }
        self.searchBlob = parts.joined(separator: " ").lowercased()
    }

    var applicationDisplayName: String? {
        guard let bundleID = applicationBundleID, !bundleID.isEmpty else { return nil }
        return bundleID.split(separator: ".").last.map(String.init) ?? bundleID
    }

    var contentSummary: String {
        switch kind {
        case .file:
            if fileURLs.count == 1, let first = fileURLs.first {
                return first.path
            }
            return "\(fileURLs.count) files"
        case .image:
            if let data = imageData {
                return ByteCountFormatter.string(fromByteCount: Int64(data.count), countStyle: .file)
            }
            return "Image"
        case .link:
            if let urlString, let host = URL(string: urlString)?.host, !host.isEmpty {
                return host
            }
            return "Link"
        case .text:
            let chars = (plainText ?? displayTitle).count
            return "\(chars) chars"
        }
    }

    private static let plainTextTypes: Set<String> = [
        "public.utf8-plain-text",
        "public.plain-text",
        "NSStringPboardType",
    ]

    private static let imageTypes: [String] = [
        "public.png",
        "public.jpeg",
        "public.tiff",
        "com.compuserve.gif",
        "public.heic",
        "org.webmproject.webp",
    ]

    private static let fileURLTypes: Set<String> = [
        "public.file-url",
        "NSFilenamesPboardType",
    ]

    private static func extractPlainText(from contents: [MaccyContent], fallbackTitle: String) -> String? {
        for preferred in ["public.utf8-plain-text", "public.plain-text", "NSStringPboardType"] {
            if let item = contents.first(where: { $0.type == preferred }),
               let str = String(data: item.value, encoding: .utf8),
               !str.isEmpty {
                return str
            }
        }
        if let anyText = contents.first(where: { plainTextTypes.contains($0.type) }),
           let str = String(data: anyText.value, encoding: .utf8),
           !str.isEmpty {
            return str
        }
        let trimmed = fallbackTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : fallbackTitle
    }

    private static func extractImageData(from contents: [MaccyContent]) -> Data? {
        for imageType in imageTypes {
            if let match = contents.first(where: { $0.type == imageType }), !match.value.isEmpty {
                return match.value
            }
        }
        return nil
    }

    private static func extractFileURLs(from contents: [MaccyContent]) -> [URL] {
        var urls: [URL] = []
        for content in contents where fileURLTypes.contains(content.type) {
            if content.type == "public.file-url",
               let raw = String(data: content.value, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
               let url = URL(string: raw),
               url.isFileURL {
                urls.append(url)
            } else if content.type == "NSFilenamesPboardType",
                      let paths = try? PropertyListSerialization.propertyList(from: content.value, format: nil) as? [String] {
                urls.append(contentsOf: paths.map { URL(fileURLWithPath: $0) })
            }
        }
        return urls
    }

    private static func extractWebURL(from text: String?) -> String? {
        guard let raw = text?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty,
              !raw.contains("\n"),
              raw.count <= 2048 else {
            return nil
        }
        guard let url = URL(string: raw),
              let scheme = url.scheme?.lowercased(),
              (scheme == "http" || scheme == "https"),
              let host = url.host,
              !host.isEmpty else {
            return nil
        }
        return raw
    }
}

enum MaccyDatabaseError: LocalizedError, Equatable, Sendable {
    case notFound
    case permissionDenied(path: String)
    case openFailed(path: String, code: Int32, message: String)
    case queryFailed(message: String)

    var errorDescription: String? {
        switch self {
        case .notFound:
            return "Maccy database not found. Make sure Maccy is installed and has copied at least one item."
        case .permissionDenied(let path):
            return "Permission denied reading Maccy database at \(path). Grant Full Disk Access or select the database folder."
        case .openFailed(_, let code, let message):
            return "Could not open Maccy database (SQLite \(code)): \(message)"
        case .queryFailed(let message):
            return "Could not read Maccy history: \(message)"
        }
    }
}
