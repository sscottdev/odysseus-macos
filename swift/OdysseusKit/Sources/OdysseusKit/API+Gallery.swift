import Foundation

// Gallery: the photo / generated-image library (routes/gallery/gallery_routes.py,
// static/js/gallery.js). Image bytes are served at `GalleryImage.url`
// (/api/generated-image/{filename}).

/// One library row (gallery_helpers.py `_image_to_dict`).
public struct GalleryImage: Decodable, Sendable, Identifiable, Hashable {
    public var id: String
    public var filename: String
    public var url: String
    public var prompt: String?
    public var caption: String?
    public var model: String?
    public var size: String?
    public var tags: String?
    public var aiTags: String?
    public var sessionId: String?
    public var sessionName: String?
    public var albumId: String?
    public var favorite: Bool?
    public var takenAt: String?
    public var camera: String?
    public var gps: GPS?
    public var width: Int?
    public var height: Int?
    public var fileSize: Int?
    public var createdAt: String?
    public var updatedAt: String?

    /// A bare reference to a served image (e.g. an album cover URL).
    public init(id: String, filename: String, url: String) {
        self.id = id
        self.filename = filename
        self.url = url
    }

    public struct GPS: Decodable, Sendable, Hashable { public var lat: String?; public var lng: String? }

    public var isFavorite: Bool { favorite ?? false }
    public var isVideo: Bool { Self.videoExtensions.contains(fileExtension) }
    public var fileExtension: String { (filename as NSString).pathExtension.lowercased() }
    public var userTagList: [String] { Self.splitTags(tags) }
    public var aiTagList: [String] { Self.splitTags(aiTags) }

    /// Card label (gallery.js `_renderGrid`): caption, then prompt, then a cleaned filename.
    public var label: String {
        if let c = caption?.trimmingCharacters(in: .whitespaces), !c.isEmpty { return c }
        if let p = prompt?.trimmingCharacters(in: .whitespaces), !p.isEmpty { return p }
        let cleaned = ((filename as NSString).deletingPathExtension)
            .replacing(/^\d{4,}[_-]/, with: "")
            .replacing(/[_-]+/, with: " ")
            .trimmingCharacters(in: .whitespaces)
        return cleaned.isEmpty ? "Photo" : cleaned
    }

    public static let imageExtensions: Set<String> = ["png", "jpg", "jpeg", "webp", "gif"]
    public static let videoExtensions: Set<String> = ["mp4", "mov", "webm", "mkv", "m4v"]
    /// What /api/gallery/upload accepts.
    public static func isMedia(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        return imageExtensions.contains(ext) || videoExtensions.contains(ext)
    }

    public static func splitTags(_ raw: String?) -> [String] {
        (raw ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }
}

public struct GalleryPage: Decodable, Sendable {
    public var items: [GalleryImage]
    public var total: Int
    public var totalTagged: Int?
    public var tags: [String]?
    public var models: [String]?
}

public struct GalleryAlbum: Decodable, Sendable, Identifiable, Hashable {
    public var id: String
    public var name: String
    public var description: String?
    public var coverUrl: String?
    public var count: Int
}

public struct GalleryUploadResult: Decodable, Sendable {
    public var ok: Bool?
    public var duplicate: Bool?
    public var id: String?
    public var filename: String?
}

/// Filters for /api/gallery/library. Several tags AND together (sent comma-joined).
public struct GalleryQuery: Sendable, Equatable {
    public enum Sort: String, Sendable, CaseIterable { case recent, oldest, shuffle }
    public var search = ""
    public var tags: [String] = []
    public var model: String?
    public var album: String?
    public var favorites = false
    public var sort = Sort.recent
    public var seed = 0
    public var offset = 0
    public var limit = 60

    public init() {}

    public var items: [String: String] {
        var q = ["sort": sort.rawValue, "offset": String(offset), "limit": String(min(100, max(1, limit)))]
        if sort == .shuffle { q["seed"] = String(seed) }
        let s = search.trimmingCharacters(in: .whitespaces)
        if !s.isEmpty { q["search"] = s }
        if !tags.isEmpty { q["tag"] = tags.joined(separator: ",") }
        if let model { q["model"] = model }
        if let album { q["album"] = album }
        if favorites { q["favorites"] = "true" }
        return q
    }
}

extension OdysseusClient {
    public func galleryLibrary(_ query: GalleryQuery) async throws -> GalleryPage {
        try await getJSON("api/gallery/library", query: query.items)
    }

    public func galleryAlbums() async throws -> [GalleryAlbum] {
        struct Reply: Decodable { var albums: [GalleryAlbum] }
        let reply: Reply = try await getJSON("api/gallery/albums")
        return reply.albums
    }

