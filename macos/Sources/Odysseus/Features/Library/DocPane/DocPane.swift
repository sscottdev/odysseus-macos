import OdysseusKit
import SwiftUI

extension AppModel {
    /// The document pane beside the chat (web: static/js/document.js doc panel).
    /// One per AppModel, made on first use, so the chat and the library share it.
    var docPane: DocPaneModel { DocPaneModel.shared(for: self) }
}

/// The doc panel's state: the session's doc tabs, which one is showing, the
/// document the agent is streaming, and every open editor so `doc_*` stream
/// events reach them (replacing the editor's old polling).
@MainActor @Observable
final class DocPaneModel {
    /// A document the agent is writing right now (`doc_stream_open` / `_delta`).
    struct Stream: Equatable {
        var title: String
        var language: String
        var content = ""
    }

    private struct WeakEditor { weak var editor: DocEditorModel? }

    let client: OdysseusClient
    var isOpen = false { didSet { if let sessionID { UserDefaults.standard.set(isOpen, forKey: Self.openKey(sessionID)) } } }
    var tabs: [LibraryDocument] = []
    var activeID: String?
    var stream: Stream?
    private(set) var sessionID: String?
    @ObservationIgnored private var editors: [WeakEditor] = []

    private static var instances: [ObjectIdentifier: DocPaneModel] = [:]

    static func shared(for model: AppModel) -> DocPaneModel {
        if let p = instances[ObjectIdentifier(model)] { return p }
        let p = DocPaneModel(client: model.client)
        instances[ObjectIdentifier(model)] = p
        // Chat's document cards open the exact doc beside the chat.
        model.chat.openDocument = { [weak p, weak model] id in
            p?.open(id: id)
            model?.feature = .chat
        }
        return p
    }

    init(client: OdysseusClient) { self.client = client }

    nonisolated static func openKey(_ sessionID: String) -> String { "odysseus-doc-open-" + sessionID }

    var active: LibraryDocument? { tabs.first { $0.id == activeID } }

    // MARK: Editors

    func register(_ e: DocEditorModel) {
        editors.removeAll { $0.editor == nil || $0.editor === e }
        editors.append(WeakEditor(editor: e))
    }

    func editors(for id: String) -> [DocEditorModel] {
        editors.compactMap(\.editor).filter { $0.id == id }
    }

    // MARK: Chat stream events (chat.js:3745-3806)

    /// Feed every chat event of the visible session here. Returns true for document
    /// events, which the transcript doesn't need to render.
    @discardableResult
    func handle(_ event: ChatEvent) -> Bool {
        guard let e = DocStreamEvent(event) else { return false }
        switch e {
        case let .open(title, language):
            stream = Stream(title: title.isEmpty ? (active?.displayTitle ?? "") : title, language: language)
            isOpen = true
        case let .delta(content):
            if stream == nil { stream = Stream(title: active?.displayTitle ?? "", language: "") }
            stream?.content = content
        case let .update(u):
            let streamed = stream != nil
            stream = nil
            apply(u, streamed: streamed)
        case let .suggestions(docID, list):
            guard let id = docID ?? activeID, !list.isEmpty else { return true }
            let live = editors(for: id)
            if live.isEmpty { DocEditorModel.storeSuggestions(list, for: id) } else { live.forEach { $0.addSuggestions(list) } }
            open(id: id)
        }
        return true
    }

    /// doc_update: the server saved it. Open (or focus) its tab and hand the new text
    /// to any live editor, which decides between applying it and the diff review.
    func apply(_ u: DocUpdate, streamed: Bool) {
        open(id: u.docID, title: u.title.isEmpty ? nil : u.title, language: u.language.isEmpty ? nil : u.language)
        for e in editors(for: u.docID) { e.applyRemote(u, streamed: streamed) }
    }

    // MARK: Tabs

    func open(id: String, title: String? = nil, language: String? = nil) {
        if let i = tabs.firstIndex(where: { $0.id == id }) {
            if let title { tabs[i].title = title }
            if let language { tabs[i].language = language }
        } else {
            var d = LibraryDocument(id: id, title: title, language: language)
            d.sessionId = sessionID
            tabs.append(d)
        }
        activeID = id
        isOpen = true
    }

