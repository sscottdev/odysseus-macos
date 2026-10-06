import AppKit
import OdysseusKit
import SwiftUI

/// Generate images from a prompt. The web app only does this through chat with an
/// image model selected (static/js/chat.js generated_image, routes/chat_routes.py
/// image path); here it's a form over POST /api/images/generate. The gallery hosts
/// this in its Generate sheet; every result is already saved to the gallery.
struct ImageGenerateView: View {
    let model: AppModel
    @Environment(ThemeStore.self) private var theme
    @Environment(\.dismiss) private var dismiss

    @State private var prompt = ""
    @State private var imageModel = ""  // "" = the admin's image model, or auto-detect
    @State private var size = ""
    @State private var quality = ""
    @State private var count = 1
    @State private var started: Date?
    @State private var task: Task<Void, Never>?
    @State private var error: String?
    @State private var results: [GeneratedImage] = []
    @State private var endpoints: [ModelEndpoint]?

    private static let sizes = ["", "512x512", "1024x1024", "1024x1536", "1536x1024", "1024x1792", "1792x1024", "auto"]
    private static let qualities = ["", "low", "medium", "high", "auto"]

    private var imageModels: [String] {
        var seen = Set<String>()
        return (endpoints ?? model.endpoints).filter { $0.offline != true }.flatMap(\.imageModels).filter { seen.insert($0).inserted }
    }

    private var canGenerate: Bool { task == nil && !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        HStack(spacing: 0) {
            form.frame(width: 290)
            Rectangle().fill(theme.palette.tint(8)).frame(width: 1)
            gallery
        }
        .background(theme.palette.bg)
        .task { endpoints = try? await model.client.models() }  // pick up endpoints added since sign-in
        .onDisappear { task?.cancel() }
    }

    // MARK: Form

    private var form: some View {
        let p = theme.palette
        return ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                SectionHeader("Prompt")
                OdyTextArea("Describe the image…", text: $prompt, minHeight: 110)
                    .accessibilityLabel("Prompt")

                SectionHeader("Model").padding(.top, 6)
                OptionMenu(label: "Model", selection: $imageModel, options: [""] + imageModels) {
                    $0.isEmpty ? "Default" : $0
                }
                if imageModels.isEmpty {
                    Text("No image models detected. Default uses the admin's image model or auto-detects one.")
                        .font(.ody(10)).foregroundStyle(p.muted)
                }

                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 8) {
                        SectionHeader("Size")
                        OptionMenu(label: "Size", selection: $size, options: Self.sizes) { $0.isEmpty ? "Default" : $0 }
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        SectionHeader("Quality")
                        OptionMenu(label: "Quality", selection: $quality, options: Self.qualities) {
                            $0.isEmpty ? "Default" : $0.capitalized
                        }
                    }
                }
                .padding(.top, 6)

                SectionHeader("Images").padding(.top, 6)
                OptionMenu(label: "Number of images", selection: $count, options: [1, 2, 3, 4]) { "\($0)" }

                if let started {
                    progress(since: started).padding(.top, 10)
                } else {
                    OdyButton("Generate", prominent: true, action: generate)
                        .keyboardShortcut(.return, modifiers: .command)
                        .disabled(!canGenerate)
                        .opacity(canGenerate ? 1 : 0.5)
                        .padding(.top, 10)
                }

                if let error {
                    Text(error).font(.ody(11)).foregroundStyle(p.fg).textSelection(.enabled)
                        .padding(8).frame(maxWidth: .infinity, alignment: .leading)
                        .background(p.tint(6), in: .rect(cornerRadius: 6))
                        .overlay(RoundedRectangle(cornerRadius: 6).stroke(p.border))
                }
            }
            .padding(16)
        }
    }

    private func progress(since start: Date) -> some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            TimelineView(.periodic(from: start, by: 1)) { ctx in
                Text("Generating \(count == 1 ? "image" : "\(count) images")… \(Int(ctx.date.timeIntervalSince(start)))s")
                    .font(.ody(11)).foregroundStyle(theme.palette.muted)
            }
            Spacer()
            OdyButton("Cancel") { task?.cancel() }
        }
    }

    // MARK: Results

    @ViewBuilder private var gallery: some View {
        if results.isEmpty && started == nil {
            EmptyState(symbol: "wand.and.stars", title: "Describe an image to generate",
                       detail: "Results are saved to your gallery. ⌘↩ generates.")
        } else {
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 190), spacing: 12)], spacing: 12) {
                    if started != nil {
                        ForEach(0..<count, id: \.self) { _ in placeholder }
                    }
                    ForEach(results) { image in
                        ResultCard(image: image, url: model.client.url(image.url),
                                   openInGallery: { model.feature = .gallery; dismiss() },
                                   reuse: { reuse(image) })
                    }
                }
                .padding(16)
            }
        }
    }

    private var placeholder: some View {
        let p = theme.palette
        return RoundedRectangle(cornerRadius: 10).fill(p.tint(5))
            .aspectRatio(1, contentMode: .fit)
            .overlay(ProgressView().controlSize(.small))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(p.border.opacity(0.8)))
            .accessibilityLabel("Generating")
    }

    // MARK: Actions

    private func generate() {
        guard canGenerate else { return }
        let body = ImageGenerateRequest(prompt: prompt, model: imageModel, size: size, quality: quality, n: count)
        error = nil
        withAnimation(Motion.fast) { started = .now }
        task = Task {
            do {
                let reply = try await model.client.generateImages(body)
                withAnimation(Motion.spring) { results.insert(contentsOf: reply.images, at: 0) }
                error = reply.error.map { "Stopped early: \($0)" }
            } catch {
                if !Task.isCancelled { self.error = AppModel.describe(error) }
            }
            started = nil
            task = nil
        }
    }

    private func reuse(_ image: GeneratedImage) {
        prompt = image.prompt ?? prompt
        if let m = image.model, imageModels.contains(m) { imageModel = m }
        if let s = image.size, Self.sizes.contains(s) { size = s }
    }
}

