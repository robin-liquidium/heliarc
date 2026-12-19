import XCTest
@testable import HeliarcCore

final class TabOrderingTests: XCTestCase {
    private let tabs = [
        BrowserTab(id: "1", title: "One", url: "https://one.test"),
        BrowserTab(id: "2", title: "Two", url: "https://two.test"),
        BrowserTab(id: "3", title: "Three", url: "https://three.test"),
    ]

    func testActiveTabComesFirstThenMRUThenStripOrder() {
        XCTAssertEqual(
            TabOrdering.candidates(tabs: tabs, activeID: "2", mostRecentIDs: ["3", "2"]),
            [tabs[1], tabs[2], tabs[0]]
        )
    }

    func testRecordingMovesExistingTabToFrontWithoutDuplicates() {
        XCTAssertEqual(TabOrdering.recording("2", in: ["1", "2", "3"]), ["2", "1", "3"])
    }

    func testFaviconURLUsesOnlyTheWebOrigin() {
        let credentialedURL = ["https://", "user", ":", "password", "@example.com:8443/a/page?q=1#fragment"].joined()
        XCTAssertEqual(
            FaviconPolicy.faviconURL(for: credentialedURL)?.absoluteString,
            "https://example.com:8443/favicon.ico"
        )
    }

    func testFaviconURLRejectsNonWebPages() {
        XCTAssertNil(FaviconPolicy.faviconURL(for: "chrome://settings"))
        XCTAssertNil(FaviconPolicy.faviconURL(for: "file:///tmp/page.html"))
        XCTAssertNil(FaviconPolicy.faviconURL(for: "not a URL"))
    }

    func testConfigurationClampsTabCountAndPreservesDisabledShortcut() throws {
        let config = HeliarcConfiguration(
            tabSwitch: nil,
            maxRecentTabs: 99,
            showMenuBarIcon: false,
            animateSelection: false
        )
        XCTAssertEqual(config.maxRecentTabs, 10)
        let restored = try JSONDecoder().decode(
            HeliarcConfiguration.self,
            from: JSONEncoder().encode(config)
        )
        XCTAssertNil(restored.tabSwitch)
        XCTAssertFalse(restored.showMenuBarIcon)
        XCTAssertFalse(restored.animateSelection)
    }

    func testOlderConfigurationDefaultsToShowingMenuBarIconAndAnimating() throws {
        let oldJSON = #"{"tabSwitch":null,"maxRecentTabs":6}"#.data(using: .utf8)!
        let restored = try JSONDecoder().decode(HeliarcConfiguration.self, from: oldJSON)
        XCTAssertTrue(restored.showMenuBarIcon)
        XCTAssertTrue(restored.animateSelection)
    }

    func testInsertingAfterAnchorPlacesNewTabsBehindAnchorWithoutDuplicates() {
        XCTAssertEqual(
            TabOrdering.inserting(["4"], after: "1", in: ["1", "2", "3"]),
            ["1", "4", "2", "3"]
        )
        XCTAssertEqual(
            TabOrdering.inserting(["5", "4", "1", "4"], after: "1", in: ["1", "2", "3"]),
            ["1", "5", "4", "2", "3"]
        )
        XCTAssertEqual(
            TabOrdering.inserting(["3"], after: "1", in: ["10", "1", "2"]),
            ["10", "1", "3", "2"]
        )
        XCTAssertEqual(
            TabOrdering.inserting(["4"], after: nil, in: []),
            ["4"]
        )
    }

