import AVKit
import OdysseusKit
import SwiftUI

/// One photo with its metadata (web: _openDetail / #gallery-detail): header actions,
/// prev/next + rotate over the image, and the sidebar with name, prompt, dates,
/// dimensions, camera, location, source, session, tags and album.
struct GalleryDetailView: View {
    @Environment(ThemeStore.self) private var theme
    @Bindable var gallery: GalleryModel
    let image: GalleryImage
    let actions: GalleryActions
    let openChat: (String) -> Void
    @State private var name = ""
    @State private var newTag = ""
    @State private var busy: String?
    @State private var player: AVPlayer?
    @FocusState private var focused: Bool

    private var index: Int? { gallery.items.firstIndex { $0.id == image.id } }

    var body: some View {
        VStack(spacing: 0) {
            header
            Rectangle().fill(theme.palette.tint(8)).frame(height: 1)
            HStack(spacing: 0) {
                stage
                Rectangle().fill(theme.palette.tint(8)).frame(width: 1)
                ScrollView { sidebar.padding(16) }.frame(width: 260)
            }
        }
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .onAppear { focused = true }
        .onKeyPress(.leftArrow) { step(-1); return .handled }
        .onKeyPress(.rightArrow) { step(1); return .handled }
        .onKeyPress(.escape) { gallery.detailID = nil; return .handled }
        .onKeyPress(.space) { actions.quickLook(); return .handled }
        .onKeyPress("e") { actions.edit(image); return .handled }
        .task(id: image.id) {
            name = image.prompt ?? ""
            gallery.focusID = image.id
            player = image.isVideo ? AVPlayer(playerItem: AVPlayerItem(asset: GalleryFiles.asset(gallery.client.url(image.url)))) : nil
        }
    }

    private func step(_ d: Int) {
        guard let i = index, gallery.items.indices.contains(i + d) else { return }
        gallery.detailID = gallery.items[i + d].id
        if i + d >= gallery.items.count - 2 { Task { await gallery.loadMore() } }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 8) {
            OdyButton("← Back") { gallery.detailID = nil }
            Spacer()
            OdyButton("Edit") { actions.edit(image) }.help("Edit (E)")
            if let session = image.sessionId {
                OdyButton("Open chat") { openChat(session) }.help("Open the chat that made this image")
            } else if !image.isVideo {
                OdyButton("Discuss") { actions.discuss(image) }.help("Start a new chat with this photo")
            }
            OdyIconButton(symbol: image.isFavorite ? "heart.fill" : "heart",
                          label: image.isFavorite ? "Unfavorite" : "Favorite", tinted: image.isFavorite) {
                Task { await gallery.toggleFavorite(image.id) }
            }
            Menu {
                Button("Quick Look") { actions.quickLook() }
                Button(image.aiTagList.isEmpty ? "AI Tag" : "Clear AI Tags") {
                    Task {
                        busy = image.aiTagList.isEmpty ? "AI tagging…" : "Clearing…"
                        await gallery.toggleAITags(image)
                        busy = nil
                    }
                }
                Button("Download…") { actions.download([image.id]) }
                if image.albumId != nil {
                    Button("Set as Album Cover") { Task { await gallery.setCover(image) } }
                }
                Divider()
                Button("Delete…", role: .destructive) { actions.confirmDelete([image.id]) }
            } label: {
                Image(systemName: "ellipsis").font(.system(size: 12, weight: .medium)).frame(width: 26, height: 26)
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            .foregroundStyle(theme.palette.fg.opacity(0.7))
            .help("Photo actions").accessibilityLabel("Photo actions")
        }
        .padding(.horizontal, 16).frame(height: 44)
    }

    // MARK: Image stage

