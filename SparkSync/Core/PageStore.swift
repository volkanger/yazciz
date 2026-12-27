import Foundation

struct Page: Codable, Identifiable, Hashable, Sendable {
    var id: String
    var date: Date
    var quarterTurns = 0
    /// Optional so that pages stored before this existed still load.
    var savedToPhotos: Bool?
}

/// Stores the untouched pen data of every page plus a small JSON file next to it.
struct PageStore: Sendable {
    let folder: URL

    init(folder: URL) throws {
        self.folder = folder
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    private func file(_ id: String, _ ext: String) -> URL { folder.appendingPathComponent("\(id).\(ext)") }

    static func id(for page: ReceivedPage) -> String {
        let time = SparkSession.encodeTime(page.date).map { String(format: "%02x", $0) }.joined()
        return "20\(time.prefix(6))-\(time.suffix(6))-\(String(format: "%08x", page.crc))"
    }

    /// Writes the page and reads it back. The page is deleted from the Spark after this returns.
    /// Saving the same page twice (a sync interrupted before the delete) gives one page.
    func save(_ received: ReceivedPage) throws -> Page {
        let id = Self.id(for: received)
        let raw = file(id, "spark")
        try Data(received.raw).write(to: raw, options: .atomic)
        guard CRC32.checksum([UInt8](try Data(contentsOf: raw))) == received.crc else { throw SparkError.badChecksum }
        if let existing = try? load(id) { return existing }
        let page = Page(id: id, date: received.date)
        try update(page)
        return page
    }

    func update(_ page: Page) throws {
        try JSONEncoder().encode(page).write(to: file(page.id, "json"), options: .atomic)
    }

    private func load(_ id: String) throws -> Page {
        try JSONDecoder().decode(Page.self, from: Data(contentsOf: file(id, "json")))
    }

    func strokes(of page: Page) -> [[InkPoint]] {
        guard let data = try? Data(contentsOf: file(page.id, "spark")),
              let parsed = try? StrokeFile([UInt8](data)) else { return [] }
        return parsed.strokes
    }

    func delete(_ page: Page) throws {
        try FileManager.default.removeItem(at: file(page.id, "json"))
        try? FileManager.default.removeItem(at: file(page.id, "spark"))
    }

    func all() -> [Page] {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "json" }
            .compactMap { try? load($0.deletingPathExtension().lastPathComponent) }
            .sorted { $0.date > $1.date }
    }
}