    func testNewlyOpenedBackgroundTabAppearsNextInSwitcher() {
        var tracker = TabRecencyTracker()
        let initialTabs = [
            BrowserTab(id: "1", title: "One", url: "https://one.test"),
            BrowserTab(id: "2", title: "Two", url: "https://two.test"),
            BrowserTab(id: "3", title: "Three", url: "https://three.test"),
        ]
        tracker.recordActive("1")
        tracker.recordActive("3")
        tracker.observeWindow(id: "w1", tabIDs: initialTabs.map(\.id), activeID: "2")

        // Pre-existing tabs are not promoted on first window observation.
        XCTAssertEqual(
            TabOrdering.candidates(tabs: initialTabs, activeID: "2", mostRecentIDs: tracker.mostRecentIDs),
            [initialTabs[1], initialTabs[2], initialTabs[0]]
        )

        // Opening a background tab from active tab "2" places it immediately next, even under a tight limit.
        let backgroundTab = BrowserTab(id: "4", title: "Four", url: "https://four.test")
        let updatedTabs = [initialTabs[0], initialTabs[1], backgroundTab, initialTabs[2]]
        tracker.observeWindow(id: "w1", tabIDs: updatedTabs.map(\.id), activeID: "2")

        XCTAssertEqual(
            TabOrdering.candidates(tabs: updatedTabs, activeID: "2", mostRecentIDs: tracker.mostRecentIDs, limit: 2),
            [initialTabs[1], backgroundTab]
        )
    }

    func testForegroundNewTabKeepsPreviousTabNext() {
        var tracker = TabRecencyTracker()
        tracker.observeWindow(id: "w1", tabIDs: ["1", "2"], activeID: "1")
        tracker.observeWindow(id: "w1", tabIDs: ["1", "3", "2"], activeID: "3")
        XCTAssertEqual(tracker.mostRecentIDs, ["3", "1"])
    }

    func testMultipleBackgroundTabsKeepConsistentNewestFirstOrder() {
        var rapid = TabRecencyTracker()
        rapid.observeWindow(id: "w1", tabIDs: ["1", "2"], activeID: "1")
        rapid.observeWindow(id: "w1", tabIDs: ["1", "3", "4", "2"], activeID: "1")

        var sequential = TabRecencyTracker()
        sequential.observeWindow(id: "w1", tabIDs: ["1", "2"], activeID: "1")
        sequential.observeWindow(id: "w1", tabIDs: ["1", "3", "2"], activeID: "1")
        sequential.observeWindow(id: "w1", tabIDs: ["1", "3", "4", "2"], activeID: "1")

        XCTAssertEqual(rapid.mostRecentIDs, ["1", "4", "3"])
        XCTAssertEqual(rapid.mostRecentIDs, sequential.mostRecentIDs)
    }

    func testBackgroundTabAndImmediateFocusChangeKeepsPreviousTabNext() {
        var tracker = TabRecencyTracker()
        tracker.observeWindow(id: "w1", tabIDs: ["1", "2"], activeID: "1")
        // Background tab "3" opens while leaving "1" for "4" before the next poll.
        tracker.observeWindow(id: "w1", tabIDs: ["1", "3", "4", "2"], activeID: "4")
        XCTAssertEqual(tracker.mostRecentIDs, ["4", "1", "3"])
    }

    func testSwitchingBetweenWindowsDoesNotPromotePreExistingTabs() {
        var tracker = TabRecencyTracker()
        tracker.observeWindow(id: "w1", tabIDs: ["1", "2"], activeID: "1", openWindowIDs: ["w1", "w2"])
        tracker.observeWindow(id: "w2", tabIDs: ["10", "11"], activeID: "10", openWindowIDs: ["w1", "w2"])
        XCTAssertEqual(tracker.mostRecentIDs, ["10", "1"])

        // Returning to w1 with a new background tab "3" still puts "3" right after "1" for w1.
        let w1Tabs = [
            BrowserTab(id: "1", title: "One", url: "https://one.test"),
            BrowserTab(id: "3", title: "Three", url: "https://three.test"),
            BrowserTab(id: "2", title: "Two", url: "https://two.test"),
        ]
        tracker.observeWindow(id: "w1", tabIDs: w1Tabs.map(\.id), activeID: "1", openWindowIDs: ["w1", "w2"])
        XCTAssertEqual(
            TabOrdering.candidates(tabs: w1Tabs, activeID: "1", mostRecentIDs: tracker.mostRecentIDs),
            [w1Tabs[0], w1Tabs[1], w1Tabs[2]]
        )
    }

