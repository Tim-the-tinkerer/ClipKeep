import AppKit
import Foundation

enum ClipboardContentKind: String, Codable, CaseIterable, Identifiable {
    case text
    case richText
    case image
    case files
    case unknown

    var id: String { rawValue }

    var systemImage: String {
        switch self {
        case .text: return "doc.plaintext"
        case .richText: return "doc.richtext"
        case .image: return "photo"
        case .files: return "doc.on.doc"
        case .unknown: return "questionmark.square"
        }
    }

    var label: String {
        switch self {
        case .text: return "Text"
        case .richText: return "Rich Text (plain)"
        case .image: return "Image"
        case .files: return "Files"
        case .unknown: return "Other"
        }
    }
}

struct ClipboardItem: Identifiable, Equatable, Hashable {
    let id: UUID
    let createdAt: Date
    var isPinned: Bool
    let kind: ClipboardContentKind
    /// Plain preview for list UI and search.
    let preview: String
    /// Source app bundle identifier when known.
    let sourceBundleID: String?
    /// Source app display name when known.
    let sourceAppName: String?
    /// UTF-8 text payload (plain or RTF decoded to plain for storage simplicity).
    let text: String?
    /// Relative filename under Application Support/ClipKeep/Payloads/ (e.g. `<uuid>.png`).
    var imagePayloadName: String?
    /// In-memory / legacy inline PNG. Prefer `imagePayloadName` on disk; not re-encoded when a payload name is set.
    var imagePNGData: Data?
    /// Display paths (last-path components used in UI).
    var filePaths: [String]
    /// Security-scoped bookmark blobs aligned with `filePaths` (empty if unavailable).
    var fileBookmarks: [Data]
    /// Content fingerprint used to avoid duplicate consecutive entries.
    let contentHash: String

    init(
        id: UUID = UUID(),
        createdAt: Date = Date(),
        isPinned: Bool = false,
        kind: ClipboardContentKind,
        preview: String,
        sourceBundleID: String? = nil,
        sourceAppName: String? = nil,
        text: String? = nil,
        imagePayloadName: String? = nil,
        imagePNGData: Data? = nil,
        filePaths: [String] = [],
        fileBookmarks: [Data] = [],
        contentHash: String
    ) {
        self.id = id
        self.createdAt = createdAt
        self.isPinned = isPinned
        self.kind = kind
        self.preview = preview
        self.sourceBundleID = sourceBundleID
        self.sourceAppName = sourceAppName
        self.text = text
        self.imagePayloadName = imagePayloadName
        self.imagePNGData = imagePNGData
        self.filePaths = filePaths
        self.fileBookmarks = fileBookmarks
        self.contentHash = contentHash
    }

    var displayTitle: String {
        let trimmed = preview.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return kind.label
        }
        let singleLine = trimmed
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
        if singleLine.count <= 120 {
            return singleLine
        }
        return String(singleLine.prefix(117)) + "…"
    }

    var subtitle: String {
        var parts: [String] = [kind.label]
        if let sourceAppName, !sourceAppName.isEmpty {
            parts.append(sourceAppName)
        }
        parts.append(Self.relativeDateFormatter.localizedString(for: createdAt, relativeTo: Date()))
        return parts.joined(separator: " · ")
    }

    /// Approximate on-disk size contribution of this item (payloads + bookmarks + text).
    var approximateByteSize: Int {
        var total = (text?.utf8.count ?? 0)
        total += imagePNGData?.count ?? 0
        for b in fileBookmarks { total += b.count }
        for p in filePaths { total += p.utf8.count }
        // Payload files counted separately by store when known; inline only here.
        return total
    }

    private static let relativeDateFormatter: RelativeDateTimeFormatter = {
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .abbreviated
        return f
    }()
}

// MARK: - Codable (payload + bookmark aware, migration-friendly)

extension ClipboardItem: Codable {
    private enum CodingKeys: String, CodingKey {
        case id, createdAt, isPinned, kind, preview
        case sourceBundleID, sourceAppName, text
        case imagePayloadName, imagePNGData
        case filePaths, fileBookmarks, contentHash
    }

