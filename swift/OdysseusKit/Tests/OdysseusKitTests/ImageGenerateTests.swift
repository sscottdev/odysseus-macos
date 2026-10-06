import Foundation
import Synchronization
import Testing
@testable import OdysseusKit

/// Own stub so this suite never races ClientTests over StubProtocol's shared state.
private final class ImageGenStub: URLProtocol {
    static let captured = Mutex<(URLRequest, Data)?>(nil)
    static let reply = Data("""
    {"images": [
      {"id": "g1", "filename": "ab12.png", "url": "/api/generated-image/ab12.png", "prompt": "a red fox",
       "model": "flux-dev", "size": "512x512", "quality": "medium", "tags": "", "favorite": false,
       "created_at": "2026-10-06T10:00:00"},
      {"id": null, "url": "https://cdn.example/x.png", "prompt": "a red fox", "model": "dall-e-3",
       "size": "1024x1024", "quality": "medium"}
    ], "error": "Image generation timed out (300s)."}
    """.utf8)

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        var body = Data()
        if let stream = request.httpBodyStream {
            stream.open()
            var buf = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let n = stream.read(&buf, maxLength: buf.count)
                if n <= 0 { break }
                body.append(buf, count: n)
            }
            stream.close()
        }
        Self.captured.withLock { $0 = (request, body) }
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Self.reply)
        client?.urlProtocolDidFinishLoading(self)
    }
}

@Suite struct ImageGenerateTests {
    @Test func generateSendsJSONAndDecodesGalleryEntries() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ImageGenStub.self]
        let client = OdysseusClient(baseURL: URL(string: "http://odysseus.test:7860")!, configuration: config)

        let result = try await client.generateImages(
            ImageGenerateRequest(prompt: "a red fox", model: "flux-dev", size: "512x512", n: 2))

        let (req, body) = try #require(ImageGenStub.captured.withLock { $0 })
        #expect(req.httpMethod == "POST")
        #expect(req.url?.path == "/api/images/generate")
        #expect(req.value(forHTTPHeaderField: "Content-Type") == "application/json")
        #expect(req.timeoutInterval == 660)
        let sent = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        #expect(sent["prompt"] as? String == "a red fox")
        #expect(sent["model"] as? String == "flux-dev")
        #expect(sent["size"] as? String == "512x512")
        #expect(sent["quality"] as? String == "")
        #expect(sent["n"] as? Int == 2)

        #expect(result.images.map(\.id) == ["g1", "https://cdn.example/x.png"])
        #expect(result.images[0].galleryID == "g1" && result.images[1].galleryID == nil)
        #expect(result.images[0].model == "flux-dev")
        #expect(result.error == "Image generation timed out (300s).")
    }

    @Test func imageModelsFollowEndpointTypeThenIdHeuristic() throws {
        let json = """
        [{"endpoint_id": "a", "url": "u", "models": ["llama3", "openai/gpt-5-image", "gpt-4o"],
          "models_extra": ["dall-e-3", "FLUX.1-dev"], "model_type": "llm"},
         {"endpoint_id": "b", "url": "u", "models": ["my-diffuser"], "model_type": "image"}]
        """
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let eps = try decoder.decode([ModelEndpoint].self, from: Data(json.utf8))
        #expect(eps[0].imageModels == ["openai/gpt-5-image", "dall-e-3", "FLUX.1-dev"])
        #expect(eps[1].imageModels == ["my-diffuser"])
    }
}
