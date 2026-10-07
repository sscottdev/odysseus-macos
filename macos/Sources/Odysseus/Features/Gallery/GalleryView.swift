import AppKit
import OdysseusKit
import SwiftUI

/// The gallery screen (static/js/gallery.js openGallery): Photos / Albums tabs, an
/// Edit tab while an image is in the editor, the upload/tag progress bar and toasts.
/// Generate opens ImageGenerateView; Edit opens ImageEditorView.
struct GalleryView: View {
    let model: AppModel
    @Environment(ThemeStore.self) private var theme
    @State private var gallery: GalleryModel?

    var body: some View {
        Group {
            if let gallery { GalleryContainer(model: model, gallery: gallery) } else { Color.clear }
        }
        .onAppear { if gallery == nil { gallery = GalleryModel(client: model.client) } }
    }
}

/// Actions that need panels, alerts or sheets, handed down to the grid, cards and detail.
@MainActor
struct GalleryActions {
    var upload: () -> Void
    var uploadInto: (String?) -> Void
    var uploadFolder: () -> Void
    var download: ([String]) -> Void
    var confirmDelete: ([String]) -> Void
    var confirmDeleteAlbums: ([String], @escaping () -> Void) -> Void
    var promptTag: ([String]) -> Void
    var promptNewAlbum: () -> Void
    var promptRenameAlbum: (GalleryAlbum) -> Void
    var quickLook: () -> Void
    var edit: (GalleryImage) -> Void
    var discuss: (GalleryImage) -> Void = { _ in }

    func upload(into album: String?) { uploadInto(album) }
}

private struct GalleryContainer: View {
    let model: AppModel
    @Bindable var gallery: GalleryModel
    @Environment(ThemeStore.self) private var theme

    private enum Prompt: Identifiable {
        case tag([String]), newAlbum, renameAlbum(GalleryAlbum)
        var id: String {
            switch self {
            case let .tag(ids): "tag" + ids.joined()
            case .newAlbum: "new"
            case let .renameAlbum(a): "rename" + a.id
            }
        }
    }

    @State private var deleting: [String] = []
    @State private var deletingAlbums: (ids: [String], done: () -> Void)?
    @State private var prompt: Prompt?
    @State private var promptText = ""
    @State private var generating = false

