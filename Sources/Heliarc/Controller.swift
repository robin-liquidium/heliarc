import AppKit
import Carbon.HIToolbox
import HeliarcCore
import OSLog

final class HeliarcController {
    static let screenRecordingRequestedKey = "didRequestScreenRecording"

    private let logger = Logger(subsystem: "build.robin.heliarc", category: "runtime")
    private let bridge = HeliumBridge()
    private lazy var activityObserver = HeliumActivityObserver(
        onChange: { [weak self] in self?.refreshActiveTab() },
        onHeliumLaunch: { [weak self] in self?.handleHeliumLaunch() }
    )
    private lazy var hotKeyService = HotKeyService(
        onStep: { [weak self] backward in self?.cycle(backward: backward) },
        onErrorChange: { [weak self] error in self?.permissions?.shortcutError = error }
    )
    private var activityReadInFlight = false
    private var activityReadPending = false
    private var activityGeneration = 0
    private var observedActiveTab: HeliumTabIdentity?
    private var activityTabObservedAt: Date?
    private var lastActivityThumbnailAt: Date?
    private var activityThumbnailGeneration = 0
    private var activationInProgress = false
    private var activityReadsAllowed = true
    private var automationCheckInFlight = false
    private let thumbnails = ThumbnailService()
    private let favicons = FaviconService()
    private var panel: SwitcherPanel?
    private var localEventMonitor: Any?
    private var becomeActiveObserver: NSObjectProtocol?
    private var resignActiveObserver: NSObjectProtocol?
    private var activationWatchdog: DispatchWorkItem?
    private var settingsToken: UUID?
    private var targetHeliumApp: NSRunningApplication?
    private var candidates: [BrowserTab] = []
    private var tabIndices: [String: Int] = [:]
    private var selectedIndex = 0
    private var windowID = ""
    private var pendingSteps = 0
    private var loading = false
    private var sessionActive = false
    private var snapshotGeneration = 0
    private var commitPending = false
    private var thumbnailCaptureGeneration = 0
    private var recency = TabRecencyTracker()
    private var lastScreenRecordingState: Bool?
    private let settings: HeliarcSettings
    var permissions: PermissionState?

    init(settings: HeliarcSettings) {
        self.settings = settings
    }

    deinit {
        if let settingsToken { settings.removeObserver(settingsToken) }
        removeSessionMonitors()
        hotKeyService.stop()
    }

    func start() {
        logger.info("Heliarc started")
        settingsToken = settings.addObserver { [weak self] in
            guard let self else { return }
            self.hotKeyService.updateShortcut(self.settings.tabSwitch)
        }
        hotKeyService.start(shortcut: settings.tabSwitch)
        permissions?.shortcutError = hotKeyService.registrationError
        checkAutomation()
        activityObserver.start()
    }

    func pollPermissions() {
        let screenRecording = thumbnails.hasPermission
        let screenRecordingJustGranted = lastScreenRecordingState == false && screenRecording

        permissions?.screenRecording = screenRecording
        permissions?.shortcutError = hotKeyService.registrationError
        lastScreenRecordingState = screenRecording

        activityObserver.refresh()

        if screenRecordingJustGranted {
            observedActiveTab = nil
            refreshActiveTab()
        }
    }

    func requestScreenRecording() {
        let previouslyRequested = UserDefaults.standard.bool(forKey: Self.screenRecordingRequestedKey)
        if PermissionOnboardingPolicy.shouldOpenScreenRecordingSettings(
            hasPermission: thumbnails.hasPermission,
            previouslyRequested: previouslyRequested
        ) {
            NSWorkspace.shared.open(PermissionOnboardingPolicy.screenRecordingSettingsURL)
            return
        }

        UserDefaults.standard.set(true, forKey: Self.screenRecordingRequestedKey)
        permissions?.screenRecordingPreviouslyRequested = true

        let granted = thumbnails.requestPermission()
        permissions?.screenRecording = granted
        lastScreenRecordingState = granted

        if granted {
            observedActiveTab = nil
            refreshActiveTab()
        }
    }

    func handleAutomationAction() {
        if permissions?.automationDenied == true {
            NSWorkspace.shared.open(PermissionOnboardingPolicy.automationSettingsURL)
        } else {
            checkAutomation()
        }
    }