    func close(_ id: String) {
        guard let i = tabs.firstIndex(where: { $0.id == id }) else { return }
        tabs.remove(at: i)
        if activeID == id { activeID = tabs.isEmpty ? nil : tabs[min(i, tabs.count - 1)].id }
    }

    func retitle(_ id: String, _ title: String) {
        if let i = tabs.firstIndex(where: { $0.id == id }), tabs[i].title != title { tabs[i].title = title }
    }

    func toggle() { isOpen.toggle() }

    /// A blank markdown doc in this chat (document.js newDocument).
    func newDocument() async {
        guard let d = try? await client.createDocument(title: "Untitled", language: "markdown", content: "", sessionID: sessionID)
        else { return }
        open(id: d.id, title: d.displayTitle, language: d.language)
    }

    func delete(_ id: String) async {
        guard confirm("Delete this document?", button: "Delete", destructive: true) else { return }
        if (try? await client.deleteDocument(id: id)) != nil { close(id) }
    }

    /// The session's active docs become the tabs (document.js loadSessionDocs);
    /// session-less docs (email drafts, library docs) stay. The pane reopens only
    /// if it was open when this chat was last shown.
    func loadSession(_ id: String?) async {
        guard id != sessionID || tabs.isEmpty else { return }
        // A brand-new chat getting its id keeps the pane as it was (the agent may be writing).
        let carryOpen = sessionID == nil && isOpen
        sessionID = id
        stream = nil
        tabs.removeAll { $0.sessionId != nil }
        activeID = tabs.first?.id
        guard let id else { isOpen = false; return }
        let docs = ((try? await client.sessionDocuments(sessionID: id)) ?? []).filter { $0.isActive != false }
        guard sessionID == id else { return }
        tabs.insert(contentsOf: docs.filter { d in !tabs.contains { $0.id == d.id } }, at: 0)
        activeID = docs.first?.id ?? activeID
        isOpen = carryOpen || (!tabs.isEmpty && UserDefaults.standard.bool(forKey: Self.openKey(id)))
    }

    /// For the chat request: flush the open doc and name it as `active_doc_id`
    /// (chat.js:1847-1858), so the agent sees the latest text.
    func activeDocForSend() async -> String? {
        guard isOpen, let id = activeID else { return nil }
        for e in editors(for: id) { await e.save() }
        return id
    }
}

// MARK: - Views

extension View {
    /// Hosts the doc pane to the right of the chat in a resizable split.
    func docPane(_ model: AppModel) -> some View { modifier(DocPaneSplit(model: model)) }
}

private struct DocPaneSplit: ViewModifier {
    let model: AppModel

