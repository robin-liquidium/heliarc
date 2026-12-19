import AppKit
import ApplicationServices
import CoreGraphics

final class HeliumActivityObserver {
    private static let appNotifications: [CFString] = [
        kAXFocusedUIElementChangedNotification as CFString,
        kAXFocusedWindowChangedNotification as CFString,
        kAXTitleChangedNotification as CFString,
    ]
    private static let windowTitleNotification = kAXTitleChangedNotification as CFString
    private static let debounceInterval: TimeInterval = 0.15
    private static let fallbackInterval: TimeInterval = 2.5
    private static let fallbackTolerance: TimeInterval = 0.5
    private static let idleInputThreshold: TimeInterval = 8.0

    private final class CallbackContext {
        weak var owner: HeliumActivityObserver?
        var isActive = true

        init(owner: HeliumActivityObserver) {
            self.owner = owner
        }

        func notify(notification: CFString) {
            guard isActive else { return }
            owner?.handleAccessibilityChange(notification)
        }
    }

    private let workspace: NSWorkspace
    private let onChange: () -> Void
    private let onHeliumLaunch: () -> Void
    private var workspaceObservers: [NSObjectProtocol] = []
    private var accessibilityObserver: AXObserver?
    private var accessibilityApplication: AXUIElement?
    private var observedWindow: AXUIElement?
    private var accessibilityPID: pid_t?
    private var callbackContext: CallbackContext?
    private var fallbackTimer: Timer?
    private var debounceWorkItem: DispatchWorkItem?
    private var started = false

    init(
        workspace: NSWorkspace = .shared,
        onChange: @escaping () -> Void,
        onHeliumLaunch: @escaping () -> Void = {}
    ) {
        self.workspace = workspace
        self.onChange = onChange
        self.onHeliumLaunch = onHeliumLaunch
    }

    deinit {
        debounceWorkItem?.cancel()
        fallbackTimer?.invalidate()
        workspaceObservers.forEach(workspace.notificationCenter.removeObserver)
        removeAccessibilityObserver()
    }

    func start() {
        guard !started else { return }
        started = true
        observeWorkspaceLifecycle()
        refresh()
        onChange()
    }

    func refresh() {
        guard started else { return }
        reattachAccessibilityObserverIfNeeded()
        updateFallbackTimer()
    }

