import AppKit
import Carbon.HIToolbox
import HeliarcCore
import OSLog

/// Registers the tab-switch shortcut via Carbon's `RegisterEventHotKey` only while
/// Helium is frontmost (or a switcher session is open). This avoids Accessibility /
/// Input Monitoring permissions and macOS 27.3's System & App Protection Override indicator.
final class HotKeyService {
    private enum HotKeyID: UInt32 {
        case forward = 1
        case backward = 2
        case probeForward = 3
        case probeBackward = 4
    }

    /// Four-character signature: 'HLRC'.
    private static let signature = OSType(0x484C_5243)

    private let logger = Logger(subsystem: "build.robin.heliarc", category: "hotkey")
    private let workspace: NSWorkspace
    private let onStep: (Bool) -> Void
    private let onErrorChange: (String?) -> Void

    private var eventHandlerRef: EventHandlerRef?
    private var forwardRef: EventHotKeyRef?
    private var backwardRef: EventHotKeyRef?
    private var workspaceObservers: [NSObjectProtocol] = []

    private var shortcut: ShortcutConfiguration?
    private var heliumFrontmost = false
    private var sessionActive = false
    private var started = false

    private var activeRepeatID: HotKeyID?
    private var repeatDelayTimer: Timer?
    private var repeatTimer: Timer?

    private(set) var registrationError: String? {
        didSet {
            if registrationError != oldValue {
                onErrorChange(registrationError)
            }
        }
    }

    init(
        workspace: NSWorkspace = .shared,
        onStep: @escaping (Bool) -> Void,
        onErrorChange: @escaping (String?) -> Void
    ) {
        self.workspace = workspace
        self.onStep = onStep
        self.onErrorChange = onErrorChange
    }

    deinit {
        stop()
    }

    func start(shortcut: ShortcutConfiguration?) {
        self.shortcut = shortcut
        guard !started else {
            syncRegistration()
            return
        }
        started = true
        installHandlerIfNeeded()
        observeWorkspaceActivation()
        heliumFrontmost = workspace.frontmostApplication?.bundleIdentifier == HeliumBridge.bundleID
        syncRegistration()
        if forwardRef == nil && backwardRef == nil, let shortcut {
            probeShortcut(shortcut)
        }
    }

    func stop() {
        cancelRepeat()
        unregisterHotKeys()
        workspaceObservers.forEach(workspace.notificationCenter.removeObserver)
        workspaceObservers = []
        if let eventHandlerRef {
            RemoveEventHandler(eventHandlerRef)
            self.eventHandlerRef = nil
        }
        started = false
    }

    func updateShortcut(_ shortcut: ShortcutConfiguration?) {
        guard self.shortcut != shortcut else { return }
        self.shortcut = shortcut
        registrationError = nil
        cancelRepeat()
        unregisterHotKeys()
        syncRegistration()
        if forwardRef == nil && backwardRef == nil, let shortcut {
            probeShortcut(shortcut)
        }
    }

    func setSessionActive(_ active: Bool) {
        guard sessionActive != active else { return }
        sessionActive = active
        if !active {
            cancelRepeat()
            heliumFrontmost = workspace.frontmostApplication?.bundleIdentifier == HeliumBridge.bundleID
        }
        syncRegistration()
    }

    func cancelRepeat() {
        activeRepeatID = nil
        repeatDelayTimer?.invalidate()
        repeatDelayTimer = nil
        repeatTimer?.invalidate()
        repeatTimer = nil
    }

