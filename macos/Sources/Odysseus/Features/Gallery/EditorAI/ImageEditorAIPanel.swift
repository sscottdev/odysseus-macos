import AppKit
import OdysseusKit
import SwiftUI

/// The editor's AI tools (web: editor/ai-inpaint.js, ai-rembg.js, ai-tools-misc.js,
/// ai-tool-runner.js, ai-models.js and galleryEditor.js Quick Edit's denoise / face).
enum EditorAITool: String, CaseIterable, Identifiable {
    case inpaint, removeBackground, sharpen, upscale, denoise, enhanceFace, style, harmonize, sam

    var id: String { rawValue }

    var label: String {
        switch self {
        case .inpaint: "Inpaint"
        case .removeBackground: "Bg Remove"
        case .sharpen: "Sharpen"
        case .upscale: "AI Upscale"
        case .denoise: "Denoise"
        case .enhanceFace: "Enhance Face"
        case .style: "Style"
        case .harmonize: "Harmonize"
        case .sam: "SAM Select"
        }
    }

    /// Result layer name (web: the `layerName` passed to applyImageTool).
    var layerName: String {
        switch self {
        case .removeBackground: "BG Removed"
        case .sharpen: "Sharpened"
        case .upscale: "AI Upscaled"
        case .denoise: "Denoised"
        case .enhanceFace: "Enhanced Face"
        case .harmonize: "Harmonized"
        default: label
        }
    }
}

/// What a run produced, so the editor can place it (web: each tool's onload handler).
struct EditorAIOutput {
    enum Kind {
        /// A plain new layer at the document size.
        case layer
        /// Inpaint/outpaint: the raw model output plus the hard mask it was clipped to,
        /// for the live Edge feather / Edge stroke tuner.
        case inpaint(mask: CGImage, padding: Int)
        /// A background-removed cutout (layers beneath get hidden, edge tuner binds).
        case cutout
        /// A Real-ESRGAN result: the canvas grows to the result's size.
        case upscaled
        /// A SAM mask to load as the selection.
        case selection
    }
    var image: CGImage
    var name: String
    var kind: Kind
}

/// Tool picker, model choice, parameters and run buttons for the AI tools. The editor
/// hands in the flattened canvas (`image`), the merged inpaint `mask`, the active
/// `selection` (Bg Remove hint) and the pasted-layer `foreground` (Harmonize); results
/// come back through `onOutput`, or as a plain new layer through `onResult`.
struct ImageEditorAIPanel: View {
    let model: AppModel
    let image: NSImage
    var mask: NSImage?
    var selection: NSImage?
    var foreground: NSImage?
    var toolBinding: Binding<EditorAITool>?
    let onResult: (NSImage) -> Void
    var onOutput: ((EditorAIOutput) -> Void)?

    init(model: AppModel, image: NSImage, mask: NSImage? = nil, selection: NSImage? = nil,
         foreground: NSImage? = nil, tool: Binding<EditorAITool>? = nil,
         onResult: @escaping (NSImage) -> Void, onOutput: ((EditorAIOutput) -> Void)? = nil) {
        self.model = model
        self.image = image
        self.mask = mask
        self.selection = selection
        self.foreground = foreground
        self.toolBinding = tool
        self.onResult = onResult
        self.onOutput = onOutput
    }

    @Environment(ThemeStore.self) private var theme
    @State private var localTool = EditorAITool.inpaint
    @State private var choices: [ImageEditorModelChoice] = []
    @State private var inpaintModel = ""        // ImageEditorModelChoice.id, "" = Auto
    @AppStorage("ge-tool-model-harmonize") private var harmonizeModel = ""

    @State private var prompt = ""
    @State private var strength = 0.75
    @State private var sharpenAmount = 50.0
    @State private var upscaleScale = 2
    @State private var denoiseStrength = 0.55
    @State private var stylePrompt = ""
    @State private var styleStrength = 0.55
    @State private var harmonizePrompt = ""
    @State private var colorMatch = 0.65
    @State private var seamFix = 0.0
    @State private var samQuery = ""

    @State private var running: (action: String, started: Date)?
    @State private var task: Task<Void, Never>?
    @State private var error: ImageEditorAIError?
    @State private var done: String?