    private func observeWorkspaceLifecycle() {
        let center = workspace.notificationCenter
        let names: [Notification.Name] = [
            NSWorkspace.didLaunchApplicationNotification,
            NSWorkspace.didTerminateApplicationNotification,
            NSWorkspace.didActivateApplicationNotification,
            NSWorkspace.didDeactivateApplicationNotification,
        ]

        workspaceObservers = names.map { name in
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] notification in
                guard let application = notification.userInfo?[NSWorkspace.applicationUserInfoKey]
                        as? NSRunningApplication,
                      application.bundleIdentifier == HeliumBridge.bundleID else { return }
                self?.handleLifecycleNotification(name, application: application)
            }
        }
    }

    private func handleLifecycleNotification(
        _ name: Notification.Name,
        application: NSRunningApplication
    ) {
        if name == NSWorkspace.didTerminateApplicationNotification {
            debounceWorkItem?.cancel()
            debounceWorkItem = nil
            if accessibilityPID == application.processIdentifier {
                removeAccessibilityObserver()
            }
            updateFallbackTimer()
            return
        }

        reattachAccessibilityObserverIfNeeded(preferredApplication: application)
        updateFallbackTimer()
        if name == NSWorkspace.didLaunchApplicationNotification {
            onHeliumLaunch()
        } else if name == NSWorkspace.didActivateApplicationNotification {
            reattachFocusedWindowTitleObserver()
            onChange()
        }
    }

    private func reattachAccessibilityObserverIfNeeded(
        preferredApplication: NSRunningApplication? = nil
    ) {
        guard AXIsProcessTrusted(),
              let application = runningHelium(preferredApplication: preferredApplication) else {
            removeAccessibilityObserver()
            return
        }

        let pid = application.processIdentifier
        guard pid != accessibilityPID || accessibilityObserver == nil else { return }
        removeAccessibilityObserver()

        var observer: AXObserver?
        let createResult = AXObserverCreate(pid, Self.accessibilityCallback, &observer)
        guard createResult == .success, let observer else { return }

        let applicationElement = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(applicationElement, 0.25)
        let context = CallbackContext(owner: self)
        let refcon = Unmanaged.passUnretained(context).toOpaque()
        var registeredCount = 0
        for notification in Self.appNotifications {
            let result = AXObserverAddNotification(observer, applicationElement, notification, refcon)
            if result == .success || result == .notificationAlreadyRegistered {
                registeredCount += 1
            }
        }

        guard registeredCount > 0 else {
            context.isActive = false
            return
        }

        accessibilityObserver = observer
        accessibilityApplication = applicationElement
        accessibilityPID = pid
        callbackContext = context
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        reattachFocusedWindowTitleObserver()
    }

    /// Chromium/Helium emits `kAXTitleChangedNotification` on the focused window element
    /// whenever the user switches tabs or navigates, letting us react immediately without polling.
    private func reattachFocusedWindowTitleObserver() {
        guard let observer = accessibilityObserver,
              let appElement = accessibilityApplication,
              let context = callbackContext else { return }

        var focusedValue: CFTypeRef?
        let result = AXUIElementCopyAttributeValue(appElement, kAXFocusedWindowAttribute as CFString, &focusedValue)
        guard result == .success, let focusedValue, CFGetTypeID(focusedValue) == AXUIElementGetTypeID() else {
            return
        }
        let windowElement = unsafeBitCast(focusedValue, to: AXUIElement.self)
        AXUIElementSetMessagingTimeout(windowElement, 0.25)
        if let observedWindow, CFEqual(observedWindow, windowElement) {
            return
        }
        if let observedWindow {
            AXObserverRemoveNotification(observer, observedWindow, Self.windowTitleNotification)
        }
        let refcon = Unmanaged.passUnretained(context).toOpaque()
        let addResult = AXObserverAddNotification(observer, windowElement, Self.windowTitleNotification, refcon)
        if addResult == .success || addResult == .notificationAlreadyRegistered {
            observedWindow = windowElement
        } else {
            observedWindow = nil
        }
    }

    private func removeAccessibilityObserver() {
        callbackContext?.isActive = false
        if let observer = accessibilityObserver {
            if let observedWindow {
                AXObserverRemoveNotification(observer, observedWindow, Self.windowTitleNotification)
            }
            if let application = accessibilityApplication {
                for notification in Self.appNotifications {
                    AXObserverRemoveNotification(observer, application, notification)
                }
            }
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        }
        observedWindow = nil
        accessibilityObserver = nil
        accessibilityApplication = nil
        accessibilityPID = nil
        callbackContext = nil
    }

    private func updateFallbackTimer() {
        guard isHeliumForeground else {
            fallbackTimer?.invalidate()
            fallbackTimer = nil
            return
        }
        guard fallbackTimer == nil else { return }
        let timer = Timer(timeInterval: Self.fallbackInterval, repeats: true) { [weak self] _ in
            guard let self, self.isHeliumForeground, self.userRecentlyActive else { return }
            self.onChange()
        }
        timer.tolerance = Self.fallbackTolerance
        RunLoop.main.add(timer, forMode: .common)
        fallbackTimer = timer
    }

    private var userRecentlyActive: Bool {
        let anyInput = CGEventType(rawValue: ~0)!
        let idle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: anyInput)
        return idle < Self.idleInputThreshold
    }

    private func handleAccessibilityChange(_ notification: CFString) {
        guard isHeliumForeground else { return }
        if CFEqual(notification, kAXFocusedWindowChangedNotification as CFString) {
            reattachFocusedWindowTitleObserver()
        }
        // Title changes signal an actual tab switch or navigation; fire promptly.
        if CFEqual(notification, Self.windowTitleNotification) {
            debounceWorkItem?.cancel()
            debounceWorkItem = nil
            onChange()
            return
        }
        // Coalesce noisy focus changes (typing/clicking inside web content).
        debounceWorkItem?.cancel()
        let workItem = DispatchWorkItem { [weak self] in
            guard let self, self.isHeliumForeground else { return }
            self.onChange()
        }
        debounceWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.debounceInterval, execute: workItem)
    }

    private func runningHelium(
        preferredApplication: NSRunningApplication? = nil
    ) -> NSRunningApplication? {
        if let preferredApplication,
           preferredApplication.bundleIdentifier == HeliumBridge.bundleID,
           !preferredApplication.isTerminated {
            return preferredApplication
        }
        return workspace.runningApplications.first {
            $0.bundleIdentifier == HeliumBridge.bundleID && !$0.isTerminated
        }
    }

    private var isHeliumForeground: Bool {
        workspace.frontmostApplication?.bundleIdentifier == HeliumBridge.bundleID
    }

    private static let accessibilityCallback: AXObserverCallback = { _, _, notification, refcon in
        guard let refcon else { return }
        Unmanaged<CallbackContext>.fromOpaque(refcon).takeUnretainedValue().notify(notification: notification)
    }
}