    func testReturningToWindowWithBackgroundTabAndFocusChangeKeepsWindowPreviousTabNext() {
        var tracker = TabRecencyTracker()
        tracker.observeWindow(id: "w1", tabIDs: ["1", "2"], activeID: "1", openWindowIDs: ["w1", "w2"])
        tracker.observeWindow(id: "w2", tabIDs: ["10", "11"], activeID: "10", openWindowIDs: ["w1", "w2"])

        let w1Tabs = [
            BrowserTab(id: "1", title: "One", url: "https://one.test"),
            BrowserTab(id: "3", title: "Three", url: "https://three.test"),
            BrowserTab(id: "4", title: "Four", url: "https://four.test"),
            BrowserTab(id: "2", title: "Two", url: "https://two.test"),
        ]
        tracker.observeWindow(id: "w1", tabIDs: w1Tabs.map(\.id), activeID: "4", openWindowIDs: ["w1", "w2"])
        XCTAssertEqual(
            TabOrdering.candidates(tabs: w1Tabs, activeID: "4", mostRecentIDs: tracker.mostRecentIDs),
            [w1Tabs[2], w1Tabs[0], w1Tabs[1], w1Tabs[3]]
        )
    }

    func testTabMovedFromAnotherWindowIsNotTreatedAsNewlyOpenedBackgroundTab() {
        var tracker = TabRecencyTracker()
        tracker.observeWindow(id: "w1", tabIDs: ["1", "2"], activeID: "1", openWindowIDs: ["w1", "w2"])
        tracker.observeWindow(id: "w2", tabIDs: ["10", "11"], activeID: "10", openWindowIDs: ["w1", "w2"])
        tracker.recordActive("2")
        tracker.recordActive("1")

        // Destination observed first: tab "11" moved from w2 to w1 should not jump ahead of "2".
        tracker.observeWindow(id: "w1", tabIDs: ["1", "11", "2"], activeID: "1", openWindowIDs: ["w1", "w2"])
        XCTAssertEqual(tracker.mostRecentIDs, ["1", "2", "10"])
    }

    func testTabMovedFromAnotherWindowWhenSourceObservedFirstIsNotPromoted() {
        var tracker = TabRecencyTracker()
        tracker.observeWindow(id: "w1", tabIDs: ["1", "2"], activeID: "1", openWindowIDs: ["w1", "w2"])
        tracker.observeWindow(id: "w2", tabIDs: ["10", "11"], activeID: "10", openWindowIDs: ["w1", "w2"])
        tracker.recordActive("2")
        tracker.recordActive("1")

        // Source observed first after tab "11" leaves w2.
        tracker.observeWindow(id: "w2", tabIDs: ["10"], activeID: "10", openWindowIDs: ["w1", "w2"])
        // Destination observed second with "1" active and "11" present in the background.
        let w1Tabs = [
            BrowserTab(id: "1", title: "One", url: "https://one.test"),
            BrowserTab(id: "11", title: "Eleven", url: "https://eleven.test"),
            BrowserTab(id: "2", title: "Two", url: "https://two.test"),
        ]
        tracker.observeWindow(id: "w1", tabIDs: w1Tabs.map(\.id), activeID: "1", openWindowIDs: ["w1", "w2"])
        XCTAssertEqual(
            TabOrdering.candidates(tabs: w1Tabs, activeID: "1", mostRecentIDs: tracker.mostRecentIDs),
            [w1Tabs[0], w1Tabs[2], w1Tabs[1]]
        )
    }

