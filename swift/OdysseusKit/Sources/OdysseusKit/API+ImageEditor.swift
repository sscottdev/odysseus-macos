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
