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

    public static func inserting(
        _ newIDs: [String],
        after anchorID: String?,
        in ids: [String],
        limit: Int = 100
    ) -> [String] {
        guard limit > 0 else { return [] }
        var seen = Set<String>()
        var uniqueNew: [String] = []
        for id in newIDs where !id.isEmpty && seen.insert(id).inserted {
            uniqueNew.append(id)
        }
        guard !uniqueNew.isEmpty else { return Array(ids.prefix(limit)) }
        let targetAnchor = anchorID ?? ids.first
        guard let targetAnchor, let anchorIndex = ids.firstIndex(of: targetAnchor) else {
            let newSet = Set(uniqueNew)
            let rest = ids.filter { !newSet.contains($0) }
            return Array((uniqueNew + rest).prefix(limit))
        }
        let inserted = uniqueNew.filter { $0 != targetAnchor }
        let insertedSet = Set(inserted)
        let prefix = ids[...anchorIndex].filter { !insertedSet.contains($0) }
        let suffix = ids[(anchorIndex + 1)...].filter { !insertedSet.contains($0) }
        return Array((prefix + inserted + suffix).prefix(limit))
    }
}

public struct TabRecencyTracker: Equatable, Sendable {
    public private(set) var mostRecentIDs: [String] = []
    private var knownTabIDsByWindow: [String: Set<String>] = [:]
    private var departedTabIDs: [String] = []
    private let limit: Int
    private let departedLimit: Int

    public init(limit: Int = 100, departedLimit: Int = 512) {
        self.limit = max(0, limit)
        self.departedLimit = max(0, departedLimit)
    }

    public mutating func recordActive(_ id: String) {
        guard !id.isEmpty, mostRecentIDs.first != id else { return }
        mostRecentIDs = TabOrdering.recording(id, in: mostRecentIDs, limit: limit)
    }

    /// Observes a window's tabs and active tab. Tabs that newly appear in the background
    /// are inserted immediately behind this window's previously active tab so Ctrl-Tab
    /// selects them next, while preserving that previous tab if focus also moved elsewhere.
    public mutating func observeWindow(
        id windowID: String,
        tabIDs: [String],
        activeID: String?,
        openWindowIDs: Set<String>? = nil
    ) {
        if let openWindowIDs, !knownTabIDsByWindow.isEmpty {
            let survivingWindows = knownTabIDsByWindow.keys.filter { openWindowIDs.contains($0) || $0 == windowID }
            if survivingWindows.isEmpty {
                // Every previously known window is gone (e.g. Helium restarted), so drop stale departed IDs.
                departedTabIDs = []
            } else {
                for (closedWindowID, closedTabs) in knownTabIDsByWindow
                where !openWindowIDs.contains(closedWindowID) && closedWindowID != windowID {
                    recordDeparted(closedTabs)
                }
            }
            knownTabIDsByWindow = knownTabIDsByWindow.filter {
                openWindowIDs.contains($0.key) || $0.key == windowID
            }
        }

        let normalizedActiveID = activeID.flatMap { $0.isEmpty ? nil : $0 }
        if !tabIDs.isEmpty {
            let currentSet = Set(tabIDs)
            if let previousSet = knownTabIDsByWindow[windowID] {
                var previouslyKnown = knownTabIDsByWindow.values.reduce(into: Set<String>()) {
                    $0.formUnion($1)
                }
                previouslyKnown.formUnion(departedTabIDs)
                let newBackgroundIDs = tabIDs.filter {
                    !$0.isEmpty && !previouslyKnown.contains($0) && $0 != normalizedActiveID
                }
                if !newBackgroundIDs.isEmpty {
                    let windowAnchor = mostRecentIDs.first { previousSet.contains($0) }
                    mostRecentIDs = TabOrdering.inserting(
                        Array(newBackgroundIDs.reversed()),
                        after: windowAnchor,
                        in: mostRecentIDs,
                        limit: limit
                    )
                }
                recordDeparted(previousSet.subtracting(currentSet))
            }
            knownTabIDsByWindow[windowID] = currentSet
            departedTabIDs.removeAll { currentSet.contains($0) }
        }
        if let normalizedActiveID {
            recordActive(normalizedActiveID)
        }
    }

    private mutating func recordDeparted(_ ids: Set<String>) {
        guard departedLimit > 0, !ids.isEmpty else { return }
        departedTabIDs.removeAll { ids.contains($0) }
        departedTabIDs.append(contentsOf: ids.sorted())
        if departedTabIDs.count > departedLimit {
            departedTabIDs.removeFirst(departedTabIDs.count - departedLimit)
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
