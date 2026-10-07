import AppKit
import OdysseusKit
import SwiftUI

/// How far from the bottom still counts as "following" the stream; past it the
/// transcript stops auto-scrolling and the ▼ button shows (ui.js:477-481).
@MainActor @Observable
final class ChatScroll {
    static let nearBottom: CGFloat = 300
    var atBottom = true
}

/// ▼ shown once the reader is away from the bottom (index.html #scroll-bottom-btn).
struct ScrollToBottomButton: View {
    @Environment(ThemeStore.self) private var theme
    let scroll: ChatScroll
    let streaming: Bool
    let action: () -> Void

    var body: some View {
        let p = theme.palette
        if !scroll.atBottom {
            Button(action: action) {
                Image(systemName: "arrow.down").font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(streaming ? p.accent : p.fg)
                    .frame(width: 30, height: 30)
                    .background(p.panel, in: Circle())
                    .overlay(Circle().stroke(p.border))
            }
            .buttonStyle(.plain).padding(16)
            .help("Scroll to bottom").accessibilityLabel("Scroll to bottom")
        }
    }
}

/// A status line in a reply. Labelled kinds are the web's tinted banners
/// (chat.js:3918-3961: teacher amber, failure red, skill green).
struct NoteView: View {
    @Environment(ThemeStore.self) private var theme
    let note: ChatNote

    var body: some View {
        let p = theme.palette
        if let title = note.title {
            let tint: Color = switch note.kind {
            case .teacher: .orange
            case .failed: .red
            case .skill: .green
            case .plain: p.accent
            }
            Text("\(Text(title).bold()) \(Text(note.text).foregroundStyle(p.fg.opacity(0.75)))")
                .font(.ody(11)).textSelection(.enabled)
                .padding(.horizontal, 10).padding(.vertical, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(tint.opacity(0.08), in: .rect(cornerRadius: 4))
                .overlay(alignment: .leading) { Rectangle().fill(tint.opacity(0.8)).frame(width: 3) }
        } else {
            Text(note.text).font(.ody(11)).italic().foregroundStyle(p.muted).textSelection(.enabled)
        }
    }
}

/// Dots while nothing has streamed; the label grows more specific the longer the
/// first token takes (chat.js:1537-1549), or shows the server's status.
struct WaitingLabel: View {
    @Environment(ThemeStore.self) private var theme
    let since: Date
    let status: String?

    static func label(after seconds: TimeInterval) -> String? {
        seconds >= 120 ? "Still working - no tokens yet from the model"
            : seconds >= 60 ? "Large local model is pre-filling context"
            : seconds >= 20 ? "Still waiting for first token" : nil
    }

    var body: some View {
        HStack(spacing: 8) {
            ThinkingDots()
            TimelineView(.periodic(from: .now, by: 1)) { ctx in
                if let text = status ?? Self.label(after: ctx.date.timeIntervalSince(since)) {
                    Text(text).font(.ody(11)).foregroundStyle(theme.palette.muted)
                }
            }
        }
    }
}

/// Live deep-research status: phase text and an elapsed / average timer (chat.js:3089-3160).
struct ChatResearchStatus: View {
    @Environment(ThemeStore.self) private var theme
    let progress: ChatResearch

    static func clock(_ s: Double) -> String { String(format: "%d:%02d", Int(s) / 60, Int(s) % 60) }

    var body: some View {
        let p = theme.palette
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text(progress.label).font(.ody(11)).foregroundStyle(p.fg.opacity(0.85)).lineLimit(2)
            if let start = progress.startedAt {
                TimelineView(.periodic(from: .now, by: 1)) { ctx in
                    Text(Self.clock(ctx.date.timeIntervalSince(start)) + (progress.average.map { " / avg " + Self.clock($0) } ?? ""))
                        .font(.ody(10)).foregroundStyle(p.muted)
                }
            }
        }
        .padding(8).frame(maxWidth: .infinity, alignment: .leading)
        .background(p.accent.opacity(0.05), in: .rect(cornerRadius: 6))
    }
}

/// "Raw collected findings" under a research report (chatRenderer.js buildFindingsBox).
struct FindingsBox: View {
    @Environment(ThemeStore.self) private var theme
    let findings: [Finding]
    @State private var open = false

    var body: some View {
        let p = theme.palette
        VStack(alignment: .leading, spacing: 6) {
            Button { withAnimation(Motion.fast) { open.toggle() } } label: {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.right").rotationEffect(.degrees(open ? 90 : 0))
                    Text("Raw collected findings (\(findings.count))")
                }
                .font(.ody(11)).foregroundStyle(p.accent)
            }
            .buttonStyle(.plain)
            if open {
                ForEach(Array(findings.enumerated()), id: \.offset) { _, f in
                    VStack(alignment: .leading, spacing: 2) {
                        if let url = URL(string: f.url) { Link(f.title, destination: url).font(.ody(11, .semibold)) }
                        Text(f.summary).font(.ody(10)).foregroundStyle(p.muted).textSelection(.enabled)
                    }
                }
            }
        }
        .padding(8).frame(maxWidth: .infinity, alignment: .leading)
        .background(p.tint(4), in: .rect(cornerRadius: 6))
    }
}

/// A document the agent wrote this turn (doc_update). Opens it beside the chat once
/// the docs screen registers `ChatState.openDocument`; until then, the Library.
struct DocCard: View {
    @Environment(ThemeStore.self) private var theme
    let doc: DocRef
    let model: AppModel

