import AppKit
import HeliarcCore
import ImageIO
import OSLog

final class FaviconService: NSObject, URLSessionDataDelegate, URLSessionTaskDelegate, @unchecked Sendable {
    private struct Callback {
        let tabID: String
        let completion: (String, CachedImage) -> Void
    }

    private struct Pending {
        let origin: URL
        let faviconURL: URL
        var callbacks: [Callback]
    }

    private let logger = Logger(subsystem: "build.robin.heliarc", category: "favicons")
    private let images = NSCache<NSString, CachedImage>()
    private let heliumStore = HeliumFaviconStore()
    private let worker: OperationQueue
    private let cacheDirectory: URL
    private let maxResponseBytes = 128 * 1_024
    private let maxDiskBytes = 6 * 1_024 * 1_024
    private let maxDiskFiles = 512
    private let maxConcurrentRequests = 2
    private var pending: [String: Pending] = [:]
    private var scheduled: [String] = []
    private var taskOrigins: [Int: String] = [:]
    private var buffers: [Int: Data] = [:]
    private var rejectedTasks = Set<Int>()
    private var failedOrigins: [String: Date] = [:]
    private var activeRequests = 0
    private var activeSession: URLSession?

    override init() {
        worker = OperationQueue()
        worker.name = "build.robin.heliarc.favicon-loader"
        worker.maxConcurrentOperationCount = 1
        worker.qualityOfService = .utility
        cacheDirectory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("build.robin.heliarc", isDirectory: true)
            .appendingPathComponent("favicons", isDirectory: true)
        super.init()
        images.countLimit = 48
        images.totalCostLimit = 512 * 1_024
        try? FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var directory = cacheDirectory
        try? directory.setResourceValues(values)
    }

    /// Synchronous in-memory lookup so already-cached favicons appear on frame 0 with zero flicker.
    func cachedInMemory(for tabs: [BrowserTab]) -> [String: CachedImage] {
        var hits: [String: CachedImage] = [:]
        hits.reserveCapacity(tabs.count)
        for tab in tabs {
            guard let origin = FaviconPolicy.originURL(for: tab.url) else { continue }
            let cacheKey = key(for: origin.absoluteString)
            if let entry = images.object(forKey: cacheKey as NSString) {
                hits[tab.id] = entry
            }
        }
        return hits
    }

    func loadMissing(_ tabs: [BrowserTab], excluding alreadyLoaded: Set<String>, completion: @escaping (String, CachedImage) -> Void) {
        let missing = tabs.filter { !alreadyLoaded.contains($0.id) }
        guard !missing.isEmpty else { return }
        worker.addOperation { [weak self] in
            guard let self else { return }
            autoreleasepool {
                defer { self.heliumStore.resetSnapshot() }
                for tab in missing {
                    self.load(tab, completion: completion)
                }
                self.startScheduledRequests()
            }
        }
    }

    func resetCache() {
        worker.addOperation { [weak self] in
            guard let self else { return }
            self.images.removeAllObjects()
            self.failedOrigins.removeAll()
            self.heliumStore.resetSnapshot()
            try? FileManager.default.removeItem(at: self.cacheDirectory)
            try? FileManager.default.createDirectory(at: self.cacheDirectory, withIntermediateDirectories: true)
        }
    }

    private func obtainSession() -> URLSession {
        if let activeSession { return activeSession }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 3
        configuration.timeoutIntervalForResource = 4
        let session = URLSession(configuration: configuration, delegate: self, delegateQueue: worker)
        activeSession = session
        return session
    }

    private func tearDownSessionIfIdle() {
        guard activeRequests == 0, scheduled.isEmpty, pending.isEmpty, let session = activeSession else { return }
        activeSession = nil
        session.finishTasksAndInvalidate()
    }

