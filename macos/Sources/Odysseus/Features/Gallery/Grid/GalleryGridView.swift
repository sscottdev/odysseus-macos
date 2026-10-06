import AppKit
import OdysseusKit
import SwiftUI

/// Downscaled photo (or video frame) loaded through the gallery cache.
struct GalleryThumb: View {
    @Environment(ThemeStore.self) private var theme
    let image: GalleryImage
    let client: OdysseusClient
    var maxPixel = 400
    var fill = true
    @State private var loaded: NSImage?

    var body: some View {
        let key = "\(image.id)|\(image.updatedAt ?? "")|\(maxPixel)"
        ZStack {
            theme.palette.tint(5)
            if let shown = loaded ?? GalleryFiles.cachedThumb(key) {
                Image(nsImage: shown).resizable().aspectRatio(contentMode: fill ? .fill : .fit)
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .task(id: key) { loaded = await GalleryFiles.thumbnail(image, maxPixel: maxPixel, client: client) }
    }
}

/// Photos tab: toolbar, filter chips, bulk bar and the grid (web: #gallery-images-container).
struct GalleryPhotosView: View {
    @Environment(ThemeStore.self) private var theme
    @Bindable var gallery: GalleryModel
    let actions: GalleryActions
    @State private var dropTargeted = false
    @State private var columns = 4
    @FocusState private var gridFocused: Bool

    private static let minCell: CGFloat = 160
    private static let gap: CGFloat = 8

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            toolbar
            chips
            if gallery.selectMode { bulkBar }
            Loadable(state: gallery.state, retry: gallery.refresh) { _ in grid }
        }
        .padding(.horizontal, 20).padding(.top, 12)
        .task(id: gallery.searchText) {
            guard gallery.searchText != gallery.query.search else { return }
            try? await Task.sleep(for: .milliseconds(300))
            gallery.query.search = gallery.searchText
            await gallery.reload()
        }
    }

    // MARK: Toolbar (web: .gallery-toolbar)

    private var toolbar: some View {
        HStack(spacing: 8) {
            OdyField("Search photos, tags… (⏎ to tag)", text: $gallery.searchText)
                .onSubmit { gallery.addTagFilter(gallery.searchText) }
                .frame(maxWidth: 320)
            Spacer(minLength: 0)
            GalleryChipMenu(title: gallery.query.model ?? "All sources") {
                Button("All sources") { gallery.setSource(nil) }
                Divider()
                ForEach(gallery.models, id: \.self) { m in Button(m) { gallery.setSource(m) } }
            }
            GalleryChipMenu(title: Self.sortTitle(gallery.query.sort)) {
                ForEach(GalleryQuery.Sort.allCases, id: \.self) { s in Button(Self.sortTitle(s)) { gallery.setSort(s) } }
            }
            OdyButton(gallery.selectMode ? "Cancel" : "Select") { gallery.setSelectMode(!gallery.selectMode) }
        }
    }

    static func sortTitle(_ sort: GalleryQuery.Sort) -> String {
        switch sort {
        case .recent: "↓ Newest first"
        case .oldest: "↑ Oldest first"
        case .shuffle: "↭ Random order"
        }
    }

    // MARK: Filter chips (web: #gallery-filter-chips)

    private var chips: some View {
        let q = gallery.query
        return HStack(spacing: 6) {
            GalleryChip(title: "All", active: q.album == nil && !q.favorites && q.tags.isEmpty, action: gallery.showAll)
            if q.album == nil {
                GalleryChip(title: "♥", active: q.favorites, label: "Favorites only", action: gallery.toggleFavoritesOnly)
            }
            ForEach(q.tags, id: \.self) { tag in
                GalleryChip(title: "#\(tag)", active: true, onClear: { gallery.removeTagFilter(tag) }) {}
            }
            if let album = gallery.activeAlbum {
                GalleryChip(title: album.name, active: true, onClear: { gallery.openAlbum(nil) }) {}
            }
            Spacer()
            Text("\(gallery.total) photo\(gallery.total == 1 ? "" : "s")")
                .font(.ody(11)).foregroundStyle(theme.palette.muted)
        }
    }

    // MARK: Bulk bar (web: #gallery-bulk-bar + _showGalleryBulkMenu)