    var body: some View {
        let p = theme.palette
        Button {
            if let open = model.chat.openDocument { open(doc.id) } else { model.feature = .library }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "doc.text").foregroundStyle(p.accent)
                Text(doc.title).font(.ody(11, .semibold)).lineLimit(1)
                Spacer(minLength: 8)
                Text("Open").font(.ody(10)).foregroundStyle(p.muted)
            }
            .padding(.horizontal, 10).padding(.vertical, 7)
            .frame(maxWidth: 360, alignment: .leading)
            .background(p.tint(6), in: .rect(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(p.border))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Open document \(doc.title)")
    }
}

// MARK: - Generated images

/// A generated image with its prompt and actions (chatRenderer.js buildImageBubble 1429-1649):
/// copy prompt, download, attach to a new prompt, edit, open in gallery, delete.
struct GeneratedImageView: View {
    @Environment(ThemeStore.self) private var theme
    @Environment(\.chatClient) private var client
    let image: GeneratedImage
    let model: AppModel
    @State private var copied = false
    @State private var confirmDelete = false

    var body: some View {
        let p = theme.palette
        VStack(alignment: .leading, spacing: 4) {
            ChatImage(path: image.url)
            if let prompt = image.prompt, !prompt.isEmpty {
                Text(prompt).font(.ody(10)).foregroundStyle(p.muted).lineLimit(3).textSelection(.enabled)
            }
            HStack(spacing: 2) {
                if let prompt = image.prompt, !prompt.isEmpty {
                    FooterIcon(symbol: copied ? "checkmark" : "doc.on.doc", label: "Copy prompt") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(prompt, forType: .string)
                        copied = true
                        Task { try? await Task.sleep(for: .seconds(1.5)); copied = false }
                    }
                }
                FooterIcon(symbol: "arrow.down.to.line", label: "Download image") { download() }
                FooterIcon(symbol: "paperclip", label: "Attach image to new prompt") { attach() }
                FooterIcon(symbol: "pencil", label: "Edit in image editor") { open(edit: true) }
                if image.galleryID != nil {
                    FooterIcon(symbol: "photo.on.rectangle", label: "Open in gallery") { open(edit: false) }
                }
                FooterIcon(symbol: "trash", label: "Delete image") { confirmDelete = true }
                let meta = [image.model.map(ChatMessage.shortModel), image.size, image.quality].compactMap { $0 }
                if !meta.isEmpty {
                    Text(meta.joined(separator: " · ")).font(.ody(10)).foregroundStyle(p.muted).padding(.leading, 6)
                }
            }
        }
        .confirmationDialog("Delete this image?", isPresented: $confirmDelete) {
            Button("Delete", role: .destructive) { Task { await model.deleteGeneratedImage(image) } }
        }
    }

    private func bytes() async -> Data? {
        guard let client else { return nil }
        return try? await URLSession.shared.data(from: client.url(image.url)).0
    }

    private func download() {
        Task {
            guard let data = await bytes() else { return model.notify("Download failed") }
            let panel = NSSavePanel()
            panel.nameFieldStringValue = image.fileName
            if panel.runModal() == .OK, let url = panel.url {
                do { try data.write(to: url) } catch { model.notify("Download failed") }
            }
        }
    }

    private func attach() {
        Task {
            guard let data = await bytes() else { return model.notify("Could not attach image") }
            let url = FileManager.default.temporaryDirectory.appending(path: image.fileName)
            do {
                try data.write(to: url)
                model.addFiles([url])
                model.notify("Image attached")
            } catch { model.notify("Could not attach image") }
        }
    }

    private func open(edit: Bool) {
        if let open = model.chat.openImage { open(image.url, image.galleryID, edit) } else { model.feature = .gallery }
    }
}

extension AppModel {
    /// DELETE /api/gallery/{id} (a 404 counts as gone), then drop it from the reply.
    func deleteGeneratedImage(_ image: GeneratedImage) async {
        if let id = image.galleryID {
            do { try await client.deleteGalleryImage(id: id) } catch let OdysseusError.http(status, _) where status == 404 {
            } catch { return notify("Delete failed") }
        }
        for i in messages.indices { messages[i].images.removeAll { $0 == image } }
    }
}

// MARK: - Vision / OCR text

/// The text a vision model read from an image attachment, editable so later turns use
/// the correction (chatRenderer.js _openVisionEditor 296-409).
struct VisionEditor: View {
    @Environment(ThemeStore.self) private var theme
    @Environment(\.dismiss) private var dismiss
    let attachment: Attachment
    let message: UUID
    let model: AppModel
    @State private var text = ""
    @State private var loading = true
    @State private var failed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Vision text", systemImage: "eye").font(.odySans(15, .semibold)).foregroundStyle(theme.palette.accent)
            Text("Edit text and save, new chats will have the new context. Regenerate or continue from there.")
                .font(.ody(11)).foregroundStyle(theme.palette.muted)
            OdyTextArea(loading ? "Loading…" : failed ? "Could not load OCR text — type your correction and save." : "",
                        text: $text, minHeight: 200)
                .disabled(loading)
            HStack {
                Spacer()
                OdyButton("Close") { dismiss() }
                OdyButton("Save", prominent: true) { Task { if await save() { dismiss() } } }.disabled(loading)
                OdyButton("Regenerate message", prominent: true) {
                    Task {
                        guard await save() else { return }
                        dismiss()
                        if let m = model.messages.first(where: { $0.id == message }) {
                            await model.editAndResend(message, text: m.text)
                        }
                    }
                }
                .disabled(loading || model.isStreaming)
                .help("Save and regenerate the message")
            }
        }
        .padding(20).frame(width: 520)
        .task {
            do { text = try await model.client.visionText(uploadID: attachment.id) } catch { failed = true }
            loading = false
        }
    }

    private func save() async -> Bool {
        do {
            try await model.client.setVisionText(uploadID: attachment.id, text: text)
            model.notify("Saved")
            return true
        } catch {
            model.notify("Failed to save OCR text")
            return false
        }
    }
}
