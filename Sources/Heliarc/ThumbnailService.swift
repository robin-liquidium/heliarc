import AppKit
import HeliarcCore
import ImageIO
import OSLog
import ScreenCaptureKit
import UniformTypeIdentifiers

final class CachedImage: NSObject {
    let cgImage: CGImage
    let accent: AccentPalette?

    init(cgImage: CGImage, accent: AccentPalette?) {
        self.cgImage = cgImage
        self.accent = accent
    }

    var byteCost: Int {
        cgImage.bytesPerRow * cgImage.height
    }
}

final class ThumbnailService {
    private struct CaptureRequest {
        let tab: BrowserTab
        let key: String
        let isCurrent: () -> Bool
        let completion: (CachedImage?) -> Void
    }

    private let logger = Logger(subsystem: "build.robin.heliarc", category: "thumbnails")
    private let images = NSCache<NSString, CachedImage>()
    private let ioQueue = DispatchQueue(label: "build.robin.heliarc.thumbnail-cache", qos: .utility)
    private let cacheDirectory: URL
    private var limiter = CaptureLimiter<String>()
    private let captureCooldown: TimeInterval = 3
    private let maxDiskBytes = 6 * 1_024 * 1_024
    private let maxDiskFiles = 40
    private let maxPixelDimension = 440

    private static let supportsHEIC: Bool = {
        guard let types = CGImageDestinationCopyTypeIdentifiers() as? [String] else { return false }
        return types.contains(UTType.heic.identifier)
    }()

    init() {
        images.countLimit = 10
        images.totalCostLimit = 3 * 1_024 * 1_024
        cacheDirectory = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("build.robin.heliarc", isDirectory: true)
            .appendingPathComponent("thumbnails", isDirectory: true)
        try? FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
    }

    var hasPermission: Bool { CGPreflightScreenCaptureAccess() }

    @discardableResult
    func requestPermission() -> Bool {
        CGRequestScreenCaptureAccess()
    }

    /// Synchronous in-memory lookup so already-cached cards appear on frame 0 with zero flicker.
    func cachedInMemory(for tabs: [BrowserTab]) -> [String: CachedImage] {
        var hits: [String: CachedImage] = [:]
        hits.reserveCapacity(tabs.count)
        for tab in tabs {
            let key = cacheKey(for: tab)
            if let cached = images.object(forKey: key as NSString) {
                hits[tab.id] = cached
            }
        }
        return hits
    }

    func loadMissing(_ tabs: [BrowserTab], excluding alreadyLoaded: Set<String>, completion: @escaping ([String: CachedImage]) -> Void) {
        let missing = tabs.filter { !alreadyLoaded.contains($0.id) }
        guard !missing.isEmpty else { return }
        ioQueue.async {
            autoreleasepool {
                var loaded: [String: CachedImage] = [:]
                for tab in missing {
                    let key = self.cacheKey(for: tab)
                    if let cached = self.images.object(forKey: key as NSString) {
                        loaded[tab.id] = cached
                        continue
                    }
                    guard let cgImage = self.decodeFromDisk(key: key) else { continue }
                    let accent = AccentColorExtractor.extract(from: cgImage)
                    let entry = CachedImage(cgImage: cgImage, accent: accent)
                    self.images.setObject(entry, forKey: key as NSString, cost: entry.byteCost)
                    loaded[tab.id] = entry
                }
                guard !loaded.isEmpty else { return }
                DispatchQueue.main.async { completion(loaded) }
            }
        }
    }

    func capture(
        _ tab: BrowserTab,
        isCurrent: @escaping () -> Bool,
        completion: @escaping (CachedImage?) -> Void
    ) {
        guard hasPermission else {
            completion(nil)
            return
        }
        let key = cacheKey(for: tab)
        guard limiter.begin(key, at: Date(), cooldown: captureCooldown) else {
            completion(nil)
            return
        }
        let request = CaptureRequest(
            tab: tab,
            key: key,
            isCurrent: isCurrent,
            completion: completion
        )
        startCapture(request)
    }

