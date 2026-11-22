import SwiftUI
import UIKit
import ImageIO

/// Thread-safe memory cache of decoded, downsampled images.
final class DecodedImageCache: @unchecked Sendable {
    private let cache = NSCache<NSString, UIImage>()
    init(megabytes: Int) { cache.totalCostLimit = megabytes << 20 }
    func get(_ key: String) -> UIImage? { cache.object(forKey: key as NSString) }
    func set(_ image: UIImage, for key: String) {
        let pixels = image.size.width * image.size.height * image.scale * image.scale
        cache.setObject(image, forKey: key as NSString, cost: Int(pixels * 4))
    }
}

/// Image loading for feeds: a disk-backed URL cache (rows scrolled back into view do not refetch),
/// decoding + downsampling off the main thread to the size actually drawn, a memory cache of decoded
/// images, and one request per URL however many rows ask for it. Replaces `AsyncImage`, which has no
/// cache of decoded images and re-shows its placeholder each time a lazy row is recreated.
actor ImagePipeline {
    static let shared = ImagePipeline()

    /// Decoded size is computed for 3× screens so the cache key does not depend on the view's scale.
    static let pixelScale: CGFloat = 3
    nonisolated let memory = DecodedImageCache(megabytes: 120)
    private let session: URLSession
    private var inFlight: [String: Task<UIImage?, Never>] = [:]

    init() {
        let config = URLSessionConfiguration.default
        let directory = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("images", isDirectory: true)
        config.urlCache = URLCache(memoryCapacity: 16 << 20, diskCapacity: 400 << 20, directory: directory)
        config.requestCachePolicy = .returnCacheDataElseLoad
        config.timeoutIntervalForRequest = 30
        config.httpMaximumConnectionsPerHost = 6
        session = URLSession(configuration: config)
    }

    nonisolated static func key(_ url: URL, points: CGFloat) -> String { "\(Int(points))|\(url.absoluteString)" }

    nonisolated func cached(_ url: URL, points: CGFloat) -> UIImage? {
        memory.get(Self.key(url, points: points))
    }

    func image(_ url: URL, points: CGFloat) async -> UIImage? {
        let key = Self.key(url, points: points)
        if let hit = memory.get(key) { return hit }
        if let running = inFlight[key] { return await running.value }
        let session = self.session
        let maxPixel = Int(points * Self.pixelScale)
        let task = Task.detached(priority: .userInitiated) { () -> UIImage? in
            guard let (data, response) = try? await session.data(from: url),
                  (response as? HTTPURLResponse).map({ (200..<300).contains($0.statusCode) }) ?? true else { return nil }
            return Self.downsample(data, maxPixel: maxPixel)
        }
        inFlight[key] = task
        let image = await task.value
        inFlight[key] = nil
        if let image { memory.set(image, for: key) }
        return image
    }

    nonisolated static func downsample(_ data: Data, maxPixel: Int) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else {
            return nil
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: max(maxPixel, 1),
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return UIImage(cgImage: image, scale: ImagePipeline.pixelScale, orientation: .up)
    }
}

/// Remote image with a fixed-size placeholder. The caller sets the frame; with `fill` the image covers it.
/// A cached image is shown in the very first frame, so rows scrolled back into view never flash or resize.
struct RemoteImage: View {
    let url: URL?
    /// Longest side the image is drawn at, in points (decoding size).
    let points: CGFloat
    var fill = true
    var placeholder: Color = Theme.surface

    @State private var image: UIImage?

    init(url: URL?, points: CGFloat, fill: Bool = true, placeholder: Color = Theme.surface) {
        self.url = url
        self.points = points
        self.fill = fill
        self.placeholder = placeholder
        _image = State(initialValue: url.flatMap { ImagePipeline.shared.cached($0, points: points) })
    }

    var body: some View {
        placeholder
            .overlay {
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .aspectRatio(contentMode: fill ? .fill : .fit)
                        .transition(.opacity)
                }
            }
            .clipped()
            .task(id: url) {
                guard let url else { image = nil; return }
                if let hit = ImagePipeline.shared.cached(url, points: points) { image = hit; return }
                let loaded = await ImagePipeline.shared.image(url, points: points)
                guard !Task.isCancelled else { return }
                withAnimation(.easeOut(duration: 0.15)) { image = loaded }
            }
    }
}

/// Image inside article text: unknown aspect ratio, so a placeholder of fixed height is shown until the
/// image is decoded, then the image at its own ratio.
struct InlineRemoteImage: View {
    let url: URL
    let points: CGFloat
    @State private var image: UIImage?

    init(url: URL, points: CGFloat) {
        self.url = url
        self.points = points
        _image = State(initialValue: ImagePipeline.shared.cached(url, points: points))
    }

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image).resizable().scaledToFit()
            } else {
                Theme.surface.frame(height: 200)
            }
        }
        .task(id: url) {
            guard image == nil else { return }
            image = await ImagePipeline.shared.image(url, points: points)
        }
    }
}
