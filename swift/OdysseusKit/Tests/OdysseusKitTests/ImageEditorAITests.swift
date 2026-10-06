import Foundation
import Synchronization
import Testing
@testable import OdysseusKit

/// Own stub so this suite never races other suites over shared stub state.
private final class ImageEditorStub: URLProtocol {
    struct Reply: Sendable { var status = 200; var body = Data() }
    static let state = Mutex<(reply: Reply, captured: [(URLRequest, Data)])>((Reply(), []))

    static func reset(_ reply: Reply) { state.withLock { $0 = (reply, []) } }
    static var last: (URLRequest, Data)? { state.withLock { $0.captured.last } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        var body = request.httpBody ?? Data()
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
        let reply = Self.state.withLock { s in
            s.captured.append((request, body))
            return s.reply
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: reply.status, httpVersion: "HTTP/1.1", headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: reply.body)
        client?.urlProtocolDidFinishLoading(self)
    }
}

@Suite(.serialized) struct ImageEditorAITests {
    private func client() -> OdysseusClient {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ImageEditorStub.self]
        return OdysseusClient(baseURL: URL(string: "http://odysseus.test:7860")!, configuration: config)
    }

    private func sent(_ body: Data) throws -> [String: Any] {
        try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
    }

    private let png = Data([0x89, 0x50, 0x4E, 0x47])
    private var okReply: ImageEditorStub.Reply { .init(body: Data(#"{"image":"iVBORw=="}"#.utf8)) }

    @Test func inpaintSendsImageMaskAndChosenEndpoint() async throws {
        ImageEditorStub.reset(okReply)
        let choice = ImageEditorModelChoice(endpoint: "http://gpu:8000/v1", model: "sdxl-inpaint", label: "x",
                                            usable: true, inpaint: true, prefersInpaint: true)
        let out = try await client().imageEditorRun(
            .inpaint(mask: Data([1, 2]), prompt: "a red door", width: 640, height: 480, strength: 0.75),
            image: png, choice: choice)
        #expect(out == Data(base64Encoded: "iVBORw=="))
        let (req, body) = try #require(ImageEditorStub.last)
        #expect(req.url?.path == "/api/image/inpaint")
        #expect(req.httpMethod == "POST")
        #expect(req.value(forHTTPHeaderField: "Content-Type") == "application/json")
        let json = try sent(body)
        #expect(json["image"] as? String == png.base64EncodedString())
        #expect(json["mask"] as? String == Data([1, 2]).base64EncodedString())
        #expect(json["prompt"] as? String == "a red door")
        #expect(json["width"] as? Int == 640 && json["height"] as? Int == 480)
        #expect(json["strength"] as? Double == 0.75)
        #expect(json["feather"] as? Int == 0)
        #expect(json["_endpoint"] as? String == "http://gpu:8000/v1")
        #expect(json["_model"] as? String == "sdxl-inpaint")
    }

    @Test func toolsWithoutAModelNeverSendOne() throws {
        let choice = ImageEditorModelChoice(endpoint: "e", model: "m", label: "", usable: true, inpaint: true, prefersInpaint: false)
        let rembg = ImageEditorOperation.removeBackground(hint: Data([9])).payload(image: png, choice: choice)
        #expect(rembg["hint_mask"] == .string(Data([9]).base64EncodedString()))
        #expect(rembg["_endpoint"] == nil)
        #expect(ImageEditorOperation.removeBackground(hint: nil).payload(image: png)["hint_mask"] == nil)
        #expect(ImageEditorOperation.sharpen(amount: 65).payload(image: png)["amount"] == .number(65))
        #expect(ImageEditorOperation.upscale(scale: 4).payload(image: png)["scale"] == .number(4))
        #expect(ImageEditorOperation.denoise(strength: 0.55).payload(image: png)["strength"] == .number(0.55))
        #expect(ImageEditorOperation.enhanceFace.payload(image: png).keys.sorted() == ["image"])
        let harm = ImageEditorOperation.harmonize(prompt: "p", colorMatch: 0.65, seamFix: 0, bodyMask: Data([3]), seamMask: nil)
            .payload(image: png, choice: choice)
        #expect(harm["color_match"] == .number(0.65) && harm["seam_fix"] == .number(0))
        #expect(harm["body_mask"] == .string(Data([3]).base64EncodedString()) && harm["seam_mask"] == nil)
        #expect(harm["_endpoint"] == .string("e") && harm["_model"] == .string("m"))
        #expect(ImageEditorOperation.harmonize(prompt: "", colorMatch: 0, seamFix: 0, bodyMask: Data(), seamMask: nil).path == "api/image/harmonize")
        #expect(ImageEditorOperation.upscale(scale: 2).path == "api/image/upscale-local")
        #expect(ImageEditorOperation.removeBackground(hint: nil).path == "api/image/remove-bg")
    }

    @Test func okReplyWithErrorThrowsAndSpotsTheMissingPackage() async throws {
        ImageEditorStub.reset(.init(body: Data(#"{"error":"No background removal model available. Install rembg: pip install rembg"}"#.utf8)))
        let error = await #expect(throws: ImageEditorAIError.self) {
            _ = try await client().imageEditorRun(.removeBackground(hint: nil), image: png)
        }
        #expect(error?.missingPackage == "rembg")
        #expect(ImageEditorAIError("realesrgan not installed. Install it from Cookbook").missingPackage == "realesrgan")
        #expect(ImageEditorAIError("boom").missingPackage == nil)
    }

    @Test func httpErrorsSurfaceTheDetail() async throws {
        ImageEditorStub.reset(.init(status: 400, body: Data(#"{"detail":"No image generation endpoint configured. Serve a diffusion model via Cookbook first."}"#.utf8)))
        let error = await #expect(throws: ImageEditorAIError.self) {
            _ = try await client().imageEditorRun(.inpaint(mask: Data(), prompt: "x", width: 1, height: 1, strength: 1), image: png)
        }
        #expect(error?.message.hasPrefix("No image generation endpoint") == true)
        #expect(error?.needsImageServer == true)
        ImageEditorStub.reset(.init(status: 502, body: Data("bad gateway".utf8)))
        let plain = await #expect(throws: ImageEditorAIError.self) {
            _ = try await client().imageEditorRun(.sharpen(amount: 50), image: png)
        }
        #expect(plain?.message == "Server error 502")
    }

    @Test func styleTransferPostsMultipart() async throws {
        ImageEditorStub.reset(okReply)
        _ = try await client().imageEditorStyleTransfer(image: png, prompt: "oil painting", strength: 0.55)
        let (req, body) = try #require(ImageEditorStub.last)
        #expect(req.url?.path == "/api/gallery/style-transfer")
        #expect(req.value(forHTTPHeaderField: "Content-Type")?.hasPrefix("multipart/form-data; boundary=") == true)
        let text = String(decoding: body, as: UTF8.self)
        #expect(text.contains(#"name="image"; filename="style.png""#))
        #expect(text.contains("name=\"prompt\"\r\n\r\noil painting"))
        #expect(text.contains("name=\"strength\"\r\n\r\n0.55"))
    }

    @Test func samMaskSendsPointsAndTreatsMissingBBoxAsEmpty() async throws {
        ImageEditorStub.reset(.init(body: Data(#"{"mask":"AAEC","bbox":[1,2,3,4],"grounding":{"label":"cat"}}"#.utf8)))
        let found = try await client().imageEditorMask(image: png, points: [(x: 10, y: 20, label: 1)])
        #expect(found.mask == Data(base64Encoded: "AAEC") && found.label == "cat")
        let json = try sent(try #require(ImageEditorStub.last).1)
        let points = try #require(json["points"] as? [[String: Any]])
        #expect(points.first?["x"] as? Int == 10 && points.first?["label"] as? Int == 1)
        #expect(json["text"] == nil)

        ImageEditorStub.reset(.init(body: Data(#"{"mask":"AAEC","bbox":null}"#.utf8)))
        #expect(try await client().imageEditorMask(image: png, text: "dog").mask == nil)
        #expect(try sent(try #require(ImageEditorStub.last).1)["text"] as? String == "dog")
    }

    @Test func replaceUploadsTheImageField() async throws {
        ImageEditorStub.reset(.init(body: Data(#"{"ok":true,"width":320,"height":200}"#.utf8)))
        let file = FileManager.default.temporaryDirectory.appending(path: "edited-\(UUID().uuidString).png")
        try png.write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let size = try await client().replaceGalleryImage(id: "img-1", file: file)
        #expect(size.width == 320 && size.height == 200)
        let (req, body) = try #require(ImageEditorStub.last)
        #expect(req.url?.path == "/api/gallery/img-1/replace")
        #expect(String(decoding: body, as: UTF8.self).contains(#"name="image"; filename=""#))
    }

    @Test func modelPickerKeepsImageCapableModels() throws {
        let json = """
        [{"id":"a","name":"Apfel","base_url":"http://127.0.0.1:11435/v1","is_enabled":true,
          "models":["apple-foundationmodel","llama3-instruct"],"online":true,"model_type":"llm"},
         {"id":"b","name":"OpenAI","base_url":"https://api.openai.com/v1","is_enabled":true,
          "models":["gpt-4o","dall-e-3","gpt-image-1"],"online":false,"model_type":"llm"},
         {"id":"c","name":"SDXL Inpaint","base_url":"http://gpu:8000/v1","is_enabled":true,
          "models":[],"online":false,"model_type":"image"},
         {"id":"d","name":"off","base_url":"http://x","is_enabled":false,"models":["flux-dev"],"online":true}]
        """
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let eps = try decoder.decode([ImageEditorEndpoint].self, from: Data(json.utf8))
        let choices = ImageEditorModelChoice.choices(eps)
        #expect(choices.map(\.label) == ["dall-e-3 · OpenAI (offline)", "gpt-image-1 · OpenAI (offline)", "SDXL Inpaint"])
        #expect(choices.map(\.inpaint) == [false, true, true])
        #expect(choices.map(\.usable) == [false, false, true])  // image endpoints are callable even when not pinged
        #expect(choices[2].model == "" && choices[2].prefersInpaint)

        #expect(ImageEditorModelChoice.caps(model: "stabilityai/stable-diffusion-xl-base-1.0", endpointName: "", endpointType: "") == (true, true))
        #expect(ImageEditorModelChoice.caps(model: "sdxl-inpaint", endpointName: "", endpointType: "") == (false, true))
        #expect(ImageEditorModelChoice.caps(model: "claude-sonnet", endpointName: "", endpointType: "image") == (false, false))
        #expect(ImageEditorModelChoice.caps(model: "mystery", endpointName: "my diffusion box", endpointType: "") == (true, true))
    }
}