    private func startCapture(_ request: CaptureRequest) {
        let started = CFAbsoluteTimeGetCurrent()
        guard let targetWindowID = frontmostHeliumWindow()?.id else {
            finishCapture(request, image: nil)
            return
        }

        SCShareableContent.getExcludingDesktopWindows(true, onScreenWindowsOnly: true) { [weak self] content, error in
            guard let self else { return }
            guard error == nil, let content,
                  let window = content.windows.first(where: { $0.windowID == targetWindowID }) else {
                DispatchQueue.main.async {
                    self.finishCapture(request, image: nil)
                }
                return
            }

            let configuration = SCStreamConfiguration()
            configuration.width = self.maxPixelDimension
            let aspectHeight = Int(Double(self.maxPixelDimension) * window.frame.height / max(window.frame.width, 1))
            configuration.height = max(248, min(330, aspectHeight))
            configuration.queueDepth = 1
            configuration.showsCursor = false
            configuration.scalesToFit = true
            configuration.preservesAspectRatio = true
            configuration.ignoreShadowsSingleWindow = true
            configuration.shouldBeOpaque = true

            let filter = SCContentFilter(desktopIndependentWindow: window)
            SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration) { [weak self] image, error in
                guard let self else { return }
                guard error == nil, let image else {
                    DispatchQueue.main.async {
                        self.finishCapture(request, image: nil)
                    }
                    return
                }
                // Compute accent off the main thread before delivering.
                let accent = AccentColorExtractor.extract(from: image)
                let entry = CachedImage(cgImage: image, accent: accent)
                DispatchQueue.main.async {
                    guard request.isCurrent() else {
                        self.finishCapture(request, image: nil, captured: false)
                        return
                    }
                    self.store(entry, key: request.key)
                    let elapsed = Int((CFAbsoluteTimeGetCurrent() - started) * 1_000)
                    self.logger.debug("Captured thumbnail in \(elapsed, privacy: .public) ms")
                    self.finishCapture(request, image: entry, captured: true)
                }
            }
        }
    }

    private func finishCapture(_ request: CaptureRequest, image: CachedImage?, captured: Bool = false) {
        limiter.finish(request.key, at: Date(), captured: captured)
        request.completion(image)
    }

    private func store(_ entry: CachedImage, key: String) {
        images.setObject(entry, forKey: key as NSString, cost: entry.byteCost)
        let cgImage = entry.cgImage
        ioQueue.async {
            autoreleasepool {
                self.writeToDisk(cgImage, key: key)
                self.pruneDiskCache()
            }
        }
    }

    private func decodeFromDisk(key: String) -> CGImage? {
        let heicURL = cacheDirectory.appendingPathComponent("\(key).heic")
        let jpgURL = cacheDirectory.appendingPathComponent("\(key).jpg")
        let url: URL
        if FileManager.default.fileExists(atPath: heicURL.path) {
            url = heicURL
        } else if FileManager.default.fileExists(atPath: jpgURL.path) {
            url = jpgURL
        } else {
            return nil
        }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelDimension,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    private func writeToDisk(_ image: CGImage, key: String) {
        let useHEIC = Self.supportsHEIC
        let ext = useHEIC ? "heic" : "jpg"
        let uti = (useHEIC ? UTType.heic.identifier : UTType.jpeg.identifier) as CFString
        let quality: CGFloat = useHEIC ? 0.55 : 0.62
        let targetURL = cacheDirectory.appendingPathComponent("\(key).\(ext)")
        let tempURL = cacheDirectory.appendingPathComponent(".\(key).\(ext).tmp")

        guard let destination = CGImageDestinationCreateWithURL(tempURL as CFURL, uti, 1, nil) else { return }
        let properties: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: quality,
        ]
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            try? FileManager.default.removeItem(at: tempURL)
            return
        }
        guard rename(tempURL.path, targetURL.path) == 0 else {
            try? FileManager.default.removeItem(at: tempURL)
            return
        }
        if useHEIC {
            // Remove any legacy .jpg duplicate only after the new .heic is atomically installed.
            try? FileManager.default.removeItem(at: cacheDirectory.appendingPathComponent("\(key).jpg"))
        }
    }

    private func cacheKey(for tab: BrowserTab) -> String {
        CacheKey.thumbnail(tabID: tab.id, url: tab.url)
    }

    private func pruneDiskCache() {
        CachePruningPolicy.prune(directory: cacheDirectory, maximumCount: maxDiskFiles, maximumBytes: maxDiskBytes)
    }
}
