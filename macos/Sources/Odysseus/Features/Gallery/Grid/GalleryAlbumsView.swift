import OdysseusKit
import SwiftUI

/// Albums tab (web: _renderAlbumsTab): search, New / Upload-folder tiles, album
/// cards with cover, ⋯ menu (upload here, rename, delete) and select-many delete.
struct GalleryAlbumsView: View {
    @Environment(ThemeStore.self) private var theme
    let gallery: GalleryModel
    let actions: GalleryActions
    @State private var search = ""
    @State private var selectMode = false
    @State private var selected: Set<String> = []
    @State private var dropTargeted = false

    private var shown: [GalleryAlbum] {
        let q = search.trimmingCharacters(in: .whitespaces).lowercased()
        return q.isEmpty ? gallery.albums : gallery.albums.filter { $0.name.lowercased().contains(q) }
    }

    var body: some View {
        let p = theme.palette
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                OdyField("Search albums…", text: $search).frame(maxWidth: 320)
                Spacer()
                if selectMode {
                    Text("\(selected.count) selected").font(.ody(11, .semibold))
                    OdyButton("Delete") { actions.confirmDeleteAlbums(Array(selected)) { selected = []; selectMode = false } }
                        .disabled(selected.isEmpty)
                }
                OdyButton(selectMode ? "Cancel" : "Select") {
                    selectMode.toggle()
                    selected = []
                }
            }
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 180), spacing: 12)], spacing: 12) {
                    if !selectMode {
                        actionTile("plus", title: "New album", detail: nil) { actions.promptNewAlbum() }
                        actionTile("square.and.arrow.up", title: "Upload album", detail: "Pick a folder") { actions.uploadFolder() }
                    }
                    ForEach(shown) { album in card(album) }
                }
                .padding(2)
                if gallery.albums.isEmpty {
                    Text("No albums yet. Drop a folder here to make one.").font(.ody(12)).foregroundStyle(p.muted).padding(.top, 20)
                } else if shown.isEmpty {
                    Text("No albums match \"\(search)\".").font(.ody(12)).foregroundStyle(p.muted).padding(.top, 20)
                }
            }
            .overlay {
                if dropTargeted {
                    RoundedRectangle(cornerRadius: 10).stroke(p.accent, style: StrokeStyle(lineWidth: 2, dash: [6]))
                        .allowsHitTesting(false)
                }
            }
            .dropDestination(for: URL.self) { urls, _ in
                gallery.startImport(urls, into: nil)
                return true
            } isTargeted: { dropTargeted = $0 }
        }
        .padding(.horizontal, 20).padding(.top, 12)
    }

    private func card(_ album: GalleryAlbum) -> some View {
        let p = theme.palette
        let isSel = selected.contains(album.id)
        return Button {
            if selectMode {
                if selected.remove(album.id) == nil { selected.insert(album.id) }
            } else {
                gallery.openAlbum(album.id)
            }
        } label: {
            VStack(spacing: 0) {
                Color.clear.aspectRatio(4 / 3, contentMode: .fit)
                    .overlay { cover(album) }
                    .clipped()
                VStack(alignment: .leading, spacing: 2) {
                    Text(album.name).font(.ody(12, .semibold)).lineLimit(1)
                    Text("\(album.count) photo\(album.count == 1 ? "" : "s")").font(.ody(10)).foregroundStyle(p.muted)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
            }
            .foregroundStyle(p.fg)
            .background(p.panel, in: .rect(cornerRadius: 10))
            .clipShape(.rect(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(isSel ? p.accent : p.border, lineWidth: isSel ? 2 : 1))
            .overlay(alignment: .topLeading) {
                if selectMode {
                    Circle().fill(isSel ? p.accent : p.tint(30)).frame(width: 12, height: 12).padding(8)
                }
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .contextMenu { if !selectMode { albumMenu(album) } }
        .overlay(alignment: .topTrailing) {
            if !selectMode {
                Menu { albumMenu(album) } label: {
                    Image(systemName: "ellipsis").font(.system(size: 11, weight: .bold)).foregroundStyle(.white)
                        .frame(width: 24, height: 24).background(.black.opacity(0.4), in: .circle)
                }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                .padding(6).help("Album options").accessibilityLabel("Album options")
            }
        }
    }

    @ViewBuilder private func albumMenu(_ album: GalleryAlbum) -> some View {
        Button("Upload Here…") { actions.upload(into: album.id) }
        Button("Rename…") { actions.promptRenameAlbum(album) }
        Divider()
        Button("Delete…", role: .destructive) { actions.confirmDeleteAlbums([album.id]) {} }
    }

    @ViewBuilder private func cover(_ album: GalleryAlbum) -> some View {
        let p = theme.palette
        // Empty albums show the placeholder even with a stale cover_url (web does the same).
        if let url = album.coverUrl, album.count > 0, let file = url.split(separator: "/").last {
            GalleryThumb(image: GalleryImage(id: "cover-\(album.id)-\(file)", filename: String(file), url: url),
                         client: gallery.client)
        } else {
            ZStack {
                p.tint(5)
                Image(systemName: "square.grid.2x2").font(.system(size: 34, weight: .ultraLight)).foregroundStyle(p.muted)
            }
        }
    }

    private func actionTile(_ symbol: String, title: String, detail: String?, action: @escaping () -> Void) -> some View {
        let p = theme.palette
        return Button(action: action) {
            VStack(spacing: 0) {
                Color.clear.aspectRatio(4 / 3, contentMode: .fit)
                    .overlay { Image(systemName: symbol).font(.system(size: 34, weight: .ultraLight)).foregroundStyle(p.muted) }
                    .background(p.tint(4))
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.ody(12, .semibold))
                    Text(detail ?? " ").font(.ody(10)).foregroundStyle(p.muted)
                }
                .frame(maxWidth: .infinity, alignment: .leading).padding(10)
            }
            .foregroundStyle(p.fg)
            .clipShape(.rect(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(p.border, style: StrokeStyle(lineWidth: 1, dash: [4])))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }
}
