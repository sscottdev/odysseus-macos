import AVFoundation
import AppKit
import CoreTransferable
import ImageIO
import OdysseusKit
import Quartz
import SwiftUI
import UniformTypeIdentifiers

/// Local copies of gallery images (for Quick Look, drag-out and Save), downscaled
/// thumbnails, and the folder walk used by uploads.
enum GalleryFiles {
    static let cacheRoot = FileManager.default.temporaryDirectory.appending(path: "OdysseusGallery", directoryHint: .isDirectory)

    static func isCached(_ url: URL) -> Bool {
        url.standardizedFileURL.path.hasPrefix(cacheRoot.standardizedFileURL.path)
    }

    /// Readable file name: the photo's label (sanitised like the server's zip) + extension.
    static func niceName(_ img: GalleryImage) -> String {
        let base = String(img.label.replacing(/[^\w\-. ]+/, with: "").prefix(60)).trimmingCharacters(in: .whitespaces)
        let ext = img.fileExtension.isEmpty ? "png" : img.fileExtension
        return "\(base.isEmpty ? img.id : base).\(ext)"
    }

    /// Server path with a cache-buster: generated-image bytes are cached `immutable`,
    /// but rotate rewrites them in place, so key on `updated_at` like the web's `?t=`.
    static func versionQuery(_ img: GalleryImage) -> [String: String] {
        ["t": img.updatedAt ?? ""]
    }

    static func path(_ img: GalleryImage) -> String {
        img.url.hasPrefix("/") ? String(img.url.dropFirst()) : img.url
    }

    /// Downloads once per version into the temp cache and returns the file.
    static func local(_ img: GalleryImage, client: OdysseusClient) async throws -> URL {
        let version = (img.updatedAt ?? "0").filter(\.isNumber)
        let dir = cacheRoot.appending(path: "\(img.id)-\(version)", directoryHint: .isDirectory)
        let file = dir.appending(path: niceName(img))
        if FileManager.default.fileExists(atPath: file.path) { return file }
        let data = try await client.data(path(img), query: versionQuery(img))
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try data.write(to: file, options: .atomic)
        return file
    }

    /// Every image/video under `folder`, recursively (web: _walkEntryForImages).
    static func media(in folder: URL) -> [URL] {
        let walker = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey],
                                                    options: [.skipsHiddenFiles])
        var out: [URL] = []
        while let url = walker?.nextObject() as? URL {
            if GalleryImage.isMedia(url) { out.append(url) }
        }
        return out.sorted { $0.path < $1.path }
    }

    // MARK: Thumbnails

    @MainActor private static let thumbs = NSCache<NSString, NSImage>()

    @MainActor static func cachedThumb(_ key: String) -> NSImage? { thumbs.object(forKey: key as NSString) }

    /// A `maxPixel`-bounded image (EXIF-rotated); a frame grab for videos.
    @MainActor
    static func thumbnail(_ img: GalleryImage, maxPixel: Int, client: OdysseusClient) async -> NSImage? {
        let key = "\(img.id)|\(img.updatedAt ?? "")|\(maxPixel)"
        if let hit = thumbs.object(forKey: key as NSString) { return hit }
        let cg: CGImage?
        if img.isVideo {
            let url = client.url(img.url)
            cg = await videoFrame(url, maxPixel: maxPixel)
        } else {
            guard let data = try? await client.data(path(img), query: versionQuery(img)) else { return nil }
            cg = await Task.detached { downsample(data, maxPixel: maxPixel) }.value
        }
        guard let cg else { return nil }
        let image = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        thumbs.setObject(image, forKey: key as NSString)
        return image
    }

    nonisolated static func downsample(_ data: Data, maxPixel: Int) -> CGImage? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
        ]
        return CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary)
    }

    nonisolated static func videoFrame(_ url: URL, maxPixel: Int) async -> CGImage? {
        let gen = AVAssetImageGenerator(asset: asset(url))
        gen.appliesPreferredTrackTransform = true
        gen.maximumSize = CGSize(width: maxPixel, height: maxPixel)
        return try? await gen.image(at: .zero).image
    }

    /// Remote asset that carries the session cookie (the image route needs auth).
    nonisolated static func asset(_ url: URL) -> AVURLAsset {
        AVURLAsset(url: url, options: [AVURLAssetHTTPCookiesKey: HTTPCookieStorage.shared.cookies(for: url) ?? []])
    }

    // MARK: Save panels

    /// Single photo → NSSavePanel with its readable name.
    @MainActor
    static func save(_ img: GalleryImage, client: OdysseusClient) async throws -> Bool {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = niceName(img)
        guard panel.runModal() == .OK, let dest = panel.url else { return false }
        let src = try await local(img, client: client)
        try? FileManager.default.removeItem(at: dest)
        try FileManager.default.copyItem(at: src, to: dest)
        return true
    }

    /// Many photos → one server-built zip (web: _bulkDownload, /api/gallery/download-zip).
    @MainActor
    static func saveZip(_ ids: [String], client: OdysseusClient) async throws -> Bool {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "gallery-photos.zip"
        panel.allowedContentTypes = [.zip]
        guard panel.runModal() == .OK, let dest = panel.url else { return false }
        let data = try await client.galleryZip(ids: ids)
        try data.write(to: dest, options: .atomic)
        return true
    }

    /// Upload picker: files and whole folders (folders become albums).
    @MainActor
    static func pickUploads(folders: Bool = true) -> [URL] {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseFiles = true
        panel.canChooseDirectories = folders
        panel.allowedContentTypes = [.image, .movie]
        panel.prompt = "Upload"
        panel.message = folders ? "Choose photos or videos. A folder becomes an album." : "Choose photos or videos."
        return panel.runModal() == .OK ? panel.urls : []
    }
}

/// Drag a photo out to Finder (or any app): the file is downloaded on drop.
struct GalleryDragItem: Transferable {
    let image: GalleryImage
    let client: OdysseusClient

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .image) { item in
            SentTransferredFile(try await GalleryFiles.local(item.image, client: item.client))
        }
        .exportingCondition { !$0.image.isVideo }
        FileRepresentation(exportedContentType: .movie) { item in
            SentTransferredFile(try await GalleryFiles.local(item.image, client: item.client))
        }
        .exportingCondition { $0.image.isVideo }
    }
}

/// Quick Look for gallery photos. QLPreviewPanel finds its controller on the
/// responder chain, so this responder slots in right after the key window.
@MainActor
final class GalleryQuickLook: NSResponder, @preconcurrency QLPreviewPanelDataSource {
    static let shared = GalleryQuickLook()
    private var urls: [URL] = []

    static var isVisible: Bool { QLPreviewPanel.sharedPreviewPanelExists() && QLPreviewPanel.shared().isVisible }

    func toggle(_ urls: [URL], index: Int) {
        if Self.isVisible {
            QLPreviewPanel.shared().orderOut(nil)
            return
        }
        guard !urls.isEmpty, let window = NSApp.keyWindow else { return }
        self.urls = urls
        if window.nextResponder !== self {
            nextResponder = window.nextResponder
            window.nextResponder = self
        }
        let panel = QLPreviewPanel.shared()!
        panel.makeKeyAndOrderFront(nil)
        panel.reloadData()
        panel.currentPreviewItemIndex = min(index, urls.count - 1)
    }

    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { true }

    // AppKit calls these on the main thread; the informal protocol just isn't annotated.
    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        MainActor.assumeIsolated {
            panel.dataSource = self
        }
    }

    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        MainActor.assumeIsolated {
            panel.dataSource = nil
        }
    }

    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { urls.count }

    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! {
        urls[index] as NSURL
    }
}