    private func load(_ tab: BrowserTab, completion: @escaping (String, CachedImage) -> Void) {
        guard let origin = FaviconPolicy.originURL(for: tab.url),
              let faviconURL = FaviconPolicy.faviconURL(for: tab.url) else { return }
        let originKey = origin.absoluteString
        let cacheKey = key(for: originKey)

        if let entry = images.object(forKey: cacheKey as NSString) {
            deliver(entry, tabID: tab.id, completion: completion)
            return
        }

        let diskURL = cacheDirectory.appendingPathComponent(cacheKey)
        if let data = try? Data(contentsOf: diskURL),
           let entry = decode(data) {
            images.setObject(entry, forKey: cacheKey as NSString, cost: entry.byteCost)
            deliver(entry, tabID: tab.id, completion: completion)
            return
        }

        if let failedAt = failedOrigins[originKey], Date().timeIntervalSince(failedAt) < 300 { return }
        failedOrigins[originKey] = nil

        if let data = heliumStore.data(for: tab.url), let entry = decode(data) {
            images.setObject(entry, forKey: cacheKey as NSString, cost: entry.byteCost)
            store(data, at: diskURL)
            deliver(entry, tabID: tab.id, completion: completion)
            return
        }
        let callback = Callback(tabID: tab.id, completion: completion)
        if pending[originKey] != nil {
            pending[originKey]?.callbacks.append(callback)
        } else {
            pending[originKey] = Pending(origin: origin, faviconURL: faviconURL, callbacks: [callback])
            scheduled.append(originKey)
        }
    }

    private func startScheduledRequests() {
        while activeRequests < maxConcurrentRequests, !scheduled.isEmpty {
            let originKey = scheduled.removeFirst()
            guard let request = pending[originKey] else { continue }
            var urlRequest = URLRequest(url: request.faviconURL)
            urlRequest.timeoutInterval = 3
            urlRequest.setValue("image/avif,image/webp,image/png,image/*,*/*;q=0.5", forHTTPHeaderField: "Accept")
            let task = obtainSession().dataTask(with: urlRequest)
            taskOrigins[task.taskIdentifier] = originKey
            buffers[task.taskIdentifier] = Data()
            activeRequests += 1
            task.resume()
        }
        tearDownSessionIfIdle()
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        let length = response.expectedContentLength
        guard let response = response as? HTTPURLResponse,
              (200...299).contains(response.statusCode),
              length <= Int64(maxResponseBytes) else {
            rejectedTasks.insert(dataTask.taskIdentifier)
            completionHandler(.cancel)
            return
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let taskID = dataTask.taskIdentifier
        guard !rejectedTasks.contains(taskID),
              let existing = buffers[taskID],
              existing.count + data.count <= maxResponseBytes else {
            rejectedTasks.insert(taskID)
            buffers[taskID] = nil
            dataTask.cancel()
            return
        }
        buffers[taskID]?.append(data)
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        guard let originKey = taskOrigins[task.taskIdentifier],
              let originalHost = pending[originKey]?.origin.host,
              let destination = request.url,
              destination.host?.caseInsensitiveCompare(originalHost) == .orderedSame,
              destination.scheme == "http" || destination.scheme == "https" else {
            rejectedTasks.insert(task.taskIdentifier)
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        autoreleasepool {
            let taskID = task.taskIdentifier
            guard let originKey = taskOrigins.removeValue(forKey: taskID),
                  let request = pending.removeValue(forKey: originKey) else { return }
            let data = buffers.removeValue(forKey: taskID)
            let rejected = rejectedTasks.remove(taskID) != nil
            activeRequests = max(0, activeRequests - 1)

            if error == nil, !rejected, let data, let entry = decode(data) {
                let cacheKey = key(for: originKey)
                images.setObject(entry, forKey: cacheKey as NSString, cost: entry.byteCost)
                store(data, at: cacheDirectory.appendingPathComponent(cacheKey))
                for callback in request.callbacks {
                    deliver(entry, tabID: callback.tabID, completion: callback.completion)
                }
            } else {
                failedOrigins[originKey] = Date()
                logger.debug("No usable favicon for \(originKey, privacy: .private)")
            }
            startScheduledRequests()
        }
    }

    private func deliver(_ entry: CachedImage, tabID: String, completion: @escaping (String, CachedImage) -> Void) {
        DispatchQueue.main.async { completion(tabID, entry) }
    }

    private func decode(_ data: Data) -> CachedImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 48,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let accent = AccentColorExtractor.extract(from: cgImage)
        return CachedImage(cgImage: cgImage, accent: accent)
    }

    private func key(for origin: String) -> String {
        CacheKey.favicon(origin: origin)
    }

    private func store(_ data: Data, at url: URL) {
        try? data.write(to: url, options: .atomic)
        pruneDiskCache()
    }

    private func pruneDiskCache() {
        CachePruningPolicy.prune(directory: cacheDirectory, maximumCount: maxDiskFiles, maximumBytes: maxDiskBytes)
    }
}