    private var bulkBar: some View {
        let ids = gallery.targetIDs
        let count = gallery.selected.count
        return HStack(spacing: 10) {
            Toggle("All", isOn: Binding(get: { !gallery.items.isEmpty && count == gallery.items.count },
                                        set: { gallery.selectAll($0) }))
                .toggleStyle(.checkbox).font(.ody(11))
            Text("\(count) selected").font(.ody(11, .semibold))
            Spacer()
            GalleryActionsMenu(gallery: gallery, actions: actions, ids: ids, title: "Actions")
                .disabled(count == 0)
            OdyIconButton(symbol: "xmark", label: "Cancel selection") { gallery.setSelectMode(false) }
        }
        .padding(.horizontal, 10).padding(.vertical, 4)
        .background(theme.palette.tint(5), in: .rect(cornerRadius: 6))
    }

    // MARK: Grid

    private var grid: some View {
        let p = theme.palette
        return ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: Self.minCell), spacing: Self.gap)], spacing: Self.gap) {
                uploadTile
                ForEach(gallery.items) { img in
                    GalleryCard(image: img, gallery: gallery, actions: actions)
                        .onAppear { if img.id == gallery.items.last?.id { Task { await gallery.loadMore() } } }
                }
            }
            .padding(2)
            if gallery.items.isEmpty {
                Text(gallery.hasFilters ? "No photos match these filters." : "No photos yet. Click Upload or drag photos and folders here.")
                    .font(.ody(12)).foregroundStyle(p.muted).padding(.top, 20)
            }
            if gallery.loadingMore { ProgressView().controlSize(.small).padding() }
        }
        .onGeometryChange(for: CGFloat.self, of: \.size.width) { w in
            columns = max(1, Int((w - 4 + Self.gap) / (Self.minCell + Self.gap)))
        }
        .overlay {
            if dropTargeted {
                RoundedRectangle(cornerRadius: 10).stroke(p.accent, style: StrokeStyle(lineWidth: 2, dash: [6]))
                    .background(p.accent.opacity(0.05), in: .rect(cornerRadius: 10))
                    .allowsHitTesting(false)
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            gallery.startImport(urls, into: gallery.query.album)
            return true
        } isTargeted: { dropTargeted = $0 }
        .focusable()
        .focusEffectDisabled()
        .focused($gridFocused)
        .onKeyPress(.space) { actions.quickLook(); return .handled }
        .onKeyPress(.return) { if let id = gallery.focusID { gallery.detailID = id }; return .handled }
        .onKeyPress(.leftArrow) { gallery.moveFocus(by: -1); return .handled }
        .onKeyPress(.rightArrow) { gallery.moveFocus(by: 1); return .handled }
        .onKeyPress(.upArrow) { gallery.moveFocus(by: -columns); return .handled }
        .onKeyPress(.downArrow) { gallery.moveFocus(by: columns); return .handled }
        .onKeyPress(.delete) { actions.confirmDelete(gallery.targetIDs); return .handled }
        .onKeyPress(.escape) {
            guard gallery.selectMode else { return .ignored }
            gallery.setSelectMode(false)
            return .handled
        }
        .onChange(of: gallery.focusID) { if gallery.focusID != nil { gridFocused = true } }
    }

    private var uploadTile: some View {
        let p = theme.palette
        return Button(action: actions.upload) {
            Color.clear.aspectRatio(1, contentMode: .fit)
                .overlay {
                    VStack(spacing: 6) {
                        Image(systemName: "square.and.arrow.up").font(.system(size: 26, weight: .light))
                        Text("Upload").font(.ody(11, .semibold))
                    }
                    .foregroundStyle(p.muted)
                }
            .background(p.tint(4), in: .rect(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(p.border, style: StrokeStyle(lineWidth: 1, dash: [4])))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help("Upload photos, videos or folders")
    }
}

/// One square photo tile (web: .gallery-card): fav/download on hover, select dot,
/// caption gradient. Click focuses, double-click opens, drag exports the file.
struct GalleryCard: View {
    @Environment(ThemeStore.self) private var theme
    let image: GalleryImage
    let gallery: GalleryModel
    let actions: GalleryActions
    @State private var hover = false

    var body: some View {
        let p = theme.palette
        let selected = gallery.selected.contains(image.id)
        let focused = gallery.focusID == image.id
        Color.clear
            .aspectRatio(1, contentMode: .fit)
            .overlay { GalleryThumb(image: image, client: gallery.client) }
            .overlay(alignment: .bottom) { caption }
            .overlay(alignment: .topTrailing) { cornerButtons }
            .overlay(alignment: .topLeading) {
                if gallery.selectMode {
                    Circle().fill(selected ? p.accent : Color.white.opacity(0.3))
                        .overlay(Circle().stroke(selected ? p.accent : Color.white.opacity(0.6)))
                        .frame(width: 12, height: 12).padding(7)
                        .accessibilityHidden(true)
                }
            }
            .overlay {
                if image.isVideo {
                    Image(systemName: "play.fill").font(.system(size: 12)).foregroundStyle(.white)
                        .padding(8).background(.black.opacity(0.45), in: .circle).allowsHitTesting(false)
                }
            }
            .clipShape(.rect(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6)
                .stroke(selected || focused ? p.accent : p.border, lineWidth: selected ? 3 : (focused ? 2 : 1)))
            .contentShape(.rect)
            .onHover { hover = $0 }
            .gesture(TapGesture(count: 2).onEnded { if !gallery.selectMode { gallery.detailID = image.id } })
            .simultaneousGesture(TapGesture().onEnded {
                gallery.click(image.id, modifiers: NSEvent.modifierFlags)
            })
            .draggable(GalleryDragItem(image: image, client: gallery.client)) {
                GalleryThumb(image: image, client: gallery.client).frame(width: 96, height: 96).clipShape(.rect(cornerRadius: 6))
            }
            .contextMenu { GalleryActionsMenuItems(gallery: gallery, actions: actions, ids: menuIDs, single: menuIDs.count == 1 ? image : nil) }
            .accessibilityElement(children: .combine)
            .accessibilityLabel(image.label)
            .accessibilityAction { gallery.detailID = image.id }
            .accessibilityAction(named: selected ? "Deselect" : "Select") { gallery.click(image.id, modifiers: .command) }
            .accessibilityAction(named: "Quick Look") { gallery.focusID = image.id; actions.quickLook() }
            .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }

    /// Right-clicking inside the selection acts on all of it.
    private var menuIDs: [String] {
        gallery.selected.contains(image.id) ? gallery.targetIDs : [image.id]
    }

    private var caption: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(image.label).font(.ody(10)).lineLimit(1)
            HStack(spacing: 6) {
                if let model = image.model, !model.isEmpty {
                    Text(model).padding(.horizontal, 5).padding(.vertical, 1)
                        .background(.white.opacity(0.15), in: .rect(cornerRadius: 6))
                }
                Text(GalleryFormat.day(image.takenAt ?? image.createdAt))
            }
            .font(.ody(9)).opacity(0.8).lineLimit(1)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 8).padding(.top, 14).padding(.bottom, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(LinearGradient(colors: [.clear, .black.opacity(0.75)], startPoint: .top, endPoint: .bottom))
        .allowsHitTesting(false)
    }

    @ViewBuilder private var cornerButtons: some View {
        if !gallery.selectMode, hover || image.isFavorite {
            HStack(spacing: 4) {
                if hover {
                    overlayButton("arrow.down.to.line", label: "Download", tint: false) { actions.download([image.id]) }
                }
                overlayButton(image.isFavorite ? "heart.fill" : "heart", label: image.isFavorite ? "Unfavorite" : "Favorite",
                              tint: image.isFavorite) { Task { await gallery.toggleFavorite(image.id) } }
            }
            .padding(5)
        }
    }

    private func overlayButton(_ symbol: String, label: String, tint: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 11, weight: .semibold))
                .foregroundStyle(tint ? theme.palette.accent : .white.opacity(0.85))
                .frame(width: 24, height: 24)
                .background(.black.opacity(0.4), in: .circle)
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel(label)
    }
}