    func refreshOnSetupActivate() {
        pollPermissions()
        if !automationCheckInFlight {
            checkAutomation()
        }
    }

    func resetFaviconCache() {
        favicons.resetCache()
    }

    func checkAutomation() {
        guard !automationCheckInFlight else { return }
        automationCheckInFlight = true
        bridge.snapshot { [weak self] result in
            DispatchQueue.main.async {
                guard let self else { return }
                self.automationCheckInFlight = false
                switch result {
                case .success(let snapshot):
                    self.activityReadsAllowed = true
                    self.logger.info("Helium Automation ready; tabs: \(snapshot.tabs.count, privacy: .public)")
                    self.permissions?.automationDenied = false
                    self.permissions?.automationReady = true
                    self.permissions?.automationMessage = Self.automationReadyMessage(tabCount: snapshot.tabs.count)
                    self.recency.observeWindow(
                        id: snapshot.windowID,
                        tabIDs: snapshot.tabs.map(\.id),
                        activeID: snapshot.activeTabID,
                        openWindowIDs: snapshot.openWindowIDs
                    )
                    self.refreshActiveTab()
                case .failure(let error):
                    let denied: Bool
                    if case HeliumBridgeError.automationDenied = error {
                        self.activityReadsAllowed = false
                        denied = true
                    } else {
                        denied = false
                    }
                    self.logger.error("Helium Automation failed: \(error.localizedDescription, privacy: .public)")
                    self.permissions?.automationDenied = denied
                    self.permissions?.automationReady = false
                    self.permissions?.automationMessage = error.localizedDescription
                }
            }
        }
    }