    private func installHandlerIfNeeded() {
        guard eventHandlerRef == nil else { return }
        var eventTypes = [
            EventTypeSpec(
                eventClass: OSType(kEventClassKeyboard),
                eventKind: UInt32(kEventHotKeyPressed)
            ),
            EventTypeSpec(
                eventClass: OSType(kEventClassKeyboard),
                eventKind: UInt32(kEventHotKeyReleased)
            ),
        ]
        let userData = Unmanaged.passUnretained(self).toOpaque()
        let status = InstallEventHandler(
            GetEventDispatcherTarget(),
            { _, event, userData in
                guard let event, let userData else {
                    return OSStatus(eventNotHandledErr)
                }
                var hotKeyID = EventHotKeyID()
                let paramStatus = GetEventParameter(
                    event,
                    EventParamName(kEventParamDirectObject),
                    EventParamType(typeEventHotKeyID),
                    nil,
                    MemoryLayout<EventHotKeyID>.size,
                    nil,
                    &hotKeyID
                )
                guard paramStatus == noErr,
                      hotKeyID.signature == HotKeyService.signature,
                      let id = HotKeyID(rawValue: hotKeyID.id),
                      id == .forward || id == .backward else {
                    return OSStatus(eventNotHandledErr)
                }
                let service = Unmanaged<HotKeyService>.fromOpaque(userData).takeUnretainedValue()
                let kind = GetEventKind(event)
                if kind == UInt32(kEventHotKeyPressed) {
                    service.handleHotKeyPressed(id)
                } else if kind == UInt32(kEventHotKeyReleased) {
                    service.handleHotKeyReleased(id)
                }
                return noErr
            },
            eventTypes.count,
            &eventTypes,
            userData,
            &eventHandlerRef
        )
        if status != noErr {
            logger.error("Failed to install Carbon hotkey handler (status \(status, privacy: .public))")
        }
    }

