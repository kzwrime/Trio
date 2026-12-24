import CryptoKit
import Foundation

public struct ClipboardEntry: Codable, Equatable, Identifiable, Sendable {
    public enum Kind: String, Codable, Sendable { case text, image, files }

    public let id: UUID
    public let kind: Kind
    public let preview: String
    public let items: [[String: Data]]
    public let digest: Data
    public let sourceName: String?
    public var createdAt: Date
    public var isPinned: Bool

    public var byteCount: Int { items.reduce(0) { $0 + $1.values.reduce(0) { $0 + $1.count } } }

    public var plainText: String? {
        let parts = items.compactMap { $0["public.utf8-plain-text"].flatMap { String(data: $0, encoding: .utf8) } }
        return parts.isEmpty ? nil : parts.joined(separator: "\n")
    }

    public var fileURLs: [URL] {
        items.compactMap { $0["public.file-url"].flatMap { URL(dataRepresentation: $0, relativeTo: nil) } }
    }

    public var imageData: Data? {
        items.lazy.compactMap { $0["public.png"] ?? $0["public.tiff"] }.first
    }

    public init?(items: [[String: Data]], sourceName: String?, createdAt: Date = Date()) {
        let items = items.filter { !$0.isEmpty }
        guard !items.isEmpty else { return nil }
        id = UUID()
        self.items = items
        self.sourceName = sourceName
        self.createdAt = createdAt
        isPinned = false

        let text = items.compactMap { $0["public.utf8-plain-text"].flatMap { String(data: $0, encoding: .utf8) } }.joined(separator: "\n")
        let files = items.compactMap { $0["public.file-url"].flatMap { URL(dataRepresentation: $0, relativeTo: nil) } }
        let image = items.lazy.compactMap { $0["public.png"] ?? $0["public.tiff"] }.first
        if !files.isEmpty {
            kind = .files
            preview = files.prefix(5).map(\.lastPathComponent).joined(separator: ", ")
            digest = Self.hash(files.map { Data($0.absoluteString.utf8) })
        } else if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            kind = .text
            preview = text.prefix(2_000).split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(300).description
            digest = Self.hash([Data(text.utf8)] + (image.map { [$0] } ?? []))
        } else if let image {
            kind = .image
            preview = ""
            digest = Self.hash([image])
        } else {
            return nil
        }
    }

    private static func hash(_ parts: [Data]) -> Data {
        var hasher = SHA256()
        for part in parts {
            withUnsafeBytes(of: UInt64(part.count)) { hasher.update(bufferPointer: $0) }
            hasher.update(data: part)
        }
        return Data(hasher.finalize())
    }
}

public struct ClipboardHistory {
    public var maximumCount: Int
    public var maximumBytes: Int
    public var lifetime: TimeInterval
    public private(set) var entries: [ClipboardEntry] = []

    public init(maximumCount: Int = 100, maximumBytes: Int = 128 << 20, lifetime: TimeInterval = 8 * 3600) {
        self.maximumCount = maximumCount
        self.maximumBytes = maximumBytes
        self.lifetime = lifetime
    }

    public mutating func insert(_ entry: ClipboardEntry) {
        var entry = entry
        if let index = entries.firstIndex(where: { $0.kind == entry.kind && $0.digest == entry.digest }) {
            entry.isPinned = entry.isPinned || entries[index].isPinned
            entries.remove(at: index)
        }
        entries.insert(entry, at: 0)
        enforceLimits(now: entry.createdAt)
    }

    public mutating func enforceLimits(now: Date) {
        entries.removeAll { !$0.isPinned && now.timeIntervalSince($0.createdAt) >= lifetime }
        var count = 0
        var bytes = entries.filter(\.isPinned).reduce(0) { $0 + $1.byteCount }
        entries = entries.filter { entry in
            if entry.isPinned { return true }
            count += 1
            bytes += entry.byteCount
            return count <= maximumCount && bytes <= maximumBytes
        }
    }

    public mutating func remove(_ identifier: UUID) { entries.removeAll { $0.id == identifier } }

    public mutating func togglePin(_ identifier: UUID) {
        guard let index = entries.firstIndex(where: { $0.id == identifier }) else { return }
        entries[index].isPinned.toggle()
    }

    public mutating func clear(includingPinned: Bool) {
        entries.removeAll { includingPinned || !$0.isPinned }
    }

    public mutating func restore(_ pinned: [ClipboardEntry]) {
        for entry in pinned where !entries.contains(where: { $0.digest == entry.digest }) { entries.append(entry) }
    }

    public func matching(_ query: String) -> [ClipboardEntry] {
        let ordered = entries.filter(\.isPinned) + entries.filter { !$0.isPinned }
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return ordered }
        return ordered.filter {
            $0.preview.localizedStandardContains(query)
                || ($0.sourceName?.localizedStandardContains(query) ?? false)
                || ($0.plainText?.localizedStandardContains(query) ?? false)
        }
    }
}

public enum SealedArchive {
    private static let context = Data("Trio pinned clipboard v1".utf8)

    public static func seal(_ entries: [ClipboardEntry], key: SymmetricKey) throws -> Data {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        return try AES.GCM.seal(encoder.encode(entries), using: key, authenticating: context).combined!
    }

    public static func open(_ data: Data, key: SymmetricKey) throws -> [ClipboardEntry] {
        let plaintext = try AES.GCM.open(AES.GCM.SealedBox(combined: data), using: key, authenticating: context)
        return try PropertyListDecoder().decode([ClipboardEntry].self, from: plaintext)
    }
}
