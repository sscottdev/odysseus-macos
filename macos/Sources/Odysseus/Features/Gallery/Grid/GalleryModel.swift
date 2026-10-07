import AppKit
import Foundation
import Observation
import OdysseusKit

/// State and actions behind the gallery grid (static/js/gallery.js): the filtered
/// library page, albums, selection, uploads and bulk actions.
@MainActor @Observable
final class GalleryModel {
    enum Tab: Hashable { case photos, albums, edit }

    let client: OdysseusClient

    var tab = Tab.photos
    var query = GalleryQuery()
    var searchText = ""
    private(set) var items: [GalleryImage] = []
    private(set) var total = 0
    private(set) var totalTagged = 0
    private(set) var models: [String] = []
    private(set) var albums: [GalleryAlbum] = []
    private(set) var state: LoadState<Void> = .loading
    private(set) var loadingMore = false

    /// The photo open in the detail pane (web: #gallery-detail overlay).
    var detailID: String?
    /// The image handed to ImageEditorView (web: the Edit tab).
    var editing: GalleryImage? { didSet { if editing != nil { editingProject = nil } } }
    /// A blank canvas or saved project open in the Edit tab (when no photo is).
    var editingProject: EditorModel.Source?

    /// Keyboard/Quick Look cursor (web: .gallery-card-focus) and the select-mode set.
    var focusID: String?
    var selectMode = false
    var selected: Set<String> = []
    @ObservationIgnored private var anchorID: String?

    /// Upload / AI-tag progress bar (web: #gallery-upload-bar, #gallery-tag-bar).
    struct Progress: Equatable { var label: String; var fraction: Double }
    private(set) var progress: Progress?
    @ObservationIgnored private var progressTask: Task<Void, Never>?
    /// One-line toast (web: uiModule.showToast / showError).
    var notice: String?

    init(client: OdysseusClient) {
        self.client = client
    }

    var detail: GalleryImage? { items.first { $0.id == detailID } }
    var activeAlbum: GalleryAlbum? { albums.first { $0.id == query.album } }
    var hasFilters: Bool { !query.tags.isEmpty || query.album != nil || query.favorites || query.model != nil || !query.search.isEmpty }

    // MARK: Loading

    func reload() async {
        var q = query
        q.offset = 0
        do {
            let page = try await client.galleryLibrary(q)
            guard q == normalized(query) else { return }  // filters changed mid-flight
            items = page.items
            apply(page)
            state = .loaded(())
            selected.formIntersection(Set(items.map(\.id)))
        } catch {
            if items.isEmpty { state = .failed(AppModel.describe(error)) } else { say(error, "Refresh failed") }
        }
    }

    func loadMore() async {
        guard !loadingMore, items.count < total else { return }
        loadingMore = true
        defer { loadingMore = false }
        var q = query
        q.offset = items.count
        guard let page = try? await client.galleryLibrary(q), normalized(q) == normalized(query) else { return }
        let known = Set(items.map(\.id))
        items += page.items.filter { !known.contains($0.id) }
        apply(page)
    }

    func loadAlbums() async {
        if let list = try? await client.galleryAlbums() { albums = list }
    }

    private func apply(_ page: GalleryPage) {
        total = page.total
        totalTagged = page.totalTagged ?? totalTagged
        models = page.models ?? models
    }

    private func normalized(_ q: GalleryQuery) -> GalleryQuery {
        var q = q
        q.offset = 0
        return q
    }

    // MARK: Filters (web: _renderAlbums chips, search Enter → tag pill)

    func showAll() {
        query.favorites = false
        query.album = nil
        query.tags = []
        refresh()
    }

    func toggleFavoritesOnly() {
        query.favorites.toggle()
        query.album = nil
        refresh()
    }

