import Foundation

// The gallery editor's AI tools (static/js/editor/ai-*.js, galleryEditor.js Quick Edit)
// over routes/gallery/gallery_routes.py. Images travel as base64 PNG inside JSON and
// every route answers {"image": b64}, or {"error": msg} with a 200, or {"detail": msg}
// with a 4xx/5xx.

/// A registered endpoint as /api/model-endpoints lists it (the editor's model pickers).
public struct ImageEditorEndpoint: Decodable, Sendable, Hashable, Identifiable {
    public var id: String
    public var name: String?
    public var baseUrl: String
    public var isEnabled: Bool?
    public var models: [String]?
    public var online: Bool?
    public var modelType: String?
}

/// One entry in an editor model picker; `endpoint`/`model` go out as `_endpoint`/`_model`.
public struct ImageEditorModelChoice: Sendable, Hashable, Identifiable {
    public var endpoint: String
    public var model: String
    public var label: String
    /// Offline non-image endpoints are listed but disabled (web: "(offline)").
    public var usable: Bool
    public var inpaint: Bool
    /// Preferred default for the inpaint picker (a dedicated inpaint/edit model).
    public var prefersInpaint: Bool
    public var id: String { endpoint + "::" + model }

    /// ai-models.js `modelCaps`: can this model generate (`gen`) and/or edit with a mask (`inpaint`)?
    public static func caps(model: String, endpointName: String, endpointType: String) -> (gen: Bool, inpaint: Bool) {
        let id = model.lowercased(), name = endpointName.lowercased(), type = endpointType.lowercased()
        let textOnly = /(?:^|[\/\-_:])(?:gpt-?[345]|gpt-oss|claude|llama|qwen[^-]*chat|chat$|instruct$|coder)/
        if id.contains(textOnly) && !id.contains("image") { return (false, false) }
        if id.contains("dall-e-3") { return (true, false) }
        if id.contains("dall-e-2") || id.contains("gpt-image") { return (true, true) }
        let editName = /inpaint|edit|fill/
        if id.contains(/(?:^|[\/\-_])(?:sd-?xl|sdxl|sd3|sd-|stable[\s-]*diffusion|flux|playground|pixart|kandinsky)/) {
            let inpaintModel = id.contains(editName) || name.contains(editName)
            return (!inpaintModel || id.contains("base"), true)
        }
        if type == "image" { return (!name.contains(editName), true) }
        if name.contains(editName) { return (false, true) }
        if name.contains(/diffus|flux|sd|image/) { return (true, true) }
        return (false, false)
    }

    /// Every image-capable model across enabled endpoints, in server order (ai-models.js `loadAIModels`).
    public static func choices(_ endpoints: [ImageEditorEndpoint]) -> [ImageEditorModelChoice] {
        var out: [ImageEditorModelChoice] = []
        for ep in endpoints where ep.isEnabled != false {
            let isImage = ep.modelType?.lowercased() == "image"
            let usable = ep.online == true || isImage
            let models = (ep.models ?? []).isEmpty ? [""] : ep.models!
            for model in models {
                let c = caps(model: model.isEmpty ? (ep.name ?? "") : model, endpointName: ep.name ?? "",
                             endpointType: ep.modelType ?? "")
                guard c.gen || c.inpaint else { continue }
                let short = model.isEmpty ? (ep.name ?? ep.baseUrl) : String(model.split(separator: "/").last ?? "")
                let hint = !model.isEmpty && ep.name.map { !$0.isEmpty && $0 != model } == true ? " · \(ep.name!)" : ""
                let edit = /inpaint|edit|fill/
                out.append(ImageEditorModelChoice(
                    endpoint: ep.baseUrl, model: model, label: short + hint + (usable ? "" : " (offline)"),
                    usable: usable, inpaint: c.inpaint,
                    prefersInpaint: model.isEmpty || model.lowercased().contains(edit) || model.contains("gpt-image")
                        || (ep.name ?? "").lowercased().contains(edit)))
            }
        }
        return out
    }
}