    private func handleHeliumLaunch() {
        guard permissions?.automationReady != true else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
            guard let self, self.permissions?.automationReady != true else { return }
            self.checkAutomation()
        }
    }

    private static func automationReadyMessage(tabCount: Int) -> String {
        "Ready — \(tabCount) \(tabCount == 1 ? "tab" : "tabs") found"
    }

    private func obtainPanel() -> SwitcherPanel {
        if let panel { return panel }
        let created = SwitcherPanel(
            onHover: { [weak self] hoveredIndex in
                self?.select(hoveredIndex)
            },
            onClick: { [weak self] clickedIndex in
                guard let self else { return }
                self.select(clickedIndex)
                self.commit()
            }
        )
        panel = created
        return created
    }

    private func beginSession(heliumApp: NSRunningApplication) {
        targetHeliumApp = heliumApp
        sessionActive = true
        hotKeyService.setSessionActive(true)
        installSessionMonitors()
        // Activate Heliarc so AppKit delivers local `flagsChanged` and `keyDown` events
        // directly to the switcher with zero Accessibility or Input Monitoring TCC.
        NSApp.activate(ignoringOtherApps: true)
        scheduleActivationWatchdogIfNeeded()
    }

    private func scheduleActivationWatchdogIfNeeded() {
        activationWatchdog?.cancel()
        activationWatchdog = nil
        guard sessionActive, !NSApp.isActive else { return }
        let generation = snapshotGeneration
        let watchdog = DispatchWorkItem { [weak self] in
            guard let self, self.sessionActive, self.snapshotGeneration == generation, !NSApp.isActive else { return }
            self.logger.notice("Switcher activation did not complete in time; committing selected tab")
            self.commit()
        }
        activationWatchdog = watchdog
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: watchdog)
    }

    private func installSessionMonitors() {
        removeSessionMonitors()
        localEventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.flagsChanged, .keyDown]) { [weak self] event in
            guard let self else { return event }
            return self.handleLocalEvent(event)
        }
        becomeActiveObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            self.activationWatchdog?.cancel()
            self.activationWatchdog = nil
            self.reconcileModifiersIfActive()
        }
        resignActiveObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self, self.sessionActive else { return }
            self.cancel(restoreHeliumFocus: false)
        }
    }

    private func removeSessionMonitors() {
        activationWatchdog?.cancel()
        activationWatchdog = nil
        if let localEventMonitor {
            NSEvent.removeMonitor(localEventMonitor)
            self.localEventMonitor = nil
        }
        if let becomeActiveObserver {
            NotificationCenter.default.removeObserver(becomeActiveObserver)
            self.becomeActiveObserver = nil
        }
        if let resignActiveObserver {
            NotificationCenter.default.removeObserver(resignActiveObserver)
            self.resignActiveObserver = nil
        }
    }

    private func reconcileModifiersIfActive() {
        guard sessionActive, !commitPending, NSApp.isActive else { return }
        let baseModifiers = HotKeyService.appKitBaseModifiers(from: settings.tabSwitch?.modifiers ?? 0)
        if baseModifiers.isEmpty || !NSEvent.modifierFlags.contains(baseModifiers) {
            commit()
        }
    }

    private func handleLocalEvent(_ event: NSEvent) -> NSEvent? {
        guard sessionActive else { return event }
        if event.type == .flagsChanged {
            let baseModifiers = HotKeyService.appKitBaseModifiers(from: settings.tabSwitch?.modifiers ?? 0)
            if baseModifiers.isEmpty || !event.modifierFlags.contains(baseModifiers) {
                commit()
                return nil
            }
            return event
        }
        if event.type == .keyDown {
            switch Int(event.keyCode) {
            case kVK_Escape:
                cancel()
                return nil
            case kVK_Return, kVK_ANSI_KeypadEnter:
                commit()
                return nil
            case kVK_LeftArrow:
                cycle(backward: true)
                return nil
            case kVK_RightArrow:
                cycle(backward: false)
                return nil
            default:
                return event
            }
        }
        return event
    }

    private func cycle(backward: Bool) {
        guard !commitPending else { return }
        let step = backward ? -1 : 1
        if sessionActive, !loading, !candidates.isEmpty {
            let next = (selectedIndex + step + candidates.count) % candidates.count
            select(next)
            return
        }
        if !sessionActive {
            guard let frontmost = NSWorkspace.shared.frontmostApplication,
                  frontmost.bundleIdentifier == HeliumBridge.bundleID else { return }
            beginSession(heliumApp: frontmost)
        }
        thumbnailCaptureGeneration &+= 1
        activityThumbnailGeneration &+= 1
        pendingSteps += step
        guard !loading else { return }
        activityGeneration &+= 1
        loading = true
        snapshotGeneration &+= 1
        scheduleActivationWatchdogIfNeeded()
        let generation = snapshotGeneration
        bridge.snapshot { [weak self] result in
            DispatchQueue.main.async {
                // A reply for a cancelled or superseded session must not reopen the switcher.
                guard let self, self.snapshotGeneration == generation else { return }
                self.loaded(result)
            }
        }
    }

    private func loaded(_ result: Result<HeliumSnapshot, Error>) {
        loading = false
        switch result {
        case .failure(let error):
            logger.error("Switcher could not read Helium tabs: \(error.localizedDescription, privacy: .public)")
            cancel()
            if case HeliumBridgeError.automationDenied = error {
                activityReadsAllowed = false
                permissions?.automationDenied = true
            } else {
                permissions?.automationDenied = false
            }
            permissions?.automationReady = false
            permissions?.automationMessage = error.localizedDescription
        case .success(let snapshot):
            activityReadsAllowed = true
            permissions?.automationDenied = false
            permissions?.automationReady = true
            permissions?.automationMessage = Self.automationReadyMessage(tabCount: snapshot.tabs.count)
            recency.observeWindow(
                id: snapshot.windowID,
                tabIDs: snapshot.tabs.map(\.id),
                activeID: snapshot.activeTabID,
                openWindowIDs: snapshot.openWindowIDs
            )
            candidates = TabOrdering.candidates(
                tabs: snapshot.tabs,
                activeID: snapshot.activeTabID,
                mostRecentIDs: recency.mostRecentIDs,
                limit: settings.maxRecentTabs
            )
            tabIndices = snapshot.tabIndices
            windowID = snapshot.windowID
            logger.info("Switcher opened: \(snapshot.tabs.count, privacy: .public) tabs in window, \(self.candidates.count, privacy: .public) shown")
            guard !candidates.isEmpty else { cancel(); return }
            let count = candidates.count
            let normalized = ((pendingSteps % count) + count) % count
            pendingSteps = 0
            selectedIndex = normalized

            // Quick tap-and-release fast path: switch immediately without flashing the HUD
            // or blocking on a screenshot capture.
            if commitPending {
                commit()
                return
            }
            reconcileModifiersIfActive()
            guard sessionActive else { return }

            let hotThumbnails = thumbnails.cachedInMemory(for: candidates)
            let hotFavicons = favicons.cachedInMemory(for: candidates)
            let switcherPanel = obtainPanel()
            switcherPanel.present(
                tabs: candidates,
                selectedIndex: normalized,
                animateSelection: settings.animateSelection,
                thumbnails: hotThumbnails,
                favicons: hotFavicons,
                over: frontmostHeliumWindow()?.frame
            )
            scheduleActivationWatchdogIfNeeded()

            let loadGeneration = snapshotGeneration
            thumbnails.loadMissing(candidates, excluding: Set(hotThumbnails.keys)) { [weak self] images in
                guard let self, self.sessionActive, self.snapshotGeneration == loadGeneration else { return }
                self.panel?.setThumbnails(images)
            }
            favicons.loadMissing(candidates, excluding: Set(hotFavicons.keys)) { [weak self] tabID, entry in
                guard let self, self.sessionActive, self.snapshotGeneration == loadGeneration,
                      self.candidates.contains(where: { $0.id == tabID }) else { return }
                self.panel?.setFavicon(entry, for: tabID)
            }
            if let activeID = snapshot.activeTabID,
               let activeTab = snapshot.tabs.first(where: { $0.id == activeID }) {
                captureSourceThumbnail(activeTab)
            }
        }
    }

    private func select(_ index: Int) {
        guard candidates.indices.contains(index) else { return }
        selectedIndex = index
        panel?.select(index)
    }

    private func commit() {
        guard sessionActive else { return }
        if loading {
            commitPending = true
            hotKeyService.cancelRepeat()
            return
        }
        commitPending = false
        guard candidates.indices.contains(selectedIndex) else { cancel(); return }
        let tab = candidates[selectedIndex]
        let targetWindow = windowID
        let hintIndex = tabIndices[tab.id]
        thumbnailCaptureGeneration &+= 1
        hideSession(restoreHeliumFocus: true)
        activityGeneration &+= 1
        activationInProgress = true
        bridge.activate(windowID: targetWindow, tabID: tab.id, hintIndex: hintIndex) { [weak self] result in
            DispatchQueue.main.async {
                guard let self else { return }
                self.activationInProgress = false
                switch result {
                case .success: self.record(tab.id)
                case .failure(let error):
                    self.logger.error("Tab activation failed: \(error.localizedDescription, privacy: .public)")
                }
                self.refreshActiveTab()
            }
        }
    }

    private func cancel(restoreHeliumFocus: Bool = true) {
        thumbnailCaptureGeneration &+= 1
        hideSession(restoreHeliumFocus: restoreHeliumFocus)
        refreshActiveTab()
    }

    private func hideSession(restoreHeliumFocus: Bool) {
        removeSessionMonitors()
        let heliumToRestore = restoreHeliumFocus ? targetHeliumApp : nil
        targetHeliumApp = nil
        sessionActive = false
        snapshotGeneration &+= 1
        loading = false
        commitPending = false
        pendingSteps = 0
        candidates = []
        tabIndices = [:]
        selectedIndex = 0
        panel?.hideAndClear()
        hotKeyService.setSessionActive(false)
        if let heliumToRestore, !heliumToRestore.isTerminated {
            heliumToRestore.activate()
        }
    }

    private func record(_ id: String) {
        recency.recordActive(id)
    }

    private func refreshActiveTab() {
        guard !sessionActive, !activationInProgress,
              activityReadsAllowed,
              let app = NSWorkspace.shared.frontmostApplication,
              app.bundleIdentifier == HeliumBridge.bundleID else { return }
        if activityReadInFlight {
            activityReadPending = true
            return
        }
        activityReadInFlight = true
        activityReadPending = false
        let generation = activityGeneration
        let pid = app.processIdentifier
        bridge.windowActivity { [weak self] result in
            DispatchQueue.main.async {
                guard let self else { return }
                self.activityReadInFlight = false
                if case .failure(HeliumBridgeError.automationDenied) = result {
                    self.activityReadsAllowed = false
                    self.permissions?.automationDenied = true
                    self.permissions?.automationReady = false
                    self.permissions?.automationMessage = HeliumBridgeError.automationDenied.localizedDescription
                }
                // A delayed observation must not undo a newer switcher selection.
                if self.activityGeneration == generation,
                   !self.sessionActive, !self.activationInProgress,
                   NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
                   case .success(let activity) = result {
                    self.activityReadsAllowed = true
                    self.permissions?.automationDenied = false
                    self.permissions?.automationReady = true
                    self.permissions?.automationMessage = Self.automationReadyMessage(tabCount: activity.tabIDs.count)
                    self.recency.observeWindow(
                        id: activity.windowID,
                        tabIDs: activity.tabIDs,
                        activeID: activity.activeTab.id,
                        openWindowIDs: activity.openWindowIDs
                    )
                    self.scheduleActivityThumbnail(for: activity.activeTab)
                }
                if self.activityReadPending {
                    self.activityReadPending = false
                    self.refreshActiveTab()
                }
            }
        }
    }

    private func scheduleActivityThumbnail(for tab: HeliumTabIdentity) {
        let now = Date()
        let isSameTab = observedActiveTab == tab
        if isSameTab {
            // Periodically refresh thumbnails for scrolled or dynamically updated active pages
            // while the user is actively interacting (driven by existing observer ticks, zero extra timers).
            let reference = lastActivityThumbnailAt ?? activityTabObservedAt
            guard thumbnails.hasPermission,
                  let reference,
                  now.timeIntervalSince(reference) >= 15 else { return }
            lastActivityThumbnailAt = now
            let generation = activityThumbnailGeneration
            bridge.windowActivity { [weak self] result in
                DispatchQueue.main.async {
                    guard let self,
                          !self.sessionActive,
                          self.activityThumbnailGeneration == generation,
                          self.observedActiveTab == tab,
                          NSWorkspace.shared.frontmostApplication?.bundleIdentifier == HeliumBridge.bundleID,
                          case .success(let activity) = result,
                          activity.activeTab == tab else { return }
                    let browserTab = BrowserTab(id: tab.id, title: "", url: tab.url)
                    self.thumbnails.capture(browserTab, isCurrent: { [weak self] in
                        guard let self else { return false }
                        return !self.sessionActive
                            && self.activityThumbnailGeneration == generation
                            && self.observedActiveTab == tab
                            && NSWorkspace.shared.frontmostApplication?.bundleIdentifier == HeliumBridge.bundleID
                    }) { _ in }
                }
            }
            return
        }
        observedActiveTab = tab
        activityTabObservedAt = now
        lastActivityThumbnailAt = nil
        activityThumbnailGeneration &+= 1
        guard thumbnails.hasPermission else { return }
        let generation = activityThumbnailGeneration
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let self,
                  !self.sessionActive,
                  self.activityThumbnailGeneration == generation,
                  self.observedActiveTab == tab,
                  NSWorkspace.shared.frontmostApplication?.bundleIdentifier == HeliumBridge.bundleID else { return }
            self.bridge.windowActivity { [weak self] result in
                DispatchQueue.main.async {
                    guard let self,
                          !self.sessionActive,
                          self.activityThumbnailGeneration == generation,
                          self.observedActiveTab == tab,
                          NSWorkspace.shared.frontmostApplication?.bundleIdentifier == HeliumBridge.bundleID,
                          case .success(let activity) = result,
                          activity.activeTab == tab else { return }
                    let browserTab = BrowserTab(id: tab.id, title: "", url: tab.url)
                    self.thumbnails.capture(browserTab, isCurrent: { [weak self] in
                        guard let self else { return false }
                        return !self.sessionActive
                            && self.activityThumbnailGeneration == generation
                            && self.observedActiveTab == tab
                            && NSWorkspace.shared.frontmostApplication?.bundleIdentifier == HeliumBridge.bundleID
                    }) { [weak self] image in
                        if image != nil {
                            self?.lastActivityThumbnailAt = Date()
                        }
                    }
                }
            }
        }
    }

    private func captureSourceThumbnail(_ tab: BrowserTab) {
        let generation = thumbnailCaptureGeneration
        thumbnails.capture(tab, isCurrent: { [weak self] in
            guard let self else { return false }
            return self.sessionActive && self.thumbnailCaptureGeneration == generation
        }) { [weak self] entry in
            guard let self, self.thumbnailCaptureGeneration == generation else { return }
            if let entry, self.sessionActive {
                self.panel?.setThumbnail(entry, for: tab.id)
            }
        }
    }
}