    var body: some View {
        FeatureScreen(Feature.gallery.title, symbol: Feature.gallery.symbol) {
            toolbar
        } content: {
            VStack(spacing: 0) {
                tabs
                if let progress = gallery.progress { progressBar(progress) }
                switch gallery.tab {
                case .photos:
                    if let detail = gallery.detail {
                        GalleryDetailView(gallery: gallery, image: detail, actions: actions) { session in
                            Task { await model.open(session) }
                        }
                    } else {
                        GalleryPhotosView(gallery: gallery, actions: actions)
                    }
                case .albums:
                    GalleryAlbumsView(gallery: gallery, actions: actions)
                case .edit:
                    if let editing = gallery.editing {
                        ImageEditorView(model: model, source: .image(model.client.url(editing.url)), imageID: editing.id,
                                        onSaved: { gallery.refresh() })
                    } else if let project = gallery.editingProject {
                        ImageEditorView(model: model, source: project, onSaved: { gallery.refresh() })
                    } else {
                        EditorLandingView(client: model.client, open: { gallery.editingProject = $0 },
                                          browse: { gallery.tab = .photos })
                    }
                }
            }
            .overlay(alignment: .bottom) { toast }
        }
        .task {
            await gallery.loadAlbums()
            await gallery.reload()
        }
        .alert(deleting.count == 1 ? "Delete this photo?" : "Delete \(deleting.count) photos?",
               isPresented: Binding(get: { !deleting.isEmpty }, set: { if !$0 { deleting = [] } })) {
            Button("Delete", role: .destructive) {
                let ids = deleting
                Task { await gallery.delete(ids) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { Text("This cannot be undone.") }
        .alert("Delete \(deletingAlbums?.ids.count ?? 0 == 1 ? "album" : "\(deletingAlbums?.ids.count ?? 0) albums")?",
               isPresented: Binding(get: { deletingAlbums != nil }, set: { if !$0 { deletingAlbums = nil } })) {
            Button("Delete", role: .destructive) {
                guard let pending = deletingAlbums else { return }
                Task {
                    await gallery.deleteAlbums(pending.ids)
                    pending.done()
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: { Text("Photos inside stay in your library.") }
        .alert(promptTitle, isPresented: Binding(get: { prompt != nil }, set: { if !$0 { prompt = nil } })) {
            TextField(promptPlaceholder, text: $promptText)
            Button(promptConfirm) { submitPrompt() }
            Button("Cancel", role: .cancel) {}
        }
        .sheet(isPresented: $generating, onDismiss: { gallery.refresh() }) {
            VStack(spacing: 0) {
                HStack {
                    Text("Generate").font(.odySans(15, .semibold)).foregroundStyle(theme.palette.accent)
                    Spacer()
                    OdyButton("Done") { generating = false }
                }
                .padding(.horizontal, 20).frame(height: 48)
                Rectangle().fill(theme.palette.tint(8)).frame(height: 1)
                ImageGenerateView(model: model)
            }
            .frame(minWidth: 760, minHeight: 560)
            .background(theme.palette.bg)
        }
    }

    // MARK: Chrome

    private var toolbar: some View {
        HStack(spacing: 6) {
            OdyButton("Generate", prominent: true) { generating = true }
            OdyIconButton(symbol: "square.and.arrow.up", label: "Upload photos or folders") { upload(into: gallery.query.album) }
            Menu {
                Button("AI-Tag Untagged Photos") { gallery.tagAllUntagged() }
                Button("Clear All AI Tags") { Task { await gallery.clearAllAITags() } }
                Divider()
                Button("Refresh") { gallery.refresh() }
            } label: {
                Image(systemName: "ellipsis.circle").font(.system(size: 13, weight: .medium)).frame(width: 26, height: 26)
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            .help("More").accessibilityLabel("More gallery actions")
        }
    }

    private var tabs: some View {
        let p = theme.palette
        return HStack(spacing: 0) {
            tab(.photos, "Photos", "photo")
            tab(.albums, "Albums", "square.grid.2x2")
            tab(.edit, editTitle, "pencil")
            if gallery.editing != nil || gallery.editingProject != nil {
                OdyIconButton(symbol: "xmark", label: "Close edit") {
                    gallery.editing = nil
                    gallery.editingProject = nil
                }
            }
            Spacer()
        }
        .padding(.horizontal, 12)
        .overlay(alignment: .bottom) { Rectangle().fill(p.tint(6)).frame(height: 1) }
    }

    private var editTitle: String {
        if let editing = gallery.editing { return "Edit: \(String(editing.label.prefix(24)))" }
        switch gallery.editingProject {
        case let .blank(_, _, name), let .draft(_, name): return "Edit: \(String(name.prefix(24)))"
        default: return "Edit"
        }
    }

    private func tab(_ t: GalleryModel.Tab, _ title: String, _ symbol: String) -> some View {
        let p = theme.palette
        let active = gallery.tab == t
        return Button {
            gallery.tab = t
            if t != .photos { gallery.detailID = nil }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: symbol).font(.system(size: 11))
                Text(title).font(.ody(13, .medium)).lineLimit(1)
            }
            .foregroundStyle(active ? p.accent : p.fg.opacity(0.6))
            .padding(.horizontal, 14).padding(.vertical, 8)
            .overlay(alignment: .bottom) { Rectangle().fill(active ? p.accent : .clear).frame(height: 2) }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .animation(Motion.fast, value: active)
    }

    private func progressBar(_ progress: GalleryModel.Progress) -> some View {
        let p = theme.palette
        return HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 3) {
                ProgressView(value: progress.fraction).tint(p.accent)
                Text(progress.label).font(.ody(10)).foregroundStyle(p.muted)
            }
            OdyIconButton(symbol: "xmark", label: "Cancel") { gallery.cancelProgress() }
        }
        .padding(.horizontal, 20).padding(.top, 8)
    }

    @ViewBuilder private var toast: some View {
        if let notice = gallery.notice {
            Text(notice).font(.ody(12)).foregroundStyle(theme.palette.fg)
                .padding(.horizontal, 14).padding(.vertical, 8)
                .background(theme.palette.panel, in: .capsule)
                .overlay(Capsule().stroke(theme.palette.border))
                .padding(.bottom, 16)
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .task(id: notice) {
                    try? await Task.sleep(for: .seconds(3))
                    withAnimation(Motion.fast) { gallery.notice = nil }
                }
        }
    }

    // MARK: Actions

    private var actions: GalleryActions {
        GalleryActions(
            upload: { upload(into: gallery.query.album) },
            uploadInto: { upload(into: $0, folders: false) },
            uploadFolder: { upload(into: nil) },
            download: { ids in download(ids) },
            confirmDelete: { ids in if !ids.isEmpty { deleting = ids } },
            confirmDeleteAlbums: { ids, done in if !ids.isEmpty { deletingAlbums = (ids, done) } },
            promptTag: { ids in ask(.tag(ids)) },
            promptNewAlbum: { ask(.newAlbum) },
            promptRenameAlbum: { album in ask(.renameAlbum(album), text: album.name) },
            quickLook: quickLook,
            edit: { img in
                gallery.editing = img
                gallery.tab = .edit
            },
            discuss: discuss
        )
    }

    /// "Discuss": a new chat with the photo attached and a starter line (gallery.js:1525).
    private func discuss(_ img: GalleryImage) {
        Task {
            do {
                let file = try await GalleryFiles.local(img, client: gallery.client)
                model.newChat()
                model.pending = [PendingAttachment(url: file)]
                model.draft = "Let’s discuss this photo."
            } catch { gallery.say(error, "Could not start photo chat") }
        }
    }

    private func upload(into album: String?, folders: Bool = true) {
        let urls = GalleryFiles.pickUploads(folders: folders)
        guard !urls.isEmpty else { return }
        gallery.startImport(urls, into: album)
    }

    private func download(_ ids: [String]) {
        Task {
            do {
                let saved: Bool
                if ids.count == 1, let img = gallery.items.first(where: { $0.id == ids[0] }) {
                    saved = try await GalleryFiles.save(img, client: gallery.client)
                } else {
                    saved = try await GalleryFiles.saveZip(ids, client: gallery.client)
                }
                if saved {
                    gallery.notice = ids.count == 1 ? "Saved" : "Saved \(ids.count) photos (zip)"
                    if ids.count > 1 { gallery.setSelectMode(false) }
                }
            } catch { gallery.say(error, "Download failed") }
        }
    }

    /// Space bar: preview the selection (or the focused / open photo) in Quick Look.
    private func quickLook() {
        if GalleryQuickLook.isVisible {
            GalleryQuickLook.shared.toggle([], index: 0)
            return
        }
        let ids = gallery.detailID.map { [$0] } ?? gallery.targetIDs
        let images = ids.compactMap { id in gallery.items.first { $0.id == id } }
        guard !images.isEmpty else { return }
        let client = gallery.client
        Task {
            var urls: [URL] = []
            for img in images {
                if let url = try? await GalleryFiles.local(img, client: client) { urls.append(url) }
            }
            let start = images.firstIndex { $0.id == gallery.focusID } ?? 0
            GalleryQuickLook.shared.toggle(urls, index: start)
        }
    }

    private func ask(_ p: Prompt, text: String = "") {
        promptText = text
        prompt = p
    }

    private var promptTitle: String {
        switch prompt {
        case let .tag(ids)?: ids.count == 1 ? "Add tag" : "Add tag to \(ids.count) photos"
        case .newAlbum?: "New album"
        case .renameAlbum?: "Rename album"
        case nil: ""
        }
    }

    private var promptPlaceholder: String {
        if case .tag = prompt { return "tag" }
        return "e.g. Vacation 2026"
    }

    private var promptConfirm: String {
        switch prompt {
        case .tag?: "Add"
        case .newAlbum?: "Create"
        default: "Rename"
        }
    }

    private func submitPrompt() {
        let text = promptText
        switch prompt {
        case let .tag(ids)?: Task { await gallery.addTags(text, to: ids) }
        case .newAlbum?: Task { await gallery.createAlbum(text) }
        case let .renameAlbum(album)?: Task { await gallery.renameAlbum(album.id, to: text) }
        case nil: break
        }
        prompt = nil
    }
}