    private func observeWorkspaceActivation() {
        let center = workspace.notificationCenter
        let activateObserver = center.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let self else { return }
            let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            self.heliumFrontmost = app?.bundleIdentifier == HeliumBridge.bundleID
            self.syncRegistration()
        }
        let deactivateObserver = center.addObserver(
            forName: NSWorkspace.didDeactivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let self else { return }
            let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            if app?.bundleIdentifier == HeliumBridge.bundleID {
                self.heliumFrontmost = false
                self.syncRegistration()
            }
        }
        let terminateObserver = center.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let self else { return }
            let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            if app?.bundleIdentifier == HeliumBridge.bundleID {
                self.heliumFrontmost = false
                self.syncRegistration()
            }
        }
        workspaceObservers = [activateObserver, deactivateObserver, terminateObserver]
    }

    private func syncRegistration() {
        guard started else { return }
        let shouldRegister = ShortcutRegistrationPolicy.shouldRegisterShortcut(
            hasShortcut: shortcut != nil,
            heliumFrontmost: heliumFrontmost,
            sessionActive: sessionActive
        )
        guard shouldRegister, let shortcut else {
            cancelRepeat()
            unregisterHotKeys()
            return
        }
        guard forwardRef == nil && backwardRef == nil else { return }
        registerHotKeys(for: shortcut)
    }

    private func registerHotKeys(for shortcut: ShortcutConfiguration) {
        guard let keyCode = UInt32(exactly: shortcut.keyCode) else { return }
        let baseModifiers = Self.carbonBaseModifiers(from: shortcut.modifiers)
        guard baseModifiers != 0 else { return }

        let forwardClaimed = !probeExclusiveAvailability(
            keyCode: keyCode,
            modifiers: baseModifiers,
            probeID: .probeForward
        )
        if !forwardClaimed {
            var forward: EventHotKeyRef?
            let forwardStatus = RegisterEventHotKey(
                keyCode,
                baseModifiers,
                EventHotKeyID(signature: Self.signature, id: HotKeyID.forward.rawValue),
                GetEventDispatcherTarget(),
                0,
                &forward
            )
            if forwardStatus == noErr, let forward {
                forwardRef = forward
            } else {
                logger.error("Failed to register forward hotkey \(shortcut.displayString, privacy: .public) (status \(forwardStatus, privacy: .public))")
            }
        }

        let backwardClaimed = !probeExclusiveAvailability(
            keyCode: keyCode,
            modifiers: baseModifiers | UInt32(shiftKey),
            probeID: .probeBackward
        )
        if !backwardClaimed {
            var backward: EventHotKeyRef?
            let backwardStatus = RegisterEventHotKey(
                keyCode,
                baseModifiers | UInt32(shiftKey),
                EventHotKeyID(signature: Self.signature, id: HotKeyID.backward.rawValue),
                GetEventDispatcherTarget(),
                0,
                &backward
            )
            if backwardStatus == noErr, let backward {
                backwardRef = backward
            } else {
                logger.error("Failed to register reverse hotkey ⇧\(shortcut.displayString, privacy: .public) (status \(backwardStatus, privacy: .public))")
            }
        }

        updateRegistrationError(
            for: shortcut,
            forwardAvailable: forwardRef != nil,
            backwardAvailable: backwardRef != nil
        )
    }

    /// Probes shortcut availability without keeping a hotkey registered, so Setup shows
    /// conflict feedback immediately even while Helium is not frontmost.
    private func probeShortcut(_ shortcut: ShortcutConfiguration) {
        guard let keyCode = UInt32(exactly: shortcut.keyCode) else { return }
        let baseModifiers = Self.carbonBaseModifiers(from: shortcut.modifiers)
        guard baseModifiers != 0 else { return }

        let forwardAvailable = probeExclusiveAvailability(
            keyCode: keyCode,
            modifiers: baseModifiers,
            probeID: .probeForward
        )
        let backwardAvailable = probeExclusiveAvailability(
            keyCode: keyCode,
            modifiers: baseModifiers | UInt32(shiftKey),
            probeID: .probeBackward
        )
        updateRegistrationError(
            for: shortcut,
            forwardAvailable: forwardAvailable,
            backwardAvailable: backwardAvailable
        )
    }

    private func probeExclusiveAvailability(
        keyCode: UInt32,
        modifiers: UInt32,
        probeID: HotKeyID
    ) -> Bool {
        var probe: EventHotKeyRef?
        let status = RegisterEventHotKey(
            keyCode,
            modifiers,
            EventHotKeyID(signature: Self.signature, id: probeID.rawValue),
            GetEventDispatcherTarget(),
            OptionBits(kEventHotKeyExclusive),
            &probe
        )
        if let probe {
            UnregisterEventHotKey(probe)
        }
        return status == noErr
    }

    private func updateRegistrationError(
        for shortcut: ShortcutConfiguration,
        forwardAvailable: Bool,
        backwardAvailable: Bool
    ) {
        if !forwardAvailable {
            registrationError = "\(shortcut.displayString) is already claimed by another app. Choose a different shortcut or unbind it there."
        } else if !backwardAvailable {
            registrationError = "⇧\(shortcut.displayString) is claimed by another app (forward switching still works)."
        } else {
            registrationError = nil
        }
    }

    private func unregisterHotKeys() {
        if let forwardRef {
            UnregisterEventHotKey(forwardRef)
            self.forwardRef = nil
        }
        if let backwardRef {
            UnregisterEventHotKey(backwardRef)
            self.backwardRef = nil
        }
    }

    private func handleHotKeyPressed(_ id: HotKeyID) {
        let backward = id == .backward
        onStep(backward)
        startRepeat(for: id, backward: backward)
    }

    private func handleHotKeyReleased(_ id: HotKeyID) {
        if activeRepeatID == id {
            cancelRepeat()
        }
    }

    private func startRepeat(for id: HotKeyID, backward: Bool) {
        cancelRepeat()
        activeRepeatID = id
        let timing = ShortcutRegistrationPolicy.sanitizedKeyRepeat(
            delay: NSEvent.keyRepeatDelay,
            interval: NSEvent.keyRepeatInterval
        )
        let delayTimer = Timer(timeInterval: timing.delay, repeats: false) { [weak self] _ in
            guard let self, self.activeRepeatID == id, self.sessionActive else { return }
            self.onStep(backward)
            let repeating = Timer(timeInterval: timing.interval, repeats: true) { [weak self] _ in
                guard let self, self.activeRepeatID == id, self.sessionActive else {
                    self?.cancelRepeat()
                    return
                }
                self.onStep(backward)
            }
            RunLoop.main.add(repeating, forMode: .common)
            self.repeatTimer = repeating
        }
        RunLoop.main.add(delayTimer, forMode: .common)
        repeatDelayTimer = delayTimer
    }

    static func carbonBaseModifiers(from rawCGFlags: UInt64) -> UInt32 {
        let flags = CGEventFlags(rawValue: rawCGFlags)
        var carbon: UInt32 = 0
        if flags.contains(.maskControl) { carbon |= UInt32(controlKey) }
        if flags.contains(.maskAlternate) { carbon |= UInt32(optionKey) }
        if flags.contains(.maskCommand) { carbon |= UInt32(cmdKey) }
        return carbon
    }

    static func appKitBaseModifiers(from rawCGFlags: UInt64) -> NSEvent.ModifierFlags {
        let flags = CGEventFlags(rawValue: rawCGFlags)
        var result: NSEvent.ModifierFlags = []
        if flags.contains(.maskControl) { result.insert(.control) }
        if flags.contains(.maskAlternate) { result.insert(.option) }
        if flags.contains(.maskCommand) { result.insert(.command) }
        return result
    }
}
