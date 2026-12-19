import AppKit
import ApplicationServices
import HeliarcCore
import OSLog

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation {
    private let logger = Logger(subsystem: "build.robin.heliarc", category: "launch")
    private let permissions = PermissionState()
    private let settings = HeliarcSettings()
    private let updateService = UpdateService()
    private lazy var controller = HeliarcController(settings: settings)
    private var setupWindowController: SetupWindowController?
    private var feedbackWindowController: FeedbackWindowController?
    private var statusItem: NSStatusItem?
    private var permissionTimer: Timer?
    private var settingsToken: UUID?
    private var launchedAtLogin = false

    func applicationWillFinishLaunching(_ notification: Notification) {
        settings.refreshLaunchAtLogin()
        let loginItemFlag = NSAppleEventManager.shared().currentAppleEvent?
            .paramDescriptor(forKeyword: AEKeyword(keyAELaunchedAsLogInItem)) != nil
        let secondsSinceLogin = LaunchPolicy.secondsSinceLogin()
        launchedAtLogin = LaunchPolicy.isLoginItemLaunch(
            loginItemFlag: loginItemFlag,
            launchAtLogin: settings.launchAtLogin,
            secondsSinceLogin: secondsSinceLogin
        )
        logger.info("Launch: login item flag \(loginItemFlag, privacy: .public), launch at login \(self.settings.launchAtLogin, privacy: .public), login start \(self.launchedAtLogin, privacy: .public), \(Int(secondsSinceLogin), privacy: .public)s since login")
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        installMainMenu()
        updateService.start()
        controller.permissions = permissions
        setMenuBarVisible(settings.showMenuBarIcon)
        settingsToken = settings.addObserver { [weak self] in
            guard let self else { return }
            self.setMenuBarVisible(self.settings.showMenuBarIcon)
        }
        if shouldShowSetupOnLaunch {
            showSetup()
        }
        if !AXIsProcessTrusted() {
            controller.requestAccessibility(openSettings: false)
        }
        controller.start()
        controller.pollPermissions()
        updatePermissionPolling()
    }

    func applicationWillTerminate(_ notification: Notification) {
        updateService.installStagedUpdateOnQuit()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showSetup()
        return true
    }

    /// Heliarc is a menu bar utility, so a launch at login stays in the background.
    /// The setup window opens only when the user opened the app themselves or when
    /// Heliarc cannot work without the Accessibility permission.
    private var shouldShowSetupOnLaunch: Bool {
        !launchedAtLogin || !AXIsProcessTrusted()
    }

    @objc private func showSetup() {
        settings.refreshLaunchAtLogin()
        if setupWindowController == nil {
            setupWindowController = SetupWindowController(
                permissions: permissions,
                settings: settings,
                updateService: updateService,
                requestAccessibility: { [weak self] in
                    self?.controller.requestAccessibility(openSettings: true)
                    self?.updatePermissionPolling()
                },
                retryAutomation: { [weak self] in self?.controller.handleAutomationAction() },
                requestScreenRecording: { [weak self] in
                    self?.controller.requestScreenRecording()
                    self?.updatePermissionPolling()
                },
                refreshOnActivate: { [weak self] in
                    guard let self else { return }
                    self.settings.refreshLaunchAtLogin()
                    self.controller.refreshOnSetupActivate()
                    self.updatePermissionPolling()
                },
                resetFaviconCache: { [weak self] in self?.controller.resetFaviconCache() },
                sendFeedback: { [weak self] in self?.showFeedback() },
                onClose: { [weak self] in
                    self?.setupWindowController = nil
                    self?.updatePermissionPolling()
                }
            )
        }
        controller.pollPermissions()
        updatePermissionPolling()
        setupWindowController?.window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func updatePermissionPolling() {
        let shouldPoll = PermissionOnboardingPolicy.shouldPollPermissions(
            setupVisible: setupWindowController != nil,
            accessibility: permissions.accessibility,
            screenRecording: permissions.screenRecording
        )
        if !shouldPoll {
            permissionTimer?.invalidate()
            permissionTimer = nil
            return
        }
        guard permissionTimer == nil else { return }
        let timer = Timer(timeInterval: 2, repeats: true) { [weak self] _ in
            guard let self else { return }
            self.controller.pollPermissions()
            self.updatePermissionPolling()
        }
        timer.tolerance = 0.5
        RunLoop.main.add(timer, forMode: .common)
        permissionTimer = timer
    }

    @objc private func showFeedback() {
        if feedbackWindowController?.window?.isVisible != true {
            feedbackWindowController = FeedbackWindowController(
                permissions: permissions,
                settings: settings,
                onClose: { [weak self] in self?.feedbackWindowController = nil }
            )
        }
        feedbackWindowController?.window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    @objc private func checkForUpdates() {
        updateService.checkForUpdates()
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(checkForUpdates) {
            return updateService.canCheckForUpdates
        }
        return true
    }

    /// Accessory apps have no default menu bar, so standard Edit shortcuts (Cmd-V, Cmd-C, etc.)
    /// need an explicit main menu to route through the responder chain in setup/feedback windows.
    private func installMainMenu() {
        let mainMenu = NSMenu()

        // AppKit treats item 0 as the application menu; keep Quit in the menu bar only so
        // Cmd-Q cannot accidentally stop the background utility or bypass in-flight feedback sends.
        let appMenuItem = NSMenuItem()
        appMenuItem.submenu = NSMenu()
        mainMenu.addItem(appMenuItem)

        let editMenuItem = NSMenuItem()
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        let redoItem = editMenu.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "z")
        redoItem.keyEquivalentModifierMask = [.command, .shift]
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)

        let windowMenuItem = NSMenuItem()
        let windowMenu = NSMenu(title: "Window")
        windowMenu.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        windowMenuItem.submenu = windowMenu
        mainMenu.addItem(windowMenuItem)

        NSApp.mainMenu = mainMenu
    }

    private func setMenuBarVisible(_ visible: Bool) {
        if !visible {
            if let statusItem { NSStatusBar.system.removeStatusItem(statusItem) }
            statusItem = nil
            return
        }
        guard statusItem == nil else { return }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = HeliarcAssets.menuBarIcon
            ?? NSImage(systemSymbolName: "rectangle.3.group", accessibilityDescription: "Heliarc")
        let menu = NSMenu()
        menu.addItem(withTitle: "Heliarc setup…", action: #selector(showSetup), keyEquivalent: "")
        menu.addItem(withTitle: "Check for updates…", action: #selector(checkForUpdates), keyEquivalent: "")
        menu.addItem(withTitle: "Send feedback…", action: #selector(showFeedback), keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit Heliarc", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        item.menu = menu
        statusItem = item
    }
}

if UpdateService.runApplierIfRequested(arguments: CommandLine.arguments) {
    exit(0)
}

let application = NSApplication.shared
let delegate = AppDelegate()
application.delegate = delegate
application.run()