    func testTabMovedFromClosingWindowIsNotPromoted() {
        var tracker = TabRecencyTracker()
        tracker.observeWindow(id: "w1", tabIDs: ["1", "2"], activeID: "1", openWindowIDs: ["w1", "w2"])
        tracker.observeWindow(id: "w2", tabIDs: ["11"], activeID: "11", openWindowIDs: ["w1", "w2"])
        tracker.recordActive("2")
        tracker.recordActive("1")

        // Moving the last tab "11" out of w2 closes w2 before w1 is observed.
        let w1Tabs = [
            BrowserTab(id: "1", title: "One", url: "https://one.test"),
            BrowserTab(id: "11", title: "Eleven", url: "https://eleven.test"),
            BrowserTab(id: "2", title: "Two", url: "https://two.test"),
        ]
        tracker.observeWindow(id: "w1", tabIDs: w1Tabs.map(\.id), activeID: "1", openWindowIDs: ["w1"])
        XCTAssertEqual(
            TabOrdering.candidates(tabs: w1Tabs, activeID: "1", mostRecentIDs: tracker.mostRecentIDs),
            [w1Tabs[0], w1Tabs[2], w1Tabs[1]]
        )
    }

    func testOpenWindowIDsPrunesClosedWindowsAndEmptyTabIDsPreservesBaseline() {
        var tracker = TabRecencyTracker()
        tracker.observeWindow(id: "w1", tabIDs: ["1", "2"], activeID: "1", openWindowIDs: ["w1", "w2"])
        tracker.observeWindow(id: "w2", tabIDs: ["10", "11"], activeID: "10", openWindowIDs: ["w1", "w2"])

        // Empty tab list does not wipe known tabs for w1.
        tracker.observeWindow(id: "w1", tabIDs: [], activeID: "1", openWindowIDs: ["w1"])
        // w2 was pruned by openWindowIDs, so observing w2 again re-seeds it without promoting tabs.
        tracker.observeWindow(id: "w2", tabIDs: ["10", "11", "12"], activeID: "10", openWindowIDs: ["w1", "w2"])
        XCTAssertEqual(tracker.mostRecentIDs, ["10", "1"])

        // w1 still kept its baseline {"1", "2"}, so a new background tab "3" is still detected.
        tracker.observeWindow(id: "w1", tabIDs: ["1", "3", "2"], activeID: "1", openWindowIDs: ["w1", "w2"])
        XCTAssertEqual(tracker.mostRecentIDs, ["1", "10", "3"])
    }

    func testCaptureLimiterDropsConcurrentAndRecentCaptures() {
        var limiter = CaptureLimiter<String>()
        let start = Date(timeIntervalSince1970: 10)

        XCTAssertTrue(limiter.begin("one", at: start, cooldown: 3))
        XCTAssertFalse(limiter.begin("two", at: start, cooldown: 3))
        limiter.finish("one", at: start, captured: true)
        XCTAssertFalse(limiter.begin("one", at: start.addingTimeInterval(2.9), cooldown: 3))
        XCTAssertTrue(limiter.begin("one", at: start.addingTimeInterval(3), cooldown: 3))
    }

    func testFailedCaptureCanRetryImmediately() {
        var limiter = CaptureLimiter<String>()
        let start = Date(timeIntervalSince1970: 10)

        XCTAssertTrue(limiter.begin("one", at: start, cooldown: 3))
        limiter.finish("one", at: start, captured: false)
        XCTAssertTrue(limiter.begin("one", at: start, cooldown: 3))
    }

    func testCachePolicyEvictsOldestForCountAndByteLimits() {
        let entries = [
            CacheEntry(id: "old", modifiedAt: Date(timeIntervalSince1970: 1), bytes: 4),
            CacheEntry(id: "middle", modifiedAt: Date(timeIntervalSince1970: 2), bytes: 4),
            CacheEntry(id: "new", modifiedAt: Date(timeIntervalSince1970: 3), bytes: 4),
        ]
        XCTAssertEqual(
            CachePruningPolicy.evictionIDs(entries: entries, maximumCount: 2, maximumBytes: 7),
            ["old", "middle"]
        )
    }

    func testThumbnailCacheKeyChangesWhenTabNavigates() {
        let first = CacheKey.thumbnail(tabID: "7", url: "https://example.com/one")
        XCTAssertEqual(first, CacheKey.thumbnail(tabID: "7", url: "https://example.com/one"))
        XCTAssertNotEqual(first, CacheKey.thumbnail(tabID: "7", url: "https://example.com/two"))
    }
}
