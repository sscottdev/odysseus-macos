import AppKit
import OdysseusKit
import PDFKit
import SwiftUI

/// PDF pages with their form fields and freeform marks (document.js `_renderPdfPane`):
/// fill fields in place, drop Text / Check / Sign marks, drag and resize them, AI fill
/// from an instruction, and undo. The page images are white paper, so overlays use
/// black ink regardless of theme.
struct PDFPaneView: View {
    @Environment(ThemeStore.self) private var theme
    let editor: DocEditorModel
    @State private var pane: PDFPaneModel?

    var body: some View {
        Group {
            if let pane {
                VStack(spacing: 0) {
                    toolbar(pane)
                    Loadable(state: pane.phase, retry: { Task { await pane.load() } }) { _ in pages(pane) }
                }
                .sheet(item: Binding(get: { pane.signing }, set: { pane.signing = $0 })) { _ in
                    LibSignaturePicker(client: editor.client) { pane.pick($0) }
                }
            } else {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task(id: editor.id) {
            let p = PDFPaneModel(editor: editor)
            pane = p
            await p.load()
        }
    }

    private func toolbar(_ pane: PDFPaneModel) -> some View {
        let p = theme.palette
        return HStack(spacing: 6) {
            mode(pane, .text, "Text", "character.textbox")
            mode(pane, .check, "Check", "checkmark.square")
            mode(pane, .signature, "Sign", "signature")
            Button { Task { await pane.aiFill() } } label: {
                LibToolbarLabel(title: pane.aiBusy ? "Thinking…" : "AI fill", symbol: "sparkles")
            }
            .buttonStyle(.plain).disabled(pane.aiBusy).help("Ask the vision model to fill blanks from an instruction")
            OdyIconButton(symbol: "arrow.uturn.backward", label: "Undo PDF edit") { pane.undo() }
                .disabled(!pane.canUndo)
            Spacer()
            if let note = pane.note {
                Image(systemName: "exclamationmark.triangle").font(.system(size: 11)).foregroundStyle(p.muted).help(note)
            }
            if pane.dropMode != nil {
                Text("Click a page to place").font(.ody(10)).foregroundStyle(p.accent)
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 5)
        .background(p.tint(3))
        .overlay(alignment: .bottom) { Rectangle().fill(p.tint(6)).frame(height: 1) }
    }

    private func mode(_ pane: PDFPaneModel, _ kind: PDFMarkup.Annotation.Kind, _ title: String, _ symbol: String) -> some View {
        Button { pane.dropMode = pane.dropMode == kind ? nil : kind } label: {
            LibToolbarLabel(title: title, symbol: symbol, active: pane.dropMode == kind)
        }
        .buttonStyle(.plain)
        .help(pane.dropMode == kind ? "Stop placing \(title.lowercased()) marks" : "Place \(title.lowercased()) marks: click a page")
    }

    private func pages(_ pane: PDFPaneModel) -> some View {
        ScrollView {
            LazyVStack(spacing: 16) {
                ForEach(pane.pages) { page in
                    PDFPageView(pane: pane, page: page)
                        .frame(maxWidth: 900)
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity)
        }
        .background(theme.palette.tint(6))
    }
}

/// One page: the image, form-field controls at their rects, then the marks.
private struct PDFPageView: View {
    @Environment(ThemeStore.self) private var theme
    let pane: PDFPaneModel
    let page: PDFPaneModel.Page

    var body: some View {
        Group {
            if let img = pane.images[page.id] {
                Image(nsImage: img).resizable().interpolation(.high)
            } else {
                Color.white.overlay { ProgressView().controlSize(.small) }
            }
        }
        .aspectRatio(page.aspect, contentMode: .fit)
        .background(Color.white)
        .shadow(color: .black.opacity(0.3), radius: 8, y: 3)
        .overlay {
            GeometryReader { geo in
                let size = geo.size
                ZStack(alignment: .topLeading) {
                    Color.clear.contentShape(.rect)
                        .onTapGesture(coordinateSpace: .local) { pt in
                            pane.drop(page: page.id, x: pt.x / size.width * 100, y: pt.y / size.height * 100)
                        }
                    ForEach(page.fields) { f in field(f, in: size) }
                    ForEach(pane.annotations.filter { $0.page == page.id }) { a in
                        PDFAnnotationBox(pane: pane, annotation: a, pageSize: size)
                    }
                }
            }
        }
        .onHover { inside in
            if pane.dropMode != nil { if inside { NSCursor.crosshair.push() } else { NSCursor.pop() } }
        }
        .accessibilityLabel("Page \(page.id)")
    }

    @ViewBuilder private func field(_ f: PDFPages.Field, in size: CGSize) -> some View {
        let r = f.rectPx.count == 4 ? f.rectPx : [0, 0, 0, 0]
        let sx = size.width / max(1, page.size.width), sy = size.height / max(1, page.size.height)
        let frame = CGRect(x: r[0] * sx, y: r[1] * sy, width: max(8, (r[2] - r[0]) * sx), height: max(8, (r[3] - r[1]) * sy))
        let font = Font.system(size: max(7, min(14, frame.height * 0.55)))
        let ink = Color.black
        let accent = theme.palette.accent
        Group {
            if f.isSignature {
                Button { pane.signing = .field(f.name) } label: {
                    Group {
                        if let id = pane.signatureID(f), let img = pane.signatures[id] {
                            Image(nsImage: img).resizable().scaledToFit()
                        } else {
                            Text("Sign here").font(.system(size: 10)).foregroundStyle(accent)
                        }
                    }
                    .frame(width: frame.width, height: frame.height)
                    .background(accent.opacity(pane.signatureID(f) == nil ? 0.1 : 0))
                    .overlay(Rectangle().stroke(accent.opacity(0.6), style: StrokeStyle(lineWidth: 1, dash: pane.signatureID(f) == nil ? [3] : [])))
                }
                .buttonStyle(.plain).help(f.label ?? f.name).accessibilityLabel("Signature: \(f.label ?? f.name)")
            } else if f.type == "checkbox" {
                Toggle("", isOn: Binding(get: { pane.checked(f) }, set: { pane.set(f, .checkbox($0)) }))
                    .toggleStyle(.checkbox).labelsHidden()
                    .frame(width: frame.width, height: frame.height)
                    .accessibilityLabel(f.label ?? f.name)
            } else if f.type == "choice", let options = f.options, !options.isEmpty {
                Picker("", selection: Binding(get: { pane.string(f) }, set: { pane.set(f, .choice($0)) })) {
                    Text("—").tag("")
                    ForEach(options, id: \.self) { Text($0).tag($0) }
                }
                .labelsHidden().pickerStyle(.menu).font(font)
                .frame(width: frame.width, height: frame.height)
                .accessibilityLabel(f.label ?? f.name)
            } else {
                TextField("", text: Binding(get: { pane.string(f) }, set: { pane.set(f, .text($0)) }))
                    .textFieldStyle(.plain).font(font).foregroundStyle(ink)
                    .padding(.horizontal, 2)
                    .frame(width: frame.width, height: frame.height)
                    .background(Color.white.opacity(0.85))
                    .overlay(Rectangle().stroke(accent.opacity(0.45)))
                    .help(f.label ?? f.name).accessibilityLabel(f.label ?? f.name)
            }
        }
        .position(x: frame.midX, y: frame.midY)
        if f.isDate, !f.isSignature {
            Button("Today") { pane.set(f, .text(PDFMarkup.today())) }
                .buttonStyle(.plain).font(.system(size: 9)).foregroundStyle(accent)
                .padding(.horizontal, 5).frame(height: min(18, frame.height))
                .background(Color.white, in: .rect(cornerRadius: 3))
                .overlay(RoundedRectangle(cornerRadius: 3).stroke(accent.opacity(0.55)))
                .fixedSize()
                .position(x: frame.maxX + 22, y: frame.midY)
                .help("Set to today's date")
        }
    }
}

/// A freeform mark (document.js `_buildAnnotation`): text box, check or signature,
/// with move / resize / delete handles that show on hover, plus a text menu for line
/// spacing and Today.
private struct PDFAnnotationBox: View {
    @Environment(ThemeStore.self) private var theme
    let pane: PDFPaneModel
    let annotation: PDFMarkup.Annotation
    let pageSize: CGSize
    @State private var hover = false
    @State private var move = CGSize.zero
    @State private var grow = CGSize.zero
    @State private var text = ""

    var body: some View {
        let a = annotation
        let w = max(10, a.w / 100 * pageSize.width + grow.width), h = max(8, a.h / 100 * pageSize.height + grow.height)
        let x = a.x / 100 * pageSize.width + move.width, y = a.y / 100 * pageSize.height + move.height
        let accent = theme.palette.accent
        content(a, w: w, h: h)
            .frame(width: w, height: h, alignment: .topLeading)
            .background(a.kind == .check ? .clear : accent.opacity(0.08))
            .overlay(Rectangle().stroke(accent.opacity(hover ? 0.8 : 0.5), style: StrokeStyle(lineWidth: 1, dash: [3])))
            .overlay(alignment: .topLeading) { if hover { handle("line.3.horizontal", "Drag to move").gesture(moveGesture).offset(x: -9, y: -9) } }
            .overlay(alignment: .topTrailing) {
                if hover { handle("xmark", "Delete annotation").onTapGesture { pane.remove(a.id) }.offset(x: 9, y: -9) }
            }
            .overlay(alignment: .bottomTrailing) { if hover { handle("arrow.up.left.and.arrow.down.right", "Drag to resize").gesture(resizeGesture).offset(x: 9, y: 9) } }
            .overlay(alignment: .bottomLeading) { if hover && a.kind == .text { textMenu.offset(x: -9, y: 9) } }
            .position(x: x + w / 2, y: y + h / 2)
            .onHover { hover = $0 }
            .onAppear { text = a.value }
            .onChange(of: annotation.value) { _, v in if v != text { text = v } }
    }

    @ViewBuilder private func content(_ a: PDFMarkup.Annotation, w: CGFloat, h: CGFloat) -> some View {
        switch a.kind {
        case .check:
            Text("✓").font(.system(size: h * 0.85, weight: .bold)).foregroundStyle(.black)
                .frame(width: w, height: h)
        case .signature:
            Button { pane.signing = .annotation(a.id) } label: {
                Group {
                    if let id = a.signatureID, let img = pane.signatures[id] {
                        Image(nsImage: img).resizable().scaledToFit()
                    } else {
                        Text("Sign here").font(.system(size: 10)).foregroundStyle(theme.palette.accent)
                    }
                }
                .frame(width: w, height: h).contentShape(.rect)
            }
            .buttonStyle(.plain).accessibilityLabel("Signature mark")
        case .text:
            let size = max(6, pageSize.height * 0.015)
            TextField("", text: $text, axis: .vertical)
                .textFieldStyle(.plain)
                .font(.system(size: size))
                .lineSpacing(max(0, (a.lineHeight - 1) * size))
                .foregroundStyle(.black)
                .padding(.horizontal, 3).padding(.vertical, 1)
                .onChange(of: text) { _, v in if v != annotation.value { pane.update(a.id) { $0.value = v } } }
                .accessibilityLabel("Text mark")
        }
    }

    private func handle(_ symbol: String, _ label: String) -> some View {
        Image(systemName: symbol).font(.system(size: 8, weight: .bold)).foregroundStyle(theme.palette.accent)
            .frame(width: 16, height: 16)
            .background(Color.white, in: .circle)
            .overlay(Circle().stroke(theme.palette.accent.opacity(0.7)))
            .contentShape(.circle)
            .help(label).accessibilityLabel(label)
    }

    private var moveGesture: some Gesture {
        DragGesture(minimumDistance: 1)
            .onChanged { move = $0.translation }
            .onEnded { v in
                let dx = v.translation.width / pageSize.width * 100, dy = v.translation.height / pageSize.height * 100
                pane.update(annotation.id, snapshot: true) { a in
                    a.x = min(max(0, a.x + dx), 100 - a.w)
                    a.y = min(max(0, a.y + dy), 100 - a.h)
                }
                move = .zero
            }
    }

    private var resizeGesture: some Gesture {
        DragGesture(minimumDistance: 1)
            .onChanged { grow = $0.translation }
            .onEnded { v in
                let dw = v.translation.width / pageSize.width * 100, dh = v.translation.height / pageSize.height * 100
                pane.update(annotation.id, snapshot: true) { a in
                    a.w = min(max(0.5, a.w + dw), 100 - a.x)
                    a.h = min(max(0.3, a.h + dh), 100 - a.y)
                }
                grow = .zero
            }
    }

    private var textMenu: some View {
        Menu {
            Section("Line spacing") {
                ForEach([1.0, 1.15, 1.3, 1.5, 1.6, 2.0], id: \.self) { lh in
                    Button {
                        pane.setLineHeight(lh)
                    } label: {
                        if abs(annotation.lineHeight - lh) < 0.01 { Label(String(format: "%.2f", lh), systemImage: "checkmark") }
                        else { Text(String(format: "%.2f", lh)) }
                    }
                }
            }
            Button("Today") { text = PDFMarkup.today() }
        } label: {
            Image(systemName: "ellipsis").font(.system(size: 8, weight: .bold))
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        .foregroundStyle(theme.palette.accent)
        .frame(width: 16, height: 16)
        .background(Color.white, in: .circle)
        .overlay(Circle().stroke(theme.palette.accent.opacity(0.7)))
        .help("Text annotation options").accessibilityLabel("Text annotation options")
    }
}

// MARK: - Filled PDF preview (GET /api/document/{id}/render-pdf, shown with PDFKit)

struct PDFFilledPreview: View {
    @Environment(ThemeStore.self) private var theme
    @Environment(\.dismiss) private var dismiss
    let editor: DocEditorModel
    @State private var phase: LoadState<PDFDocument> = .loading

    var body: some View {
        let p = theme.palette
        VStack(spacing: 0) {
            HStack {
                Text("Filled PDF · \(editor.title)").font(.odySans(14, .semibold)).foregroundStyle(p.accent)
                Spacer()
                OdyIconButton(symbol: "xmark", label: "Close") { dismiss() }
            }
            .padding(.horizontal, 14).frame(height: 40)
            Rectangle().fill(p.tint(8)).frame(height: 1)
            Loadable(state: phase, retry: { Task { await load() } }) { doc in PDFKitView(document: doc) }
        }
        .frame(minWidth: 640, idealWidth: 760, minHeight: 600, idealHeight: 820)
        .background(p.panel)
        .task { await load() }
    }

    private func load() async {
        phase = .loading
        do {
            let data = try await editor.client.renderFilledPDF(docID: editor.id)
            if let doc = PDFDocument(data: data) { phase = .loaded(doc) } else { phase = .failed("The server didn't return a PDF") }
        } catch { phase = .failed(AppModel.describe(error)) }
    }
}

struct PDFKitView: NSViewRepresentable {
    let document: PDFDocument

    func makeNSView(context: Context) -> PDFView {
        let v = PDFView()
        v.autoScales = true
        v.displayMode = .singlePageContinuous
        v.document = document
        return v
    }

    func updateNSView(_ v: PDFView, context: Context) {
        if v.document !== document { v.document = document }
    }
}

/// A read-only PDF: the filled render (`render-pdf`, needs PyMuPDF), else the
/// uploaded original, else the doc's extracted text.
struct LibPDFPreview: View {
    let client: OdysseusClient
    let docID: String
    let content: String
    @State private var phase: LoadState<PDFDocument?> = .loading

    var body: some View {
        Group {
            switch phase {
            case .loading: ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
            case let .loaded(doc?): PDFKitView(document: doc)
            default:
                ScrollView {
                    MarkdownView(LibraryCard.stripMarkers(content)).padding(10)
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                }
            }
        }
        .task(id: docID) {
            if let d = try? await client.renderFilledPDF(docID: docID), let doc = PDFDocument(data: d) { phase = .loaded(doc); return }
            if let up = PDFMarkup.sourceUploadID(content), let d = try? await client.uploadedFile(id: up),
               let doc = PDFDocument(data: d) { phase = .loaded(doc); return }
            phase = .loaded(nil)
        }
    }
}
