import AppKit
import OdysseusKit
import SwiftUI

/// The Edit tab with nothing open (web: gallery.js `_renderEditorLanding`,
/// `_renderEditorDrafts`): start a blank canvas (custom size or a template), browse
/// photos, or resume a saved project.
struct EditorLandingView: View {
    let client: OdysseusClient
    let open: (EditorModel.Source) -> Void
    let browse: () -> Void
    @Environment(ThemeStore.self) private var theme
    @State private var drafts: LoadState<[EditorDraftSummary]> = .loading
    @State private var search = ""
    @State private var askSize = false
    @State private var width = 1024
    @State private var height = 1024
    @State private var confirmDelete: EditorDraftSummary?

    static let templates: [(w: Int, h: Int, label: String)] = [
        (1024, 1024, "Square HD — 1024 × 1024"), (1920, 1080, "Widescreen — 1920 × 1080"),
        (1080, 1920, "Portrait — 1080 × 1920"), (1080, 1080, "Instagram — 1080 × 1080"),
        (1500, 1050, "Postcard — 1500 × 1050"), (2480, 3508, "A4 (300dpi) — 2480 × 3508"),
        (2550, 3300, "Letter (300dpi) — 2550 × 3300"), (3840, 2160, "4K — 3840 × 2160"),
    ]

    var body: some View {
        let p = theme.palette
        ScrollView {
            VStack(spacing: 14) {
                Image(systemName: "paintbrush.pointed").font(.system(size: 40, weight: .light)).foregroundStyle(p.fg.opacity(0.6))
                HStack(spacing: 6) {
                    Text("Image Editor").font(.odySans(18, .semibold))
                    Text("ALPHA").font(.ody(9, .bold)).foregroundStyle(p.accent)
                        .padding(.horizontal, 5).padding(.vertical, 2).background(p.accent.opacity(0.16), in: .rect(cornerRadius: 4))
                }
                Text("Start a blank canvas, or open a photo from your gallery to edit it.")
                    .font(.ody(12)).foregroundStyle(p.muted)
                HStack(spacing: 8) {
                    OdyButton("New canvas…", prominent: true) { askSize = true }
                    OdyButton("Browse photos", action: browse)
                }
                Menu {
                    ForEach(Self.templates, id: \.label) { t in
                        Button(t.label) { open(.blank(width: t.w, height: t.h, name: "\(t.w)×\(t.h)")) }
                    }
                } label: { Text("Or pick a template…").font(.ody(11)) }
                    .menuStyle(.button).fixedSize()
                projects
            }
            .padding(24)
            .frame(maxWidth: 760)
            .frame(maxWidth: .infinity)
        }
        .task { await load() }
        .sheet(isPresented: $askSize) { sizeSheet }
        .confirmationDialog("Delete \"\(confirmDelete?.name ?? "Untitled")\"?",
                            isPresented: Binding(get: { confirmDelete != nil }, set: { if !$0 { confirmDelete = nil } })) {
            Button("Delete", role: .destructive) {
                if let d = confirmDelete { Task { try? await client.deleteEditorDraft(d.id); await load() } }
            }
        }
    }

    @ViewBuilder private var projects: some View {
        let p = theme.palette
        if case let .loaded(list) = drafts, !list.isEmpty {
            let q = search.trimmingCharacters(in: .whitespaces).lowercased()
            let shown = q.isEmpty ? list : list.filter { ($0.name ?? "").lowercased().contains(q) }
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Saved projects").font(.ody(12, .semibold))
                    Spacer()
                    OdyField("Search projects…", text: $search).frame(width: 200)
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 10)], spacing: 10) {
                    ForEach(shown) { d in card(d) }
                }
            }
            .padding(.top, 10)
            .overlay(alignment: .top) { Rectangle().fill(p.border).frame(height: 1) }
        } else if case .loading = drafts {
            ProgressView().controlSize(.small)
        }
    }

    private func card(_ d: EditorDraftSummary) -> some View {
        let p = theme.palette
        let meta = [d.width.flatMap { w in d.height.map { "\(w)×\($0)" } },
                    d.updatedAt.flatMap { try? Date($0 + (($0.hasSuffix("Z") || $0.contains("+")) ? "" : "Z"), strategy: .iso8601) }
                        .map { $0.formatted(.relative(presentation: .named)) }].compactMap { $0 }.joined(separator: " · ")
        return Button { open(.draft(id: d.id, name: d.name ?? "Untitled")) } label: {
            VStack(alignment: .leading, spacing: 4) {
                ZStack {
                    p.tint(5)
                    if let thumb = d.thumbnail, let img = Self.image(dataURL: thumb) {
                        Image(nsImage: img).resizable().scaledToFit()
                    }
                }
                .frame(height: 110).clipShape(.rect(cornerRadius: 6))
                Text(d.name ?? "Untitled").font(.ody(11, .semibold)).lineLimit(1)
                Text(meta).font(.ody(9)).foregroundStyle(p.muted).lineLimit(1)
            }
            .padding(6)
            .background(p.panel, in: .rect(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(p.border))
            .overlay(alignment: .topTrailing) {
                OdyIconButton(symbol: "xmark", label: "Delete project") { confirmDelete = d }
                    .background(p.panel.opacity(0.85), in: .circle).padding(8)
            }
        }
        .buttonStyle(.plain)
        .help("Resume \(d.name ?? "project")")
    }

    private var sizeSheet: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("New canvas").font(.odySans(14, .semibold)).foregroundStyle(theme.palette.accent)
            HStack(spacing: 8) {
                TextField("Width", value: $width, format: .number.grouping(.never)).textFieldStyle(.roundedBorder).frame(width: 90)
                Text("×").foregroundStyle(theme.palette.muted)
                TextField("Height", value: $height, format: .number.grouping(.never)).textFieldStyle(.roundedBorder).frame(width: 90)
            }
            HStack {
                Spacer()
                OdyButton("Cancel") { askSize = false }.keyboardShortcut(.cancelAction)
                OdyButton("Create", prominent: true) {
                    guard (1...16384).contains(width), (1...16384).contains(height) else { return }
                    askSize = false
                    open(.blank(width: width, height: height, name: "New canvas"))
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 320)
    }

    private func load() async {
        do { drafts = .loaded(try await client.editorDrafts()) } catch { drafts = .failed(AppModel.describe(error)) }
    }

    static func image(dataURL: String) -> NSImage? {
        guard let comma = dataURL.firstIndex(of: ","), let data = Data(base64Encoded: String(dataURL[dataURL.index(after: comma)...]))
        else { return nil }
        return NSImage(data: data)
    }
}
