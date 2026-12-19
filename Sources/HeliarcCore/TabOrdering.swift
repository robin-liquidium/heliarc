import Foundation

public struct BrowserTab: Identifiable, Equatable, Sendable {
    public let id: String
    public let title: String
    public let url: String

    public init(id: String, title: String, url: String) {
        self.id = id
        self.title = title
        self.url = url
    }
}

public enum TabOrdering {
    public static func candidates(
        tabs: [BrowserTab],
        activeID: String?,
        mostRecentIDs: [String],
        limit: Int = 6
    ) -> [BrowserTab] {
        guard limit > 0 else { return [] }
        let tabsByID = Dictionary(uniqueKeysWithValues: tabs.map { ($0.id, $0) })
        var seen = Set<String>()
        var result: [BrowserTab] = []

        func append(_ id: String?) {
            guard let id, !seen.contains(id), let tab = tabsByID[id] else { return }
            seen.insert(id)
            result.append(tab)
        }

        append(activeID)
        for id in mostRecentIDs { append(id) }
        for tab in tabs { append(tab.id) }
        return Array(result.prefix(limit))
    }

    public static func recording(_ id: String, in ids: [String], limit: Int = 100) -> [String] {
        guard limit > 0 else { return [] }
        return Array(([id] + ids.filter { $0 != id }).prefix(limit))
    }

    public static func insertingAfterFront(
        _ newIDs: [String],
        in ids: [String],
        limit: Int = 100
    ) -> [String] {
        guard limit > 0 else { return [] }
        var seen = Set<String>()
        var uniqueNew: [String] = []
        for id in newIDs where seen.insert(id).inserted {
            uniqueNew.append(id)
        }
        guard !uniqueNew.isEmpty else { return Array(ids.prefix(limit)) }
        guard let front = ids.first else {
            return Array(uniqueNew.prefix(limit))
        }
        let inserted = uniqueNew.filter { $0 != front }
        let insertedSet = Set(inserted)
        let rest = ids.dropFirst().filter { $0 != front && !insertedSet.contains($0) }
        return Array(([front] + inserted + rest).prefix(limit))
    }
}

public struct TabRecencyTracker: Equatable, Sendable {
    public private(set) var mostRecentIDs: [String] = []
    private var knownTabIDsByWindow: [String: Set<String>] = [:]
    private let limit: Int

    public init(limit: Int = 100) {
        self.limit = max(0, limit)
    }

    public mutating func recordActive(_ id: String) {
        guard !id.isEmpty, mostRecentIDs.first != id else { return }
        mostRecentIDs = TabOrdering.recording(id, in: mostRecentIDs, limit: limit)
    }

    /// Observes a window's tabs and active tab. Tabs that newly appear in the background
    /// are inserted immediately behind the previously active tab so Ctrl-Tab selects them
    /// next, while preserving the previous tab if focus also moved to a different tab.
    public mutating func observeWindow(
        id windowID: String,
        tabIDs: [String],
        activeID: String?,
        openWindowIDs: Set<String>? = nil
    ) {
        let normalizedActiveID = activeID.flatMap { $0.isEmpty ? nil : $0 }
        if !tabIDs.isEmpty {
            let currentSet = Set(tabIDs)
            if let previousSet = knownTabIDsByWindow[windowID] {
                let newBackgroundIDs = tabIDs.filter {
                    !$0.isEmpty && !previousSet.contains($0) && $0 != normalizedActiveID
                }
                if !newBackgroundIDs.isEmpty {
                    mostRecentIDs = TabOrdering.insertingAfterFront(
                        Array(newBackgroundIDs.reversed()),
                        in: mostRecentIDs,
                        limit: limit
                    )
                }
            }
            knownTabIDsByWindow[windowID] = currentSet
        }
        if let openWindowIDs {
            knownTabIDsByWindow = knownTabIDsByWindow.filter {
                openWindowIDs.contains($0.key) || $0.key == windowID
            }
        }
        if let normalizedActiveID {
            recordActive(normalizedActiveID)
        }
    }
}

public enum FaviconPolicy {
    public static func originURL(for pageURL: String) -> URL? {
        guard var components = URLComponents(string: pageURL),
              let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              components.host != nil else { return nil }
        components.scheme = scheme
        components.user = nil
        components.password = nil
        components.path = ""
        components.query = nil
        components.fragment = nil
        return components.url
    }

    public static func faviconURL(for pageURL: String) -> URL? {
        originURL(for: pageURL)?.appendingPathComponent("favicon.ico")
    }
}