    init(from decoder: Decoder) throws {
        // Live history and CLIPKEEP/2 use arrays. CLIPKEEP/1 may be objects or arrays.
        // A build that only decodes objects cannot read a migrated history.json and shows it as empty.
        if var row = try? decoder.unkeyedContainer() {
            self = try Self.decode(row: &row)
            return
        }
        self = try Self.decode(object: try decoder.container(keyedBy: CodingKeys.self))
    }

    /// `[id, createdAt, kind, preview, contentHash]`, then key/value pairs for fields that are actually set.
    /// A false pin, nulls, empty strings, and empty path or bookmark lists are left out.
    /// File paths and bookmarks, when present, are JSON arrays.
    func encode(to encoder: Encoder) throws {
        var row = encoder.unkeyedContainer()
        try row.encode(id)
        try row.encode(createdAt)
        try row.encode(kind)
        try row.encode(preview)
        try row.encode(contentHash)
        if isPinned {
            try append(.isPinned, true, to: &row)
        }
        if let sourceBundleID = Self.stored(sourceBundleID) {
            try append(.sourceBundleID, sourceBundleID, to: &row)
        }
        if let sourceAppName = Self.stored(sourceAppName) {
            try append(.sourceAppName, sourceAppName, to: &row)
        }
        if let text = Self.stored(text) {
            try append(.text, text, to: &row)
        }
        if let imagePayloadName = Self.stored(imagePayloadName) {
            try append(.imagePayloadName, imagePayloadName, to: &row)
        } else if let imagePNGData, !imagePNGData.isEmpty {
            try append(.imagePNGData, imagePNGData, to: &row)
        }
        if !filePaths.isEmpty {
            try append(.filePaths, filePaths, to: &row)
        }
        if !fileBookmarks.isEmpty {
            try append(.fileBookmarks, fileBookmarks, to: &row)
        }
    }

    private static func stored(_ value: String?) -> String? {
        guard let value, !value.isEmpty else { return nil }
        return value
    }

    private func append<T: Encodable>(
        _ key: CodingKeys,
        _ value: T,
        to row: inout UnkeyedEncodingContainer
    ) throws {
        try row.encode(key.rawValue)
        try row.encode(value)
    }

    private static func decode(row: inout UnkeyedDecodingContainer) throws -> ClipboardItem {
        let id = try row.decode(UUID.self)
        let createdAt = try row.decode(Date.self)
        let kind = try row.decode(ClipboardContentKind.self)
        let preview = try row.decode(String.self)
        let contentHash = try row.decode(String.self)
        var isPinned = false
        var sourceBundleID: String?
        var sourceAppName: String?
        var text: String?
        var imagePayloadName: String?
        var imagePNGData: Data?
        var filePaths: [String] = []
        var fileBookmarks: [Data] = []
        while !row.isAtEnd {
            let key = try row.decode(String.self)
            switch key {
            case CodingKeys.isPinned.rawValue:
                isPinned = try row.decode(Bool.self)
            case CodingKeys.sourceBundleID.rawValue:
                sourceBundleID = stored(try row.decode(String.self))
            case CodingKeys.sourceAppName.rawValue:
                sourceAppName = stored(try row.decode(String.self))
            case CodingKeys.text.rawValue:
                text = stored(try row.decode(String.self))
            case CodingKeys.imagePayloadName.rawValue:
                imagePayloadName = stored(try row.decode(String.self))
            case CodingKeys.imagePNGData.rawValue:
                imagePNGData = try row.decode(Data.self)
            case CodingKeys.filePaths.rawValue:
                filePaths = try row.decode([String].self)
            case CodingKeys.fileBookmarks.rawValue:
                fileBookmarks = try row.decode([Data].self)
            default:
                throw DecodingError.dataCorruptedError(
                    in: row,
                    debugDescription: "Unknown clip field \(key)"
                )
            }
        }
        return ClipboardItem(
            id: id,
            createdAt: createdAt,
            isPinned: isPinned,
            kind: kind,
            preview: preview,
            sourceBundleID: sourceBundleID,
            sourceAppName: sourceAppName,
            text: text,
            imagePayloadName: imagePayloadName,
            imagePNGData: imagePNGData,
            filePaths: filePaths,
            fileBookmarks: fileBookmarks,
            contentHash: contentHash
        )
    }

