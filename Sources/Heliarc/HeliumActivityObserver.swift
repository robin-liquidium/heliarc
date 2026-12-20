import AppKit
import CoreGraphics

/// Tracks Helium lifecycle and polls the active tab only while Helium is frontmost:
/// fast polling while actively interacting, relaxed backoff while idle, and zero
/// wakeups whenever Helium is not the frontmost application.
final class HeliumActivityObserver {
    private static let activePollInterval: TimeInterval = 0.4
    private static let activePollTolerance: TimeInterval = 0.08
    private static let idlePollInterval: TimeInterval = 2.5
    private static let idlePollTolerance: TimeInterval = 1.0
    private static let idleInputThreshold: TimeInterval = 8.0

    private let workspace: NSWorkspace
    private let onChange: () -> Void
    private let onHeliumLaunch: () -> Void
    private var workspaceObservers: [NSObjectProtocol] = []
    private var pollTimer: Timer?
    private var pollingInIdleMode = false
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
        stopPollTimer()
        workspaceObservers.forEach(workspace.notificationCenter.removeObserver)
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
        updatePollTimer()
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
                self?.handleLifecycleNotification(name)
            }
        }
    }

    private func handleLifecycleNotification(_ name: Notification.Name) {
        updatePollTimer()
        if name == NSWorkspace.didLaunchApplicationNotification {
            onHeliumLaunch()
        } else if name == NSWorkspace.didActivateApplicationNotification {
            onChange()
        }
    }

    private func updatePollTimer() {
        guard isHeliumForeground else {
            stopPollTimer()
            return
        }
        let idleMode = !userRecentlyActive
        if pollTimer != nil && pollingInIdleMode == idleMode {
            return
        }
        stopPollTimer()
        pollingInIdleMode = idleMode
        let interval = idleMode ? Self.idlePollInterval : Self.activePollInterval
        let tolerance = idleMode ? Self.idlePollTolerance : Self.activePollTolerance
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            guard let self else { return }
            guard self.isHeliumForeground else {
                self.stopPollTimer()
                return
            }
            if self.userRecentlyActive {
                if self.pollingInIdleMode {
                    self.updatePollTimer()
                }
                self.onChange()
            } else if !self.pollingInIdleMode {
                self.updatePollTimer()
            }
        }
        timer.tolerance = tolerance
        RunLoop.main.add(timer, forMode: .common)
        pollTimer = timer
    }

    private func stopPollTimer() {
        pollTimer?.invalidate()
        pollTimer = nil
    }

    private var userRecentlyActive: Bool {
        let anyInput = CGEventType(rawValue: ~0)!
        let idle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: anyInput)
        return idle < Self.idleInputThreshold
    }

    private var isHeliumForeground: Bool {
        workspace.frontmostApplication?.bundleIdentifier == HeliumBridge.bundleID
    }
}