/// One server-side image operation. The flattened canvas goes along as `image`.
public enum ImageEditorOperation: Sendable, Equatable {
    /// White-where-to-redraw mask PNG (ai-inpaint.js `runInpaint`).
    case inpaint(mask: Data, prompt: String, width: Int, height: Int, strength: Double)
    /// Optional white-where-the-subject-is hint PNG (ai-rembg.js).
    case removeBackground(hint: Data?)
    /// 10–100 (%).
    case sharpen(amount: Int)
    case denoise(strength: Double)
    /// Real-ESRGAN, 2 or 4.
    case upscale(scale: Int)
    case enhanceFace
    /// Reinhard colour transfer on `bodyMask`, plus an inpaint pass on `seamMask` when `seamFix` > 0.
    case harmonize(prompt: String, colorMatch: Double, seamFix: Double, bodyMask: Data, seamMask: Data?)

    public var path: String {
        switch self {
        case .inpaint: "api/image/inpaint"
        case .removeBackground: "api/image/remove-bg"
        case .sharpen: "api/image/sharpen"
        case .denoise: "api/image/denoise"
        case .upscale: "api/image/upscale-local"
        case .enhanceFace: "api/image/enhance-face"
        case .harmonize: "api/image/harmonize"
        }
    }

    /// Only inpaint and harmonize call a diffusion model, so only they take a model choice.
    public var usesModel: Bool {
        switch self {
        case .inpaint, .harmonize: true
        default: false
        }
    }

    /// The JSON body (web field names, so no key conversion).
    public func payload(image: Data, choice: ImageEditorModelChoice? = nil) -> [String: JSONValue] {
        var body: [String: JSONValue] = ["image": .string(image.base64EncodedString())]
        switch self {
        case let .inpaint(mask, prompt, width, height, strength):
            body["mask"] = .string(mask.base64EncodedString())
            body["prompt"] = .string(prompt)
            body["width"] = .number(Double(width))
            body["height"] = .number(Double(height))
            body["strength"] = .number(strength)
            body["feather"] = .number(0)
        case let .removeBackground(hint):
            if let hint { body["hint_mask"] = .string(hint.base64EncodedString()) }
        case let .sharpen(amount): body["amount"] = .number(Double(amount))
        case let .denoise(strength): body["strength"] = .number(strength)
        case let .upscale(scale): body["scale"] = .number(Double(scale))
        case .enhanceFace: break
        case let .harmonize(prompt, colorMatch, seamFix, bodyMask, seamMask):
            body["prompt"] = .string(prompt)
            body["color_match"] = .number(colorMatch)
            body["seam_fix"] = .number(seamFix)
            body["body_mask"] = .string(bodyMask.base64EncodedString())
            if let seamMask { body["seam_mask"] = .string(seamMask.base64EncodedString()) }
        }
        if usesModel, let choice {
            body["_endpoint"] = .string(choice.endpoint)
            if !choice.model.isEmpty { body["_model"] = .string(choice.model) }
        }
        return body
    }
}

/// A failed AI run, with the server's message.
public struct ImageEditorAIError: Error, LocalizedError, Equatable {
    public var message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }

    /// The pip package the server says is missing (ai-tool-runner.js KNOWN_DEPS, plus
    /// remove-bg's own "Install rembg" wording).
    public var missingPackage: String? {
        let m = message.lowercased()
        for pkg in ["realesrgan", "rembg"]
        where m.contains("\(pkg) not installed") || m.contains("no module named '\(pkg)'") || m.contains("install \(pkg)") {
            return pkg
        }
        return nil
    }

    /// No img2img / diffusion server to talk to: the fix is serving one in Cookbook.
    public var needsImageServer: Bool {
        let m = message.lowercased()
        return m.contains("img2img") || m.contains("diffusion server") || m.contains("doesn't expose")
            || m.contains("no image generation endpoint")
    }
}