/// Pill filter chip (web: .gallery-chip), optionally with a × to clear it.
struct GalleryChip: View {
    @Environment(ThemeStore.self) private var theme
    let title: String
    var active = false
    var label: String? = nil
    var onClear: (() -> Void)? = nil
    let action: () -> Void

    var body: some View {
        let p = theme.palette
        HStack(spacing: 4) {
            Button(action: action) { Text(title).font(.ody(12)) }.buttonStyle(.plain)
                .accessibilityLabel(label ?? title)
            if let onClear {
                Button(action: onClear) { Image(systemName: "xmark").font(.system(size: 9, weight: .bold)) }
                    .buttonStyle(.plain).help("Clear filter").accessibilityLabel("Clear \(title) filter")
            }
        }
        .foregroundStyle(active ? p.accent : p.fg.opacity(0.75))
        .padding(.horizontal, 12).frame(height: 26)
        .background(active ? p.accent.opacity(0.12) : .clear, in: .capsule)
        .overlay(Capsule().stroke(active ? p.accent.opacity(0.6) : p.border))
    }
}

/// A design-system styled dropdown (web: .gallery-sort / .gallery-model-filter selects).
struct GalleryChipMenu<Items: View>: View {
    @Environment(ThemeStore.self) private var theme
    let title: String
    @ViewBuilder var items: Items