    private var tool: Binding<EditorAITool> { toolBinding ?? $localTool }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text("✦").font(.system(size: 11, weight: .bold)).foregroundStyle(theme.palette.accent)
                EditorPicker(label: "AI tool", selection: tool, options: EditorAITool.allCases) { $0.label }
            }
            form(tool.wrappedValue)
            status
        }
        .task { await loadModels() }
        .onChange(of: tool.wrappedValue) { error = nil; done = nil }
        .onDisappear { task?.cancel() }
    }

    // MARK: Per-tool forms

    @ViewBuilder private func form(_ t: EditorAITool) -> some View {
        switch t {
        case .inpaint:
            EditorSectionTitle("Prompt")
            OdyField("What to fill the masked area with...", text: $prompt).accessibilityLabel("Inpaint prompt")
            modelPicker(selection: $inpaintModel, inpaintOnly: true)
            EditorSlider(label: "Strength", value: $strength, range: 0.1...1, step: 0.01,
                         help: "How much the AI redraws inside the mask. 0.9–1.0 adds or replaces an object, 0.6–0.8 changes material or colour, 0.3–0.5 for subtle touch-ups.") {
                String(format: "%.2f", $0)
            }
            HStack(spacing: 4) {
                runButton("Generate", busy: "Generating", prominent: true) { await inpaint(.generate) }
                runButton("Remove", busy: "Removing") { await inpaint(.remove) }
                runButton("Outpaint", busy: "Outpainting") { await inpaint(.outpaint) }
            }
            EditorHint("Generate fills the mask with your prompt; Remove fills it with the surrounding background; Outpaint fills the canvas's empty areas.")
        case .removeBackground:
            EditorSectionTitle("Background Remove", help: "Keeps the foreground (usually a person, product or animal). An active Lasso or Wand selection is used as a hint: the model only looks inside it.")
            runButton("Bg Remove", busy: "Removing", prominent: true) {
                await run(.removeBackground(hint: selection.flatMap(\.editorCG).map { EditorRaster.encode($0) }), kind: .cutout)
            }
            if selection != nil { EditorHint("Using your selection as the subject hint.") }
        case .sharpen:
            EditorSlider(label: "Amount", value: $sharpenAmount, range: 10...100) { "\(Int($0))%" }
            runButton("Sharpen", busy: "Sharpening", prominent: true) { await run(.sharpen(amount: Int(sharpenAmount))) }
        case .upscale:
            EditorSectionTitle("AI Upscale", help: "Real-ESRGAN on this server; no diffusion model needed. The canvas grows to the result.")
            EditorSegments(options: [(2, "2×"), (4, "4×")], selection: $upscaleScale)
            runButton("Upscale", busy: "Upscaling", prominent: true) { await run(.upscale(scale: upscaleScale), kind: .upscaled) }
        case .denoise:
            EditorSlider(label: "Strength", value: $denoiseStrength, range: 0...1, step: 0.01) { String(format: "%.2f", $0) }
            runButton("Denoise", busy: "Denoising", prominent: true) { await run(.denoise(strength: denoiseStrength)) }
            EditorHint("Reduce grain and noise (Real-ESRGAN).")
        case .enhanceFace:
            runButton("Enhance face", busy: "Enhancing", prominent: true) { await run(.enhanceFace) }
            EditorHint("Restore portrait and skin detail (GFPGAN, or a sharpen/contrast fallback).")
        case .style:
            EditorHint("Apply an art style to the image using img2img. Requires a running diffusion model.")
            OdyField("oil painting, impressionist, Van Gogh...", text: $stylePrompt).accessibilityLabel("Style prompt")
            EditorSlider(label: "Strength", value: $styleStrength, range: 0.1...0.9, step: 0.01) { String(format: "%.2f", $0) }
            runButton("Apply Style", busy: "Applying", prominent: true) { await style() }
        case .harmonize:
            EditorSectionTitle("Harmonize", help: "Blends pasted layers into the base photo. Color match shifts the layer's lighting and tone to its surroundings; Seam fix inpaints jagged cutout edges (needs an img2img model).")
            modelPicker(selection: $harmonizeModel, inpaintOnly: false)
            EditorHint("Prompt (only used if Seam fix > 0)")
            OdyField("photorealistic, natural lighting, seamless blend...", text: $harmonizePrompt).accessibilityLabel("Harmonize prompt")
            EditorSlider(label: "Color match", value: $colorMatch, range: 0...1, step: 0.01) { String(format: "%.2f", $0) }
            EditorSlider(label: "Seam fix", value: $seamFix, range: 0...1, step: 0.01) { String(format: "%.2f", $0) }
            runButton("Harmonize", busy: "Harmonizing", prominent: true) { await harmonize() }
        case .sam:
            EditorSectionTitle("SAM", help: "Click an object on the canvas for a SAM selection, or type a neutral object label and press Find.")
            HStack(spacing: 4) {
                OdyField("Object to select...", text: $samQuery).accessibilityLabel("Object to select").onSubmit(samFind)
                runButton("Find", busy: "Finding") { await samFindNow() }.fixedSize()
            }
            EditorHint("Click an object, or type a label. Shift adds, Option subtracts.")
        }
    }

    private func modelPicker(selection: Binding<String>, inpaintOnly: Bool) -> some View {
        let list = choices.filter { !inpaintOnly || $0.inpaint }
        return VStack(alignment: .leading, spacing: 4) {
            EditorSectionTitle("Model")
            EditorPicker(label: "Model", selection: selection, options: [""] + list.map(\.id),
                         disabled: { id in list.first { $0.id == id }?.usable == false },
                         title: { id in id.isEmpty ? "Auto" : list.first { $0.id == id }?.label ?? "Auto" },
                         footer: ("+ Serve a model in Cookbook…", { model.feature = .cookbook }))
        }
    }

    private func runButton(_ title: String, busy: String, prominent: Bool = false,
                           _ action: @escaping @MainActor () async -> Void) -> some View {
        let mine = running?.action == busy
        return EditorButton(title: mine ? busy + "…" : title, ai: true, prominent: prominent, busy: mine, wide: true) {
            guard running == nil else { return }
            error = nil
            done = nil
            running = (busy, .now)
            task = Task {
                await action()
                running = nil
                task = nil
            }
        }
        .disabled(running != nil && !mine)
        .opacity(running != nil && !mine ? 0.5 : 1)
        .accessibilityLabel(title)
    }

    @ViewBuilder private var status: some View {
        let p = theme.palette
        if let running {
            HStack(spacing: 6) {
                TimelineView(.periodic(from: running.started, by: 1)) { ctx in
                    Text("\(running.action)… \(Int(ctx.date.timeIntervalSince(running.started)))s")
                        .font(.ody(10)).foregroundStyle(p.muted)
                }
                Spacer()
                EditorButton(title: "Cancel") { task?.cancel() }
            }
        } else if let error {
            VStack(alignment: .leading, spacing: 6) {
                Text(error.message).font(.ody(10)).foregroundStyle(p.fg).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                if let pkg = error.missingPackage {
                    EditorButton(title: "Install \(pkg) in Cookbook", symbol: "shippingbox") { model.feature = .cookbook }
                        .help("Opens Cookbook → Dependencies. Save your edit first: leaving the gallery closes the editor.")
                } else if error.needsImageServer {
                    EditorButton(title: "Open Cookbook", symbol: "book") { model.feature = .cookbook }
                        .help("Serve an image model in Cookbook. Save your edit first: leaving the gallery closes the editor.")
                }
            }
            .padding(8).frame(maxWidth: .infinity, alignment: .leading)
            .background(p.accent.opacity(0.08), in: .rect(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(p.accent.opacity(0.35)))
        } else if let done {
            Text(done).font(.ody(10)).foregroundStyle(p.muted)
        }
    }

    // MARK: Runs

    private var flattened: CGImage? { image.editorCG }

    private func choice(_ id: String) -> ImageEditorModelChoice? { choices.first { $0.id == id } }

    private func loadModels() async {
        guard let eps = try? await model.client.imageEditorEndpoints() else { return }
        choices = ImageEditorModelChoice.choices(eps)
        if inpaintModel.isEmpty, let first = choices.first(where: { $0.inpaint && $0.usable && $0.prefersInpaint }) {
            inpaintModel = first.id
        }
        if choice(harmonizeModel) == nil { harmonizeModel = "" }
    }

    private func fail(_ message: String) { error = ImageEditorAIError(message) }

    private func deliver(_ png: Data, name: String, kind: EditorAIOutput.Kind = .layer, fitTo size: CGSize? = nil) {
        guard var result = EditorRaster.decode(png) else { return fail("Failed to load result") }
        if let size { result = EditorRaster.resized(result, Int(size.width), Int(size.height)) }
        if let onOutput {
            onOutput(EditorAIOutput(image: result, name: name, kind: kind))
        } else {
            onResult(NSImage(cgImage: result, size: NSSize(width: result.width, height: result.height)))
        }
        done = "\(name) complete"
    }

    private func report(_ e: Error) {
        guard !Task.isCancelled, (e as? URLError)?.code != .cancelled else { return }
        error = (e as? ImageEditorAIError) ?? ImageEditorAIError(AppModel.describe(e))
    }

    /// Flatten → POST → new layer (ai-tool-runner.js `applyImageTool`).
    private func run(_ op: ImageEditorOperation, kind: EditorAIOutput.Kind = .layer,
                     choice: ImageEditorModelChoice? = nil) async {
        guard let flat = flattened else { return }
        do {
            let png = try await model.client.imageEditorRun(op, image: EditorRaster.encode(flat), choice: choice)
            let t = tool.wrappedValue
            deliver(png, name: t.layerName, kind: kind)
        } catch { report(error) }
    }

    private enum InpaintMode { case generate, remove, outpaint }

    private func inpaint(_ mode: InpaintMode) async {
        guard let flat = flattened else { return }
        let picked = choice(inpaintModel)
        var hard: CGImage
        if mode == .outpaint {
            guard let m = EditorAIImaging.outpaintMask(flat) else {
                return fail("No empty areas to outpaint — canvas is fully covered.")
            }
            hard = m
        } else {
            guard let m = mask?.editorCG, EditorRaster.hasPixels(m) else { return fail("Draw the area you want to inpaint first") }
            hard = m
        }
        hard = EditorRaster.resized(hard, flat.width, flat.height)
        let userPrompt = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        let text: String, power: Double
        switch mode {
        case .generate:
            guard !userPrompt.isEmpty else { return fail("Enter a prompt for inpainting") }
            (text, power) = (userPrompt, strength)
        case .remove:
            if picked?.endpoint.lowercased().contains("api.openai.com") == true {
                // gpt-image follows "remove …"; diffusion models draw whatever the prompt names.
                text = (userPrompt.isEmpty ? "Remove the masked area." : "Remove \(userPrompt).")
                    + " Fill seamlessly with the surrounding background, photorealistic, no objects, no people."
                power = strength
            } else {
                text = "seamless natural background, photorealistic, continuation of surrounding scene, empty area, no objects, no people, no text, clean"
                power = 0.99
            }
        case .outpaint:
            text = userPrompt.isEmpty
                ? "seamless natural continuation of the surrounding image, photorealistic, matching style, no objects, no people, no text"
                : userPrompt
            power = 0.99
        }
        let pad = EditorAIImaging.inpaintPadding(width: flat.width, height: flat.height)
        let sent = EditorAIImaging.dilate(hard, px: pad)
        do {
            let png = try await model.client.imageEditorRun(
                .inpaint(mask: EditorRaster.encode(sent), prompt: text, width: flat.width, height: flat.height, strength: power),
                image: EditorRaster.encode(flat), choice: picked)
            let short = String(userPrompt.split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(40))
            let name = mode == .outpaint ? "Outpaint" : (mode == .generate && !short.isEmpty ? "Inpaint: \(short)" : "Inpaint Result")
            deliver(png, name: name, kind: .inpaint(mask: hard, padding: pad), fitTo: CGSize(width: flat.width, height: flat.height))
        } catch { report(error) }
    }

    private func style() async {
        let text = stylePrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return fail("Enter a style prompt") }
        guard let flat = flattened else { return }
        do {
            let png = try await model.client.imageEditorStyleTransfer(image: EditorRaster.encode(flat), prompt: text,
                                                                      strength: (styleStrength * 100).rounded() / 100)
            deliver(png, name: "Styled: " + text.prefix(20), fitTo: CGSize(width: flat.width, height: flat.height))
        } catch { report(error) }
    }

    private func harmonize() async {
        guard let flat = flattened else { return }
        guard let fg = foreground?.editorCG else {
            return fail("Harmonize needs a second layer pasted/imported over the base photo — nothing to color-match against.")
        }
        let short = min(flat.width, flat.height)
        let body = EditorAIImaging.bodyMask(fg, feather: max(6, Int((Double(short) * 0.012).rounded())))
        let seam = seamFix > 0.01 ? EditorAIImaging.seamMask(fg, feather: max(8, Int((Double(short) * 0.015).rounded()))) : nil
        let text = harmonizePrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        await run(.harmonize(prompt: text.isEmpty ? "photorealistic, natural lighting, seamless blend" : text,
                             colorMatch: (colorMatch * 100).rounded() / 100, seamFix: (seamFix * 100).rounded() / 100,
                             bodyMask: EditorRaster.encode(body), seamMask: seam.map { EditorRaster.encode($0) }),
                  choice: choice(harmonizeModel))
    }

    private func samFind() {
        guard running == nil else { return }
        running = ("Finding", .now)
        task = Task {
            await samFindNow()
            running = nil
            task = nil
        }
    }

    private func samFindNow() async {
        let text = samQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return fail("Type an object to select, or click one on the canvas") }
        guard let flat = flattened else { return }
        do {
            let reply = try await model.client.imageEditorMask(image: EditorRaster.encode(flat), text: text)
            guard let png = reply.mask else { return fail("SAM found \(reply.label ?? text), but returned an empty mask") }
            deliver(png, name: "SAM: \(reply.label ?? text)", kind: .selection, fitTo: CGSize(width: flat.width, height: flat.height))
        } catch { report(error) }
    }
}

extension NSImage {
    /// The backing CGImage (the editor always builds NSImages from one).
    var editorCG: CGImage? { cgImage(forProposedRect: nil, context: nil, hints: nil) }
}