    private static func decode(object c: KeyedDecodingContainer<CodingKeys>) throws -> ClipboardItem {
        ClipboardItem(
            id: try c.decode(UUID.self, forKey: .id),
            createdAt: try c.decode(Date.self, forKey: .createdAt),
            isPinned: try c.decodeIfPresent(Bool.self, forKey: .isPinned) ?? false,
            kind: try c.decode(ClipboardContentKind.self, forKey: .kind),
            preview: try c.decodeIfPresent(String.self, forKey: .preview) ?? "",
            sourceBundleID: stored(try c.decodeIfPresent(String.self, forKey: .sourceBundleID)),
            sourceAppName: stored(try c.decodeIfPresent(String.self, forKey: .sourceAppName)),
            text: stored(try c.decodeIfPresent(String.self, forKey: .text)),
            imagePayloadName: stored(try c.decodeIfPresent(String.self, forKey: .imagePayloadName)),
            imagePNGData: try c.decodeIfPresent(Data.self, forKey: .imagePNGData),
            filePaths: try c.decodeIfPresent([String].self, forKey: .filePaths) ?? [],
            fileBookmarks: try c.decodeIfPresent([Data].self, forKey: .fileBookmarks) ?? [],
            contentHash: try c.decode(String.self, forKey: .contentHash)
        )
    }
}

// MARK: - File resolution

/// Result of resolving file clips; call `endAccess()` when finished (e.g. after pasteboard write).
struct ResolvedFileAccess {
    let urls: [URL]
    /// URLs for which `startAccessingSecurityScopedResource()` returned true.
    private let scopedURLs: [URL]

    init(urls: [URL], scopedURLs: [URL]) {
        self.urls = urls
        self.scopedURLs = scopedURLs
    }

    func endAccess() {
        for url in scopedURLs {
            url.stopAccessingSecurityScopedResource()
        }
    }
}

extension ClipboardItem {
    /// Resolve file clips using security-scoped bookmarks when available, else path.
    /// Caller **must** call `endAccess()` on the result when done (typically via `defer`).
    func resolveFiles() -> ResolvedFileAccess {
        var urls: [URL] = []
        var scoped: [URL] = []
        let count = max(filePaths.count, fileBookmarks.count)
        for i in 0..<count {
            let bookmark = i < fileBookmarks.count ? fileBookmarks[i] : nil
            let path = i < filePaths.count ? filePaths[i] : nil

            if let bookmark, !bookmark.isEmpty {
                var isStale = false
                if let url = try? URL(
                    resolvingBookmarkData: bookmark,
                    options: [.withSecurityScope],
                    relativeTo: nil,
                    bookmarkDataIsStale: &isStale
                ) {
                    let started = url.startAccessingSecurityScopedResource()
                    if FileManager.default.fileExists(atPath: url.path) {
                        urls.append(url)
                        if started { scoped.append(url) }
                        continue
                    }
                    if started {
                        url.stopAccessingSecurityScopedResource()
                    }
                }
            }
            if let path, FileManager.default.fileExists(atPath: path) {
                urls.append(URL(fileURLWithPath: path))
            }
        }
        return ResolvedFileAccess(urls: urls, scopedURLs: scoped)
    }

    static func bookmarks(for urls: [URL]) -> [Data] {
        urls.map { url in
            (try? url.bookmarkData(
                options: [.withSecurityScope, .securityScopeAllowOnlyReadAccess],
                includingResourceValuesForKeys: nil,
                relativeTo: nil
            )) ?? Data()
        }
    }
}