    func addTagFilter(_ raw: String) {
        let tag = raw.trimmingCharacters(in: .whitespaces).replacing(/^#+/, with: "")
        guard !tag.isEmpty else { return }
        if !query.tags.contains(tag) { query.tags.append(tag) }
        query.favorites = false
        query.album = nil
        query.sort = .recent
        searchText = ""
        query.search = ""
        detailID = nil
        tab = .photos
        refresh()
    }

    func removeTagFilter(_ tag: String) {
        query.tags.removeAll { $0 == tag }
        refresh()
    }

    func openAlbum(_ id: String?) {
        query.album = id
        query.favorites = false
        detailID = nil
        tab = .photos
        refresh()
    }

    func setSort(_ sort: GalleryQuery.Sort) {
        query.sort = sort
        if sort == .shuffle { query.seed = Int.random(in: 0..<Int(Int32.max)) }
        refresh()
    }

    func setSource(_ model: String?) {
        query.model = model
        refresh()
    }

    func refresh() {
        Task { await reload() }
    }

    // MARK: Selection

    func setSelectMode(_ on: Bool) {
        selectMode = on
        if !on { selected = [] }
    }

    /// Click: focus. ⌘-click toggles membership, ⇧-click extends from the last anchor.
    /// In select mode a plain click toggles (web behaviour).
    func click(_ id: String, modifiers: NSEvent.ModifierFlags) {
        if modifiers.contains(.shift), let anchorID,
           let a = items.firstIndex(where: { $0.id == anchorID }), let b = items.firstIndex(where: { $0.id == id }) {
            selectMode = true
            selected.formUnion(items[min(a, b)...max(a, b)].map(\.id))
        } else if modifiers.contains(.command) || selectMode {
            selectMode = true
            if selected.remove(id) == nil { selected.insert(id) }
            anchorID = id
        } else {
            anchorID = id
        }
        focusID = id
    }

    func selectAll(_ on: Bool) {
        selected = on ? Set(items.map(\.id)) : []
    }

    /// The photos an action applies to: the selection, else the focused photo.
    var targetIDs: [String] {
        if !selected.isEmpty { return items.map(\.id).filter(selected.contains) }
        return focusID.map { [$0] } ?? []
    }

    func moveFocus(by delta: Int) {
        guard !items.isEmpty else { return }
        let i = items.firstIndex { $0.id == focusID } ?? (delta > 0 ? -1 : items.count)
        let next = min(items.count - 1, max(0, i + delta))
        focusID = items[next].id
        anchorID = focusID
        if next >= items.count - 4 { Task { await loadMore() } }
    }

    // MARK: Upload (web: _bulkUpload, _handleGalleryDrop, Upload album)

    /// Runs `importURLs` as the cancellable progress task.
    func startImport(_ urls: [URL], into albumID: String?) {
        progressTask?.cancel()
        progressTask = Task { await importURLs(urls, into: albumID) }
    }

    /// Folders become albums named after them (reusing a same-named album); loose
    /// files go into `albumID`. Uploads 4 at a time, like the web's worker pool.
    func importURLs(_ urls: [URL], into albumID: String?) async {
        var jobs: [(url: URL, album: String?)] = []
        for url in urls where !GalleryFiles.isCached(url) {
            if (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                let files = GalleryFiles.media(in: url)
                guard !files.isEmpty else { continue }
                guard let album = await albumNamed(url.lastPathComponent) else {
                    notice = "Could not create album \(url.lastPathComponent)"
                    continue
                }
                jobs += files.map { ($0, album) }
            } else if GalleryImage.isMedia(url) {
                jobs.append((url, albumID))
            }
        }
        guard !jobs.isEmpty else {
            notice = "No images or videos found"
            return
        }
        let client = client
        var done = 0, dupes = 0, errors = 0
        progress = Progress(label: "Uploading 0/\(jobs.count)", fraction: 0)
        await withTaskGroup(of: Int.self) { group in
            var next = 0
            func add() {
                guard next < jobs.count, !Task.isCancelled else { return }
                let job = jobs[next]
                next += 1
                group.addTask {
                    guard let r = try? await client.uploadGalleryFile(job.url, albumID: job.album) else { return 2 }
                    return r.duplicate == true ? 1 : (r.ok == true ? 0 : 2)
                }
            }
            for _ in 0..<4 { add() }
            for await outcome in group {
                done += 1
                if outcome == 1 { dupes += 1 } else if outcome == 2 { errors += 1 }
                progress = Progress(label: "Uploading \(done)/\(jobs.count)" + (dupes > 0 ? " (\(dupes) duplicates)" : ""),
                                    fraction: Double(done) / Double(jobs.count))
                add()
            }
        }
        progress = nil
        let imported = done - dupes - errors
        notice = "\(imported) imported" + (dupes > 0 ? ", \(dupes) duplicates skipped" : "") + (errors > 0 ? ", \(errors) errors" : "")
        if imported > 0, query.sort != .recent { query.sort = .recent }
        await reload()
        await loadAlbums()
    }

    private func albumNamed(_ name: String) async -> String? {
        if let existing = albums.first(where: { $0.name == name }) { return existing.id }
        guard let id = try? await client.createGalleryAlbum(name: name) else { return nil }
        await loadAlbums()
        return id
    }

    // MARK: Photo actions

    func toggleFavorite(_ id: String) async {
        do {
            let on = try await client.toggleGalleryFavorite(id: id)
            update(id) { $0.favorite = on }
        } catch { say(error, "Favorite failed") }
    }

    func delete(_ ids: [String]) async {
        var deleted: Set<String> = []
        var lastError: Error?
        for id in ids {
            do {
                try await client.deleteGalleryImage(id: id)
                deleted.insert(id)
            } catch { lastError = error }
        }
        items.removeAll { deleted.contains($0.id) }
        total = max(0, total - deleted.count)
        selected.subtract(deleted)
        if let detailID, deleted.contains(detailID) { self.detailID = nil }
        if let lastError {
            say(lastError, "Failed to delete \(ids.count - deleted.count) of \(ids.count)")
        } else {
            notice = deleted.count == 1 ? "Photo deleted" : "\(deleted.count) photos deleted"
        }
        if selected.isEmpty { selectMode = false }
        if items.isEmpty, hasFilters { showAll() }
        await loadAlbums()
    }

    func favorite(_ ids: [String]) async {
        var n = 0
        for id in ids {
            if (try? await client.patchGalleryImage(id: id, favorite: true)) != nil {
                n += 1
                update(id) { $0.favorite = true }
            }
        }
        notice = "Favorited \(n) photo\(n == 1 ? "" : "s")"
        setSelectMode(false)
    }

    /// Adds `raw` (comma-separated, leading # stripped) to each photo's own tags.
    func addTags(_ raw: String, to ids: [String]) async {
        let new = GalleryImage.splitTags(raw).map { $0.replacing(/^#+/, with: "") }.filter { !$0.isEmpty }
        guard !new.isEmpty else { return }
        var n = 0
        for id in ids {
            guard let img = items.first(where: { $0.id == id }) else { continue }
            var merged = img.userTagList
            for t in new where !merged.contains(where: { $0.caseInsensitiveCompare(t) == .orderedSame }) { merged.append(t) }
            guard merged.count != img.userTagList.count else { continue }
            do {
                let saved = try await client.patchGalleryImage(id: id, tags: merged.joined(separator: ", "))
                update(id) { $0.tags = saved.tags }
                n += 1
            } catch { say(error, "Failed to save tags") }
        }
        if ids.count > 1 {
            notice = "Tagged \(n) photo\(n == 1 ? "" : "s")"
            setSelectMode(false)
        }
    }

    func removeTag(_ tag: String, from id: String) async {
        guard let img = items.first(where: { $0.id == id }) else { return }
        let rest = img.userTagList.filter { $0.caseInsensitiveCompare(tag) != .orderedSame }
        do {
            let saved = try await client.patchGalleryImage(id: id, tags: rest.joined(separator: ", "))
            update(id) { $0.tags = saved.tags }
        } catch { say(error, "Failed to remove tag") }
    }

    /// `albumID == nil` takes the photos out of their album.
    func move(_ ids: [String], to albumID: String?) async {
        do {
            if let albumID, ids.count > 1 {
                try await client.addToGalleryAlbum(id: albumID, imageIDs: ids)
            } else {
                for id in ids { try await client.patchGalleryImage(id: id, albumID: albumID ?? "") }
            }
            for id in ids { update(id) { $0.albumId = albumID } }
            notice = albumID == nil ? "Removed from album" : "Added to \(albums.first { $0.id == albumID }?.name ?? "album")"
            if ids.count > 1 { setSelectMode(false) }
            await loadAlbums()
        } catch { say(error, "Failed to update album") }
    }

    func rename(_ id: String, to name: String) async {
        let name = name.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty, name != items.first(where: { $0.id == id })?.prompt else { return }
        do {
            try await client.renameGalleryImage(id: id, name: name)
            update(id) { $0.prompt = name }
            notice = "Renamed"
        } catch { say(error, "Failed to rename") }
    }

    func rotate(_ id: String, by angle: Int) async {
        do {
            try await client.rotateGalleryImage(id: id, angle: angle)
            await reload()  // new updated_at busts the thumbnail and file caches
            notice = "Rotated"
        } catch { say(error, "Rotate failed") }
    }

    func setCover(_ img: GalleryImage) async {
        guard let album = img.albumId else { return }
        do {
            try await client.updateGalleryAlbum(id: album, coverID: img.id)
            notice = "Album cover updated"
            await loadAlbums()
        } catch { say(error, "Failed to set cover") }
    }

    /// Detail menu "AI Tag" / "Clear AI tags".
    func toggleAITags(_ img: GalleryImage) async {
        do {
            if img.aiTagList.isEmpty {
                let tags = try await client.aiTagGalleryImage(id: img.id)
                update(img.id) { $0.aiTags = tags }
                notice = "AI tags added"
            } else {
                try await client.clearGalleryAITags(imageID: img.id)
                update(img.id) { $0.aiTags = "" }
                notice = "AI tags cleared"
            }
        } catch { say(error, "AI tagging failed") }
    }

    /// Settings → "Start AI tag": tags every untagged photo (in the open album), one at a time.
    func tagAllUntagged() {
        progressTask?.cancel()
        progressTask = Task {
            guard let ids = try? await client.galleryUntagged(albumID: query.album), !ids.isEmpty else {
                notice = "No untagged photos"
                return
            }
            var done = 0, failed = 0
            for id in ids where !Task.isCancelled {
                do { _ = try await client.aiTagGalleryImage(id: id) } catch {
                    // Vision off / not configured: every call would fail the same way.
                    if done == 0, case let OdysseusError.http(200, message) = error {
                        progress = nil
                        notice = message
                        return
                    }
                    failed += 1
                }
                done += 1
                progress = Progress(label: "AI tagging \(done)/\(ids.count)" + (failed > 0 ? " — \(failed) failed" : ""),
                                    fraction: Double(done) / Double(ids.count))
            }
            progress = nil
            notice = "Tagged \(done - failed) photo\(done - failed == 1 ? "" : "s")"
            await reload()
        }
    }

    func cancelProgress() {
        progressTask?.cancel()
        progress = nil
    }

    func clearAllAITags() async {
        do {
            try await client.clearGalleryAITags()
            notice = "AI tags cleared"
            await reload()
        } catch { say(error, "Failed to clear AI tags") }
    }

    // MARK: Albums

    func createAlbum(_ name: String) async {
        let name = name.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return }
        do {
            _ = try await client.createGalleryAlbum(name: name)
            await loadAlbums()
        } catch { say(error, "Could not create album") }
    }

    func renameAlbum(_ id: String, to name: String) async {
        let name = name.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return }
        do {
            try await client.updateGalleryAlbum(id: id, name: name)
            notice = "Album renamed"
            await loadAlbums()
        } catch { say(error, "Rename failed") }
    }

    func deleteAlbums(_ ids: [String]) async {
        var failed = 0
        for id in ids {
            do {
                try await client.deleteGalleryAlbum(id: id)
                if query.album == id { query.album = nil }
            } catch { failed += 1 }
        }
        notice = failed > 0 ? "Failed to delete \(failed) of \(ids.count) albums"
            : "Deleted \(ids.count) album\(ids.count == 1 ? "" : "s")"
        await loadAlbums()
        await reload()
    }

    // MARK: Helpers

    func update(_ id: String, _ change: (inout GalleryImage) -> Void) {
        if let i = items.firstIndex(where: { $0.id == id }) { change(&items[i]) }
    }

    func say(_ error: Error, _ prefix: String) {
        notice = "\(prefix): \(AppModel.describe(error))"
    }
}