    var body: some View {
        let p = theme.palette
        Menu { items } label: {
            HStack(spacing: 4) {
                Text(title).font(.ody(12)).lineLimit(1)
                Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold)).opacity(0.6)
            }
            .foregroundStyle(p.fg)
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(p.tint(6), in: .rect(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(p.border))
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
    }
}

/// Bulk "Actions ▾" dropdown.
struct GalleryActionsMenu: View {
    let gallery: GalleryModel
    let actions: GalleryActions
    let ids: [String]
    let title: String

    var body: some View {
        GalleryChipMenu(title: title) { GalleryActionsMenuItems(gallery: gallery, actions: actions, ids: ids, single: nil) }
    }
}

/// Shared items for the bulk menu and each card's context menu.
struct GalleryActionsMenuItems: View {
    let gallery: GalleryModel
    let actions: GalleryActions
    let ids: [String]
    let single: GalleryImage?

    var body: some View {
        if let single {
            Button("Open") { gallery.detailID = single.id }
            Button("Quick Look") { gallery.focusID = single.id; actions.quickLook() }
            Button("Edit") { actions.edit(single) }
            Divider()
        }
        Button(ids.count > 1 ? "Favorite" : (single?.isFavorite == true ? "Unfavorite" : "Favorite")) {
            Task {
                if let single { await gallery.toggleFavorite(single.id) } else { await gallery.favorite(ids) }
            }
        }
        Button("Add Tag…") { actions.promptTag(ids) }
        Menu("Add to Album") {
            ForEach(gallery.albums) { a in Button(a.name) { Task { await gallery.move(ids, to: a.id) } } }
            if !gallery.albums.isEmpty { Divider() }
            Button("Remove from Album") { Task { await gallery.move(ids, to: nil) } }
        }
        Button(ids.count > 1 ? "Download \(ids.count) as Zip…" : "Download…") { actions.download(ids) }
        Divider()
        Button(ids.count > 1 ? "Delete \(ids.count) Photos…" : "Delete…", role: .destructive) { actions.confirmDelete(ids) }
    }
}

enum GalleryFormat {
    private static let iso = Date.ISO8601FormatStyle().year().month().day()
        .dateTimeSeparator(.standard).time(includingFractionalSeconds: false)

    /// The server sends naive ISO timestamps (`2026-10-06T13:24:00.123456`).
    static func date(_ raw: String?) -> Date? {
        guard let raw, raw.count >= 19 else { return nil }
        return try? iso.parse(String(raw.prefix(19)))
    }

    static func day(_ raw: String?) -> String {
        date(raw)?.formatted(date: .numeric, time: .omitted) ?? ""
    }

    /// "Oct 6, 2026 at 1:24 PM (3 days ago)" (web: _openDetail date row).
    static func full(_ raw: String?) -> String {
        guard let d = date(raw) else { return "Unknown" }
        let rel = d.formatted(.relative(presentation: .named))
        return "\(d.formatted(date: .abbreviated, time: .shortened)) (\(rel))"
    }

    static func bytes(_ n: Int?) -> String? {
        n.map { ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file) }
    }
}
