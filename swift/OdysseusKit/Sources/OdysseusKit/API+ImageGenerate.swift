import Foundation

// Image generation (routes/image_generate_routes.py). Empty strings leave the
// choice to the server: the admin's image model and quality, size 1024x1024.

public struct ImageGenerateRequest: Encodable, Sendable {
    public var prompt: String
    public var model = ""
    public var size = ""
    public var quality = ""
    public var n = 1

    public init(prompt: String, model: String = "", size: String = "", quality: String = "", n: Int = 1) {
        self.prompt = prompt
        self.model = model
        self.size = size
        self.quality = quality
        self.n = n
    }
}

/// A gallery entry (routes/gallery/gallery_helpers.py `_image_to_dict`). `galleryID`
/// is nil only when the provider's image could not be saved locally.
public struct GeneratedImage: Decodable, Sendable, Identifiable {
    public var galleryID: String?
    public var url: String
    public var prompt: String?
    public var model: String?
    public var size: String?
    public var quality: String?

    public var id: String { galleryID ?? url }

    enum CodingKeys: String, CodingKey { case galleryID = "id", url, prompt, model, size, quality }
}

public struct ImageGenerateResult: Decodable, Sendable {
    public var images: [GeneratedImage]
    /// Set when fewer than `n` images came back: why the run stopped early.
    public var error: String?
}

extension OdysseusClient {
    /// Blocks until every image is done; a high-quality cloud image can take minutes.
    public func generateImages(_ body: ImageGenerateRequest) async throws -> ImageGenerateResult {
        var req = request("api/images/generate", method: "POST")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONEncoder().encode(body)
        // The server sends nothing until done; it allows each image 300s.
        req.timeoutInterval = TimeInterval(300 * max(body.n, 1) + 60)
        return try await send(req)
    }
}

extension ModelEndpoint {
    /// Models this endpoint can generate images with: everything on an image-type
    /// endpoint, otherwise ids that look like image models (src/image_model_ids.py).
    public var imageModels: [String] {
        let all = models + (modelsExtra ?? [])
        return modelType == "image" ? all : all.filter(Self.looksLikeImageModel)
    }

    static func looksLikeImageModel(_ id: String) -> Bool {
        let leaf = id.lowercased().split(separator: "/").last.map(String.init) ?? ""
        let prefixes = ["gpt-image", "dall-e", "chatgpt-image", "hidream", "qwen-image", "z-image",
                        "flux", "stable-diffusion", "sdxl", "boogu", "krea-2"]
        return prefixes.contains { leaf.hasPrefix($0) } || (leaf.hasPrefix("gpt-") && leaf.contains("-image"))
    }
}