    private var stage: some View {
        let p = theme.palette
        return ZStack {
            p.codeBg.opacity(0.4)
            Group {
                if image.isVideo {
                    VideoPlayer(player: player)
                } else {
                    GalleryThumb(image: image, client: gallery.client, maxPixel: 2400, fill: false)
                        .onTapGesture(count: 2) { actions.quickLook() }
                }
            }
            .padding(48)
            .draggable(GalleryDragItem(image: image, client: gallery.client))
            HStack {
                navButton("chevron.left", label: "Previous", enabled: (index ?? 0) > 0) { step(-1) }
                Spacer()
                navButton("chevron.right", label: "Next", enabled: (index ?? .max) < gallery.items.count - 1) { step(1) }
            }
            .padding(.horizontal, 8)
            if !image.isVideo {
                HStack(spacing: 4) {
                    OdyIconButton(symbol: "rotate.left", label: "Rotate 90° counter-clockwise") { rotate(-90) }
                    OdyIconButton(symbol: "rotate.right", label: "Rotate 90° clockwise") { rotate(90) }
                }
                .padding(8).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
            }
            if let busy {
                VStack(spacing: 8) {
                    ProgressView().controlSize(.regular)
                    Text(busy).font(.ody(11)).foregroundStyle(p.muted)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(p.bg.opacity(0.55))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func rotate(_ angle: Int) {
        Task {
            busy = "Rotating…"
            await gallery.rotate(image.id, by: angle)
            busy = nil
        }
    }

    private func navButton(_ symbol: String, label: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 18, weight: .semibold))
                .foregroundStyle(theme.palette.fg)
                .frame(width: 34, height: 34)
                .background(theme.palette.panel.opacity(0.7), in: .circle)
        }
        .buttonStyle(.plain)
        .opacity(enabled ? 1 : 0.25)
        .disabled(!enabled)
        .help("\(label) (\(symbol == "chevron.left" ? "←" : "→"))")
        .accessibilityLabel(label)
    }

    // MARK: Sidebar

    @ViewBuilder private var sidebar: some View {
        VStack(alignment: .leading, spacing: 14) {
            section("Name") {
                OdyField("Untitled photo (⏎ to save)", text: $name)
                    .onSubmit { Task { await gallery.rename(image.id, to: name) } }
            }
            if let caption = image.caption, !caption.isEmpty { section("OCR Caption") { value(caption) } }
            if let prompt = image.prompt, !prompt.isEmpty, image.model != "imported" {
                section("Prompt") { value(prompt).textSelection(.enabled) }
            }
            section("Date") { value(GalleryFormat.full(image.takenAt ?? image.createdAt)) }
            if let edited = editedDate { section("Edited") { value(edited) } }
            section("Dimensions") { value(dimensions) }
            if let camera = image.camera { section("Camera") { value(camera) } }
            if let gps = image.gps, let lat = gps.lat, let lng = gps.lng { section("Location") { value("\(lat), \(lng)").textSelection(.enabled) } }
            if let model = image.model, !model.isEmpty { section("Source") { value(model) } }
            if let session = image.sessionName { section("Session") { value(session) } }
            if !image.aiTagList.isEmpty {
                section("AI Tags") {
                    GalleryFlow(spacing: 4) {
                        ForEach(image.aiTagList, id: \.self) { tag in
                            GalleryChip(title: "✦ \(tag)", label: "Filter to \(tag)") { gallery.addTagFilter(tag) }
                        }
                    }
                }
            }
            section("Tags") {
                GalleryFlow(spacing: 4) {
                    ForEach(image.userTagList, id: \.self) { tag in
                        GalleryChip(title: tag, label: "Filter to \(tag)",
                                    onClear: { Task { await gallery.removeTag(tag, from: image.id) } }) {
                            gallery.addTagFilter(tag)
                        }
                    }
                }
                OdyField("Add a tag (⏎)", text: $newTag)
                    .onSubmit {
                        let raw = newTag
                        newTag = ""
                        Task { await gallery.addTags(raw, to: [image.id]) }
                    }
            }
            section("Album") {
                GalleryChipMenu(title: gallery.albums.first { $0.id == image.albumId }?.name ?? "None") {
                    Button("None") { Task { await gallery.move([image.id], to: nil) } }
                    ForEach(gallery.albums) { a in Button(a.name) { Task { await gallery.move([image.id], to: a.id) } } }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var dimensions: String {
        let dims = image.width.flatMap { w in image.height.map { "\(w) × \($0)" } } ?? image.size ?? "Unknown"
        return GalleryFormat.bytes(image.fileSize).map { "\(dims) (\($0))" } ?? dims
    }

    /// Only when meaningfully later than creation (>10s), like the web.
    private var editedDate: String? {
        guard let u = GalleryFormat.date(image.updatedAt), let c = GalleryFormat.date(image.createdAt),
              u.timeIntervalSince(c) > 10 else { return nil }
        return GalleryFormat.full(image.updatedAt)
    }

    private func section(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            SectionHeader(title)
            content()
        }
    }

    private func value(_ text: String) -> some View {
        Text(text).font(.ody(12)).foregroundStyle(theme.palette.fg).fixedSize(horizontal: false, vertical: true)
    }
}

/// Wrapping row of chips.
struct GalleryFlow: Layout {
    var spacing: CGFloat = 4

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(width: proposal.width ?? .infinity, subviews)
        return CGSize(width: proposal.width ?? rows.width, height: rows.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (i, origin) in arrange(width: bounds.width, subviews).origins.enumerated() {
            subviews[i].place(at: CGPoint(x: bounds.minX + origin.x, y: bounds.minY + origin.y), proposal: .unspecified)
        }
    }

    private func arrange(width: CGFloat, _ subviews: Subviews) -> (origins: [CGPoint], width: CGFloat, height: CGFloat) {
        var origins: [CGPoint] = []
        var x: CGFloat = 0, y: CGFloat = 0, rowH: CGFloat = 0, maxW: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width {
                x = 0
                y += rowH + spacing
                rowH = 0
            }
            origins.append(CGPoint(x: x, y: y))
            x += size.width + spacing
            rowH = max(rowH, size.height)
            maxW = max(maxW, x - spacing)
        }
        return (origins, maxW, subviews.isEmpty ? 0 : y + rowH)
    }
}