/// One generated image: preview, prompt, model and size, and its actions.
private struct ResultCard: View {
    @Environment(ThemeStore.self) private var theme
    let image: GeneratedImage
    let url: URL
    let openInGallery: () -> Void
    let reuse: () -> Void

    var body: some View {
        let p = theme.palette
        VStack(alignment: .leading, spacing: 8) {
            AsyncImage(url: url) { phase in
                switch phase {
                case let .success(img): img.resizable().scaledToFit()
                case .failure: Image(systemName: "photo.badge.exclamationmark").font(.system(size: 22)).foregroundStyle(p.muted)
                default: ProgressView().controlSize(.small)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 160, maxHeight: 260)
            .background(p.tint(4), in: .rect(cornerRadius: 6))
            .clipShape(.rect(cornerRadius: 6))
            .accessibilityLabel(image.prompt ?? "Generated image")

            if let prompt = image.prompt, !prompt.isEmpty {
                Text(prompt).font(.ody(11)).lineLimit(2).textSelection(.enabled)
            }
            Text([image.model, image.size, image.quality].compactMap { $0 }.joined(separator: " · "))
                .font(.ody(10)).foregroundStyle(p.muted).lineLimit(1)
            HStack(spacing: 4) {
                if image.galleryID != nil {
                    OdyButton("Open in Gallery", action: openInGallery)
                } else {
                    Text("Not saved to the gallery").font(.ody(10)).foregroundStyle(p.muted)
                }
                Spacer()
                OdyIconButton(symbol: "arrow.uturn.backward", label: "Reuse prompt", action: reuse)
                OdyIconButton(symbol: "doc.on.doc", label: "Copy prompt") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(image.prompt ?? "", forType: .string)
                }
            }
        }
        .padding(10)
        .background(p.panel, in: .rect(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(p.border.opacity(0.8)))
    }
}

/// A design-system drop-down: OdyField-looking button over a native menu.
private struct OptionMenu<Value: Hashable>: View {
    @Environment(ThemeStore.self) private var theme
    let label: String
    @Binding var selection: Value
    let options: [Value]
    let title: (Value) -> String

    var body: some View {
        let p = theme.palette
        Menu {
            ForEach(options, id: \.self) { option in
                Button { selection = option } label: {
                    if option == selection { Label(title(option), systemImage: "checkmark") } else { Text(title(option)) }
                }
            }
        } label: {
            HStack(spacing: 6) {
                Text(title(selection)).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 4)
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 8, weight: .bold)).foregroundStyle(p.muted)
            }
            .font(.ody(12)).foregroundStyle(p.fg)
            .padding(.horizontal, 8).padding(.vertical, 6)
            .background(p.bg, in: .rect(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(p.border))
            .contentShape(.rect)
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
        .accessibilityLabel("\(label): \(title(selection))")
    }
}
