import Foundation

// Saving the gallery editor's result (galleryEditor.js #ge-save). "Save as copy"
// reuses `uploadGalleryFile` (API+Gallery.swift).

extension OdysseusClient {
    /// Overwrites a gallery image's file in place (POST /api/gallery/{id}/replace,
    /// multipart field `image`). Returns the new pixel size the server read back.
    @discardableResult
    public func replaceGalleryImage(id: String, file: URL) async throws -> (width: Int?, height: Int?) {
        struct Reply: Decodable { var width: Int?; var height: Int? }
        let reply: Reply = try await upload("api/gallery/\(id)/replace", files: [("image", file)])
        return (reply.width, reply.height)
    }
}

// MARK: - Drafts and projects (routes/editor_draft_routes.py, galleryEditor.js
// `_persistDraft` / `_loadDraftById`, gallery.js `_renderEditorDrafts`)

/// A saved editor project in the Edit tab's "Saved projects" grid.
public struct EditorDraftSummary: Codable, Sendable, Identifiable, Hashable {
    public var id: String
    public var name: String?
    public var sourceImageId: String?
    public var width: Int?
    public var height: Int?
    /// Small JPEG data URL.
    public var thumbnail: String?
    public var createdAt: String?
    public var updatedAt: String?

    enum CodingKeys: String, CodingKey {
        case id, name, width, height, thumbnail
        case sourceImageId = "source_image_id", createdAt = "created_at", updatedAt = "updated_at"
    }
}

/// What a draft save sends. `payload` is the web editor's v2 snapshot (camelCase
/// keys, layers as PNG data URLs), so it must not go through snake_case encoding.
public struct EditorDraftBody: Encodable, Sendable {
    public var name: String
    public var sourceImageId: String?
    public var width: Int
    public var height: Int
    public var payload: JSONValue
    public var thumbnail: String?

    public init(name: String, sourceImageId: String?, width: Int, height: Int, payload: JSONValue, thumbnail: String?) {
        self.name = name; self.sourceImageId = sourceImageId; self.width = width; self.height = height
        self.payload = payload; self.thumbnail = thumbnail
    }

    enum CodingKeys: String, CodingKey {
        case name, width, height, payload, thumbnail
        case sourceImageId = "source_image_id"
    }
}

public enum EditorDraftError: Error, Equatable { case notFound }

extension OdysseusClient {
    public func editorDrafts() async throws -> [EditorDraftSummary] {
        struct Reply: Decodable { var drafts: [EditorDraftSummary]? }
        let r: Reply = try JSONDecoder().decode(Reply.self, from: try await raw(request("api/editor-drafts"), check: true).0)
        return r.drafts ?? []
    }

    /// One draft with its payload.
    public func editorDraft(_ id: String) async throws -> (summary: EditorDraftSummary, payload: JSONValue) {
        struct Reply: Decodable { var payload: JSONValue? }
        let data = try await raw(request("api/editor-drafts/\(id)"), check: true).0
        let summary = try JSONDecoder().decode(EditorDraftSummary.self, from: data)
        return (summary, try JSONDecoder().decode(Reply.self, from: data).payload ?? .null)
    }

    /// Creates a draft and returns its id.
    public func createEditorDraft(_ body: EditorDraftBody) async throws -> String {
        struct Reply: Decodable { var id: String }
        let data = try await raw(draftRequest("api/editor-drafts", method: "POST", body), check: true).0
        return try JSONDecoder().decode(Reply.self, from: data).id
    }

    /// Updates a draft; `EditorDraftError.notFound` when it was deleted meanwhile.
    public func updateEditorDraft(_ id: String, _ body: EditorDraftBody) async throws {
        let (data, status) = try await raw(draftRequest("api/editor-drafts/\(id)", method: "PUT", body))
        if status == 404 { throw EditorDraftError.notFound }
        guard (200..<300).contains(status) else { throw Self.error(status, data) }
    }

    public func deleteEditorDraft(_ id: String) async throws {
        try await call("api/editor-drafts/\(id)", method: "DELETE")
    }

    private func draftRequest(_ path: String, method: String, _ body: EditorDraftBody) throws -> URLRequest {
        var req = request(path, method: method)
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONEncoder().encode(body)
        return req
    }
}
