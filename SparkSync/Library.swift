import Foundation
import Observation
import UIKit

/// All synced pages, plus a PDF of each in the Files app and in an optional extra folder.
@MainActor
@Observable
final class Library {
    private(set) var pages: [Page] = []
    private(set) var exportFolderName: String?
    var problem: String?

    /// On unless switched off in Settings.
    var savesToPhotos: Bool = UserDefaults.standard.object(forKey: "savesToPhotos") as? Bool ?? true {
        didSet { UserDefaults.standard.set(savesToPhotos, forKey: "savesToPhotos") }
    }

    @ObservationIgnored let store: PageStore
    @ObservationIgnored private var isSavingPhotos = false

    private static let bookmarkKey = "exportFolder"

    init() {
        let base = URL.applicationSupportDirectory.appending(path: "Pages")
        do { store = try PageStore(folder: base) } catch { fatalError("Can't create storage: \(error)") }
        pages = store.all()
        exportFolderName = exportFolder()?.lastPathComponent
    }

    /// Returns once the raw page is safely on disk. A failed PDF never blocks a sync.
    func add(_ received: ReceivedPage) throws {
        let page = try store.save(received)
        pages.removeAll { $0.id == page.id }
        pages.append(page)
        pages.sort { $0.date > $1.date }
        export(page)
        Task { await savePendingPhotos() }
    }

    func rotate(_ page: Page) {
        guard let i = pages.firstIndex(where: { $0.id == page.id }) else { return }
        pages[i].quarterTurns = (pages[i].quarterTurns + 1) % 4
        do { try store.update(pages[i]) } catch { problem = error.localizedDescription }
        export(pages[i])
    }

    /// Removes the page and its PDF in the app. Copies in the extra folder are left alone.
    func delete(_ page: Page) {
        do {
            try store.delete(page)
            pages.removeAll { $0.id == page.id }
            try? FileManager.default.removeItem(at: pdfURL(page))
        } catch { problem = error.localizedDescription }
    }

    // MARK: Photos

    /// Saves every page that isn't in Photos yet. Pages that fail are tried again next time.
    func savePendingPhotos() async {
        guard savesToPhotos, !isSavingPhotos else { return }
        isSavingPhotos = true
        defer { isSavingPhotos = false }
        guard await PhotoSaver.requestAccess() else {
            savesToPhotos = false
            problem = "Yazçiz! can't add to Photos. Allow it in the iPhone's Settings, then turn on Save to Photos here."
            return
        }
        while savesToPhotos, let page = pages.last(where: { $0.savedToPhotos != true }) {
            guard await saveToPhotos(page) else { return }
        }
    }

    /// Adds a new image to Photos, even if the page was saved before.
    @discardableResult
    func saveToPhotos(_ page: Page) async -> Bool {
        let store = self.store
        do {
            let png = await Task.detached {
                InkRenderer.image(store.strokes(of: page), layout: PageLayout(quarterTurns: page.quarterTurns), width: 2200).pngData()
            }.value
            guard let png else { throw CocoaError(.fileWriteUnknown) }
            try await PhotoSaver.save(png: png, date: page.date)
            if let i = pages.firstIndex(where: { $0.id == page.id }) {
                pages[i].savedToPhotos = true
                try store.update(pages[i])
            }
            return true
        } catch {
            problem = "Couldn't save to Photos: \(error.localizedDescription)"
            return false
        }
    }

    // MARK: PDFs

    func pdfURL(_ page: Page) -> URL {
        URL.documentsDirectory.appending(path: Self.fileName(page))
    }

    private static func fileName(_ page: Page) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH.mm.ss"
        return "Spark \(f.string(from: page.date)) \(page.id.suffix(4)).pdf"
    }

    private func export(_ page: Page) {
        let pdf = InkRenderer.pdf(store.strokes(of: page), layout: PageLayout(quarterTurns: page.quarterTurns))
        do {
            try pdf.write(to: pdfURL(page), options: .atomic)
            try copyToExportFolder([page])
        } catch {
            problem = "Couldn't write the PDF: \(error.localizedDescription)"
        }
    }

    // MARK: Extra folder, for example in iCloud Drive

    func setExportFolder(_ url: URL) {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        do {
            UserDefaults.standard.set(try url.bookmarkData(), forKey: Self.bookmarkKey)
            exportFolderName = url.lastPathComponent
            try copyToExportFolder(pages)
        } catch {
            problem = "Couldn't use that folder: \(error.localizedDescription)"
        }
    }

    func clearExportFolder() {
        UserDefaults.standard.removeObject(forKey: Self.bookmarkKey)
        exportFolderName = nil
    }

    private func exportFolder() -> URL? {
        guard let bookmark = UserDefaults.standard.data(forKey: Self.bookmarkKey) else { return nil }
        var stale = false
        return try? URL(resolvingBookmarkData: bookmark, bookmarkDataIsStale: &stale)
    }

    private func copyToExportFolder(_ pages: [Page]) throws {
        guard let folder = exportFolder() else { return }
        let access = folder.startAccessingSecurityScopedResource()
        defer { if access { folder.stopAccessingSecurityScopedResource() } }
        for page in pages {
            guard let data = try? Data(contentsOf: pdfURL(page)) else { continue }
            try data.write(to: folder.appending(path: Self.fileName(page)), options: .atomic)
        }
    }
}