    func body(content: Content) -> some View {
        let pane = model.docPane
        HSplitView {
            content.frame(minWidth: 360, maxWidth: .infinity, maxHeight: .infinity)
            if pane.isOpen {
                DocPaneView(model: model)
                    .frame(minWidth: 340, idealWidth: 520, maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task(id: model.selectedSessionID) { await pane.loadSession(model.selectedSessionID) }
    }
}

/// Chat toolbar button: shows / hides the pane, with the open-doc count.
struct DocPaneToggle: View {
    @Environment(ThemeStore.self) private var theme
    let model: AppModel

    var body: some View {
        let pane = model.docPane
        let p = theme.palette
        Button { pane.toggle() } label: {
            HStack(spacing: 3) {
                Image(systemName: pane.isOpen ? "doc.text.fill" : "doc.text").font(.system(size: 12))
                if !pane.tabs.isEmpty { Text("\(pane.tabs.count)").font(.ody(10, .semibold)) }
            }
            .foregroundStyle(pane.isOpen || pane.stream != nil ? p.accent : p.fg.opacity(0.7))
            .frame(minWidth: 26, minHeight: 26).contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help(pane.isOpen ? "Hide document" : "Show document")
        .accessibilityLabel(pane.isOpen ? "Hide document" : "Show document")
        .keyboardShortcut("d", modifiers: [.command, .shift])
    }
}

/// The doc panel (document.js openPanel / renderTabs): tab strip, the editor for
/// the active tab, or the text the agent is writing.
struct DocPaneView: View {
    @Environment(ThemeStore.self) private var theme
    let model: AppModel

    var body: some View {
        let pane = model.docPane
        let p = theme.palette
        VStack(spacing: 0) {
            tabStrip(pane)
            if let s = pane.stream {
                DocStreamView(stream: s)
            } else if let id = pane.activeID {
                DocumentEditorView(model: model, documentID: id,
                                   onTitle: { pane.retitle(id, $0) },
                                   onDeleted: { Task { await pane.delete(id) } })
                    .id(id)
            } else {
                VStack(spacing: 10) {
                    EmptyState(symbol: "doc.text", title: "No document",
                               detail: "Ask the agent to write one, or start a blank one.")
                        .frame(maxHeight: 150)
                    OdyButton("New document", prominent: true) { Task { await pane.newDocument() } }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(p.bg)
    }

    private func tabStrip(_ pane: DocPaneModel) -> some View {
        let p = theme.palette
        return HStack(spacing: 4) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    ForEach(pane.tabs) { d in tab(pane, d) }
                    if let s = pane.stream, !pane.tabs.contains(where: { $0.displayTitle == s.title }) {
                        Label(s.title.isEmpty ? "New document" : s.title, systemImage: "pencil.line")
                            .font(.ody(11, .semibold)).foregroundStyle(p.accent)
                            .padding(.horizontal, 9).padding(.vertical, 4)
                    }
                }
                .padding(.vertical, 6)
            }
            OdyIconButton(symbol: "plus", label: "New document") { Task { await pane.newDocument() } }
            OdyIconButton(symbol: "sidebar.right", label: "Hide document pane") { pane.isOpen = false }
        }
        .padding(.horizontal, 8)
        .background(p.tint(3))
        .overlay(alignment: .bottom) { Rectangle().fill(p.tint(8)).frame(height: 1) }
    }

    private func tab(_ pane: DocPaneModel, _ d: LibraryDocument) -> some View {
        let p = theme.palette
        let active = pane.activeID == d.id && pane.stream == nil
        return HStack(spacing: 5) {
            Image(systemName: LibIcon.symbol(d.language)).font(.system(size: 10))
            Text(d.displayTitle).font(.ody(11, active ? .semibold : .regular)).lineLimit(1).frame(maxWidth: 160)
            Button { pane.close(d.id) } label: { Image(systemName: "xmark").font(.system(size: 8, weight: .bold)) }
                .buttonStyle(.plain).foregroundStyle(p.muted).accessibilityLabel("Close \(d.displayTitle)").help("Close tab")
        }
        .foregroundStyle(active ? p.accent : p.fg.opacity(0.75))
        .padding(.horizontal, 9).padding(.vertical, 4)
        .background(active ? p.accent.opacity(0.12) : .clear, in: .rect(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(active ? p.accent.opacity(0.45) : p.border.opacity(0.6)))
        .contentShape(.rect)
        .onTapGesture { pane.activeID = d.id }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { pane.activeID = d.id }
    }
}

/// The text arriving while the agent writes (document.js streamDocDelta): read-only,
/// following the end, with the web's blinking caret as a pulsing dot.
private struct DocStreamView: View {
    @Environment(ThemeStore.self) private var theme
    let stream: DocPaneModel.Stream

    var body: some View {
        let p = theme.palette
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                ProgressView().controlSize(.mini)
                Text("Writing \(stream.title.isEmpty ? "document" : "“\(stream.title)”")…").font(.ody(11)).foregroundStyle(p.accent)
                Spacer()
                if !stream.language.isEmpty { Text(stream.language).font(.ody(10)).foregroundStyle(p.muted) }
            }
            .padding(.horizontal, 14).frame(height: 36)
            .overlay(alignment: .bottom) { Rectangle().fill(p.tint(8)).frame(height: 1) }
            ScrollView {
                Text(stream.content).font(.ody(12)).foregroundStyle(p.fg)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(14)
                    .textSelection(.enabled)
            }
            .defaultScrollAnchor(.bottom)
        }
    }
}