    /// Returns the new album's id.
    public func createGalleryAlbum(name: String) async throws -> String {
        struct Body: Encodable { var name: String }
        struct Reply: Decodable { var id: String }
        let reply: Reply = try await sendJSON("api/gallery/albums", body: Body(name: name))
        return reply.id
    }

    /// `coverID` sets the album cover; nil fields are left unchanged.
    public func updateGalleryAlbum(id: String, name: String? = nil, coverID: String? = nil) async throws {
        struct Body: Encodable { var name: String?; var coverId: String? }
        let _: Ignored = try await sendJSON("api/gallery/albums/\(id)", method: "PUT", body: Body(name: name, coverId: coverID))
    }

    /// Photos inside stay in the library.
    public func deleteGalleryAlbum(id: String) async throws {
        try await call("api/gallery/albums/\(id)", method: "DELETE")
    }

    public func addToGalleryAlbum(id: String, imageIDs: [String]) async throws {
        struct Body: Encodable { var imageIds: [String] }
        let _: Ignored = try await sendJSON("api/gallery/albums/\(id)/add", body: Body(imageIds: imageIDs))
    }

    /// A duplicate (same SHA-256 for this user) comes back with `duplicate == true`, not an error.
    public func uploadGalleryFile(_ file: URL, albumID: String? = nil) async throws -> GalleryUploadResult {
        try await upload("api/gallery/upload", files: [("file", file)],
                         fields: albumID.map { [("album_id", $0)] } ?? [])
    }

    /// PATCH tags (comma-joined), favorite, or album (`""` removes it from its album).
    @discardableResult
    public func patchGalleryImage(id: String, tags: String? = nil, favorite: Bool? = nil,
                                  albumID: String? = nil) async throws -> GalleryImage {
        struct Body: Encodable { var tags: String?; var favorite: Bool?; var albumId: String? }
        return try await sendJSON("api/gallery/\(id)", method: "PATCH",
                                  body: Body(tags: tags, favorite: favorite, albumId: albumID))
    }

    /// Flips the favorite flag; returns the new value.
    public func toggleGalleryFavorite(id: String) async throws -> Bool {
        struct Reply: Decodable { var favorite: Bool }
        let reply: Reply = try await send(request("api/gallery/\(id)/favorite", method: "POST"))
        return reply.favorite
    }

    /// The name lives in the `prompt` column.
    public func renameGalleryImage(id: String, name: String) async throws {
        struct Body: Encodable { var name: String }
        let _: Ignored = try await sendJSON("api/gallery/\(id)/rename", body: Body(name: name))
    }

    /// Clockwise degrees: 90, -90, 180.
    public func rotateGalleryImage(id: String, angle: Int) async throws {
        struct Body: Encodable { var angle: Int }
        let _: Ignored = try await sendJSON("api/gallery/\(id)/rotate", body: Body(angle: angle))
    }

    public func deleteGalleryImage(id: String) async throws {
        try await call("api/gallery/\(id)", method: "DELETE")
    }

    /// The server's .zip of the given images (named after each prompt).
    public func galleryZip(ids: [String]) async throws -> Data {
        struct Body: Encodable { var ids: [String] }
        var req = request("api/gallery/download-zip", method: "POST")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONEncoder().encode(Body(ids: ids))
        return try await raw(req, check: true).0
    }

    /// Vision-model tagging. The server answers 200 with `{error}` when vision is off,
    /// which this throws as `.http(200, message)`.
    public func aiTagGalleryImage(id: String) async throws -> String {
        try Self.aiTagReply(try await raw(request("api/gallery/\(id)/ai-tag", method: "POST"), check: true).0)
    }

    static func aiTagReply(_ data: Data) throws -> String {
        struct Reply: Decodable { var ok: Bool?; var aiTags: String?; var error: String? }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let reply = try decoder.decode(Reply.self, from: data)
        guard reply.ok == true else { throw OdysseusError.http(status: 200, body: reply.error ?? "AI tagging failed") }
        return reply.aiTags ?? ""
    }

    /// Ids of untagged photos (optionally in one album) to feed to `aiTagGalleryImage`.
    public func galleryUntagged(albumID: String? = nil) async throws -> [String] {
        struct Reply: Decodable { var imageIds: [String] }
        let query = albumID.map { [URLQueryItem(name: "album_id", value: $0)] } ?? []
        let reply: Reply = try await send(request("api/gallery/ai-tag-batch", method: "POST", query: query))
        return reply.imageIds
    }

    /// Clears AI tags on one image, or on every image when `imageID` is nil.
    public func clearGalleryAITags(imageID: String? = nil) async throws {
        let query = imageID.map { [URLQueryItem(name: "image_id", value: $0)] } ?? []
        _ = try await raw(request("api/gallery/clear-ai-tags", method: "POST", query: query), check: true)
    }
}
