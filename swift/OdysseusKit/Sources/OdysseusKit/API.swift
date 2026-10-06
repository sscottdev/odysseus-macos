import Foundation

// Building blocks for the per-area API files (API+Notes.swift, API+Tasks.swift, …).
// Each feature area extends OdysseusClient in its own file using these, so areas
// never edit shared code. Responses decode with .convertFromSnakeCase.

extension OdysseusClient {
    /// GET returning a typed body. `JSONValue` works for loosely shaped replies.
    public func getJSON<T: Decodable>(_ path: String, query: [String: String] = [:]) async throws -> T {
        try await send(request(path, query: query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }))
    }

    /// POST/PUT/PATCH/DELETE with a JSON body (keys converted to snake_case).
    public func sendJSON<T: Decodable>(_ path: String, method: String = "POST", body: some Encodable) async throws -> T {
        var req = request(path, method: method)
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        req.httpBody = try encoder.encode(body)
        return try await send(req)
    }

    /// POST/PUT/PATCH/DELETE with form fields (many FastAPI routes use Form(...)).
    public func sendForm<T: Decodable>(_ path: String, method: String = "POST", fields: [(String, String)]) async throws -> T {
        try await send(request(path, method: method, form: fields))
    }

    /// Any method, reply ignored; throws on a non-2xx status.
    public func call(_ path: String, method: String, fields: [(String, String)]? = nil) async throws {
        _ = try await raw(request(path, method: method, form: fields), check: true)
    }

    /// Multipart upload (files plus optional fields), e.g. /api/upload, /api/gallery/upload.
    public func upload<T: Decodable>(_ path: String, files: [(field: String, url: URL)],
                                     fields: [(String, String)] = []) async throws -> T {
        let boundary = "odysseus-\(UUID().uuidString)"
        var body = Data()
        func line(_ s: String) { body.append(Data((s + "\r\n").utf8)) }
        for (name, value) in fields {
            line("--\(boundary)")
            line("Content-Disposition: form-data; name=\"\(name)\"")
            line("")
            line(value)
        }
        for file in files {
            line("--\(boundary)")
            line("Content-Disposition: form-data; name=\"\(file.field)\"; filename=\"\(file.url.lastPathComponent)\"")
            line("Content-Type: application/octet-stream")
            line("")
            body.append(try Data(contentsOf: file.url))
            line("")
        }
        line("--\(boundary)--")
        var req = request(path, method: "POST")
        req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        req.httpBody = body
        return try await send(req)
    }

    /// Raw bytes (images, exports). Throws on a non-2xx status.
    public func data(_ path: String, query: [String: String] = [:]) async throws -> Data {
        try await raw(request(path, query: query.map { URLQueryItem(name: $0.key, value: $0.value) }), check: true).0
    }

    /// Absolute URL for a server path, e.g. an image `src` the API returns.
    public func url(_ path: String) -> URL {
        path.hasPrefix("http") ? URL(string: path)! : baseURL.appending(path: path.hasPrefix("/") ? String(path.dropFirst()) : path)
    }
}

/// Decodes any reply shape, for endpoints that return `{ok: true}` or nothing useful.
public struct Ignored: Decodable, Sendable { public init(from decoder: Decoder) throws {} }