/// A SAM selection (/api/image/mask): white-selected PNG, nil when SAM found nothing.
public struct ImageEditorMaskResult: Sendable {
    public var mask: Data?
    public var label: String?
}

extension OdysseusClient {
    /// Model endpoints for the editor's pickers.
    public func imageEditorEndpoints() async throws -> [ImageEditorEndpoint] {
        try await getJSON("api/model-endpoints")
    }

    /// Runs `operation` on `image` (PNG) and returns the result PNG.
    public func imageEditorRun(_ operation: ImageEditorOperation, image: Data,
                               choice: ImageEditorModelChoice? = nil) async throws -> Data {
        var req = request(operation.path, method: "POST")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONEncoder().encode(operation.payload(image: image, choice: choice))
        req.timeoutInterval = 600  // diffusion inpaint and first-run model downloads are slow
        return try Self.imageReply(try await raw(req))
    }

    /// img2img with the first image endpoint (/api/gallery/style-transfer, multipart).
    public func imageEditorStyleTransfer(image: Data, prompt: String, strength: Double) async throws -> Data {
        let dir = FileManager.default.temporaryDirectory.appending(path: "odysseus-style-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appending(path: "style.png")
        try image.write(to: file)
        let reply: JSONValue
        do {
            reply = try await upload("api/gallery/style-transfer", files: [("image", file)],
                                     fields: [("prompt", prompt), ("strength", String(strength))])
        } catch let OdysseusError.http(status, body) {
            throw Self.imageError(status: status, data: Data(body.utf8))
        }
        return try Self.image(from: reply)
    }

    /// SAM selection from click points (`label` 1 = include, 0 = exclude) or an object name.
    public func imageEditorMask(image: Data, points: [(x: Double, y: Double, label: Int)] = [],
                                text: String? = nil) async throws -> ImageEditorMaskResult {
        var body: [String: JSONValue] = ["image": .string(image.base64EncodedString())]
        if !points.isEmpty {
            body["points"] = .array(points.map {
                .object(["x": .number($0.x), "y": .number($0.y), "label": .number(Double($0.label))])
            })
        }
        if let text, !text.isEmpty { body["text"] = .string(text) }
        var req = request("api/image/mask", method: "POST")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONEncoder().encode(body)
        req.timeoutInterval = 600
        let (data, status) = try await raw(req)
        guard (200..<300).contains(status) else { throw Self.imageError(status: status, data: data) }
        let reply: JSONValue = try decode(data)
        guard let b64 = reply["mask"]?.stringValue, let mask = Data(base64Encoded: b64) else {
            throw Self.imageError(status: status, data: data)
        }
        let found = reply["bbox"].map { $0 != .null } ?? false
        return ImageEditorMaskResult(mask: found ? mask : nil, label: reply["grounding"]?["label"]?.stringValue)
    }

    static func imageReply(_ reply: (Data, Int)) throws -> Data {
        let (data, status) = reply
        guard (200..<300).contains(status) else { throw imageError(status: status, data: data) }
        let json: JSONValue
        do { json = try JSONDecoder().decode(JSONValue.self, from: data) } catch { throw ImageEditorAIError("Server sent an unreadable reply") }
        return try image(from: json)
    }

    static func image(from json: JSONValue) throws -> Data {
        if let err = json["error"]?.stringValue { throw ImageEditorAIError(err) }
        guard let b64 = json["image"]?.stringValue, let png = Data(base64Encoded: b64) else {
            throw ImageEditorAIError("No image returned")
        }
        return png
    }

    static func imageError(status: Int, data: Data) -> ImageEditorAIError {
        let json = try? JSONDecoder().decode(JSONValue.self, from: data)
        if let msg = json?["detail"]?.stringValue ?? json?["error"]?.stringValue { return ImageEditorAIError(msg) }
        return ImageEditorAIError(status == 0 ? "No reply from the server" : "Server error \(status)")
    }
}
