import OdysseusKit
import SwiftUI

/// One document card (documentLibrary.js libraryCreateCard / libraryExpandCard):
/// type icon + title + version badge, "session · type · time" meta, ⋯ menu;
/// click expands an inline preview with Delete / Archive / Clone / Open.
struct LibraryCard: View {
    @Environment(ThemeStore.self) private var theme
    let store: LibraryStore
    let doc: LibraryDocument
    let model: AppModel
    let expanded: Bool
    @State private var hover = false

    var body: some View {
        let p = theme.palette
        let selected = store.selecting && store.selected.contains(doc.id)
        let fill: Color = selected ? p.accent.opacity(0.1) : (hover ? p.tint(6) : p.tint(3))
        let edge: Color = selected ? p.accent.opacity(0.6) : p.border.opacity(0.8)
        let label: String = "\(doc.displayTitle), \(meta)"
        cardContent(selected)
        .padding(10)
        .frame(maxWidth: .infinity, maxHeight: expanded ? .infinity : nil, alignment: .topLeading)
        .background(fill, in: .rect(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(edge))
        .contentShape(.rect)
        .onHover { hover = $0 }
        .onTapGesture(count: 2) { if !store.selecting { store.open(doc) } }
        .onTapGesture(perform: tap)
        .contextMenu { menuItems }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(label)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { tap() }
        .accessibilityAction(named: "Open") { store.open(doc) }
    }

    private func cardContent(_ selected: Bool) -> some View {
        let p = theme.palette
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 8) {
                if store.selecting {
                    Image(systemName: selected ? "checkmark.square.fill" : "square")
                        .font(.system(size: 13)).foregroundStyle(selected ? p.accent : p.muted).padding(.top, 2)
                }
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Image(systemName: LibIcon.symbol(doc.language)).font(.system(size: 10)).foregroundStyle(p.muted)
                        Text(highlighted(doc.displayTitle)).font(.ody(12, .semibold)).lineLimit(1)
                        Text("v\(doc.versionCount ?? 1)").font(.ody(9))
                            .foregroundStyle(p.accent)
                            .padding(.horizontal, 6).padding(.vertical, 1)
                            .background(p.accent.opacity(0.15), in: .capsule)
                            .overlay(Capsule().stroke(p.accent.opacity(0.4)))
                        Spacer(minLength: 4)
                        if expanded { Image(systemName: "chevron.up").font(.system(size: 10)).foregroundStyle(p.muted) }
                    }
                    Text(meta).font(.ody(10)).foregroundStyle(p.muted).lineLimit(1)
                }
                if !store.selecting { menu }
            }
            if store.grid && !expanded, let preview = doc.preview.map(Self.stripMarkers), !preview.isEmpty {
                Text(highlighted(String(preview.prefix(220)))).font(.ody(10)).foregroundStyle(p.fg.opacity(0.6))
                    .lineLimit(5).frame(maxWidth: .infinity, alignment: .topLeading)
            }
            if expanded { expandedBody }
        }
    }

    private func tap() {
        if store.selecting { store.toggleSelected(doc.id) } else { Task { await store.toggleExpand(doc) } }
    }

    private var meta: String {
        var parts: [String] = []
        if let s = doc.sessionName, !s.isEmpty { parts.append(s) }
        if doc.displayLanguage != "text" { parts.append(doc.displayLanguage) }
        parts.append(LibraryDocument.relativeTime(doc.updated))
        return parts.joined(separator: " · ")
    }

    /// documentLibrary.js `_hlSearch`: mark each search term.
    private func highlighted(_ text: String) -> AttributedString {
        var a = AttributedString(text)
        let p = theme.palette
        for term in store.search.split(separator: " ") where term.count > 1 {
            var start = a.startIndex
            while let r = a[start...].range(of: term, options: .caseInsensitive) {
                a[r].backgroundColor = p.accent.opacity(0.3)
                start = r.upperBound
            }
        }
        return a
    }

    private var menu: some View {
        Menu { menuItems } label: {
            Image(systemName: "ellipsis").rotationEffect(.degrees(90))
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(theme.palette.fg.opacity(hover ? 0.8 : 0.45))
                .frame(width: 22, height: 22).contentShape(.rect)
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        .help("Actions").accessibilityLabel("Actions")
    }

    @ViewBuilder private var menuItems: some View {
        Button("Open", systemImage: "arrow.up.forward.square") { store.open(doc) }
        Button("Clone", systemImage: "plus.square.on.square") { Task { await store.duplicate(doc) } }
        Button("Rename…", systemImage: "pencil") { store.renaming = doc }
        DocumentExportMenu(model: model, documentID: doc.id)
        Button(store.archived ? "Restore" : "Archive", systemImage: store.archived ? "arrow.uturn.backward" : "archivebox") {
            Task { await store.setArchived([doc.id], !store.archived) }
        }
        Divider()
        Button("Select", systemImage: "checkmark.circle") { store.selecting = true; store.selected.insert(doc.id) }
        Button("Delete", systemImage: "trash", role: .destructive) { store.confirmDelete = [doc.id] }
    }

    // MARK: Expanded preview

    @ViewBuilder private var expandedBody: some View {
        let p = theme.palette
        let content = store.expandedContent[doc.id]
        Group {
            if let content, LibraryDocument.isPDFBacked(content) {
                // documentLibrary.js libraryExpandCard: PDFs show the rendered PDF.
                LibPDFPreview(client: store.client, docID: doc.id, content: content)
                    .clipShape(.rect(cornerRadius: 6))
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(p.border))
            } else if let content {
                ScrollView {
                    Group {
                        if doc.displayLanguage == "markdown" || doc.displayLanguage == "pdf" {
                            MarkdownView(LibraryDocument.isPDFBacked(content) ? Self.stripMarkers(content) : content)
                        } else {
                            Text(content).font(.ody(11)).textSelection(.enabled)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .topLeading).padding(10)
                }
                .background(p.bg, in: .rect(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(p.border))
            } else {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(maxHeight: .infinity)
        HStack(spacing: 6) {
            actionButton("Delete", "trash", danger: true) { store.confirmDelete = [doc.id] }
            actionButton(store.archived ? "Restore" : "Archive", store.archived ? "arrow.uturn.backward" : "archivebox") {
                Task { await store.setArchived([doc.id], !store.archived) }
            }
            Spacer()
            actionButton("Clone", "plus.square.on.square") { Task { await store.duplicate(doc) } }
            actionButton("Open", "arrow.right") { store.open(doc) }
        }
    }

    private func actionButton(_ title: String, _ symbol: String, danger: Bool = false, action: @escaping () -> Void) -> some View {
        let p = theme.palette
        return Button(action: action) {
            Label(title, systemImage: symbol).font(.ody(10))
                .padding(.horizontal, 8).padding(.vertical, 4)
                .foregroundStyle(danger ? p.accent : p.fg.opacity(0.75))
                .overlay(RoundedRectangle(cornerRadius: 4).stroke(danger ? p.accent.opacity(0.7) : p.border))
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }

    /// PDF wrappers carry HTML comment markers the preview shouldn't show.
    static func stripMarkers(_ s: String) -> String {
        s.replacingOccurrences(of: #"<!--[\s\S]*?-->\n?"#, with: "", options: .regularExpression)
    }
}
