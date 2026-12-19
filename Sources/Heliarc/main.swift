import AppKit
import ApplicationServices
import Combine
import HeliarcCore
import OSLog
import Sparkle
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private let logger = Logger(subsystem: "build.robin.heliarc", category: "launch")
    private let permissions = PermissionState()
    private let settings = HeliarcSettings()
    private let updateService = UpdateService()
    private lazy var controller = HeliarcController(settings: settings)
    private var setupWindow: NSWindow?
    private var feedbackWindow: NSWindow?
    private var feedbackSession = FeedbackSession()
    private var statusItem: NSStatusItem?
    private var permissionTimer: Timer?
    private var menuBarVisibility: AnyCancellable?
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
        NSApp.applicationIconImage = HeliarcAssets.appIcon
        updateService.start()
        controller.permissions = permissions
        menuBarVisibility = settings.$showMenuBarIcon
            .removeDuplicates()
            .sink { [weak self] visible in self?.setMenuBarVisible(visible) }
        if shouldShowSetupOnLaunch {
            showSetup()
        }
        controller.requestAccessibility()
        controller.start()
        if !controller.pollPermissions() {
            permissionTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] timer in
                if self?.controller.pollPermissions() == true {
                    timer.invalidate()
                    self?.permissionTimer = nil
                }
            }
        }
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
        if setupWindow == nil {
            let view = SetupView(
                permissions: permissions,
                settings: settings,
                updateService: updateService,
                requestAccessibility: { [weak self] in self?.controller.requestAccessibility() },
                retryAutomation: { [weak self] in self?.controller.checkAutomation() },
                requestScreenRecording: { [weak self] in self?.controller.requestScreenRecording() },
                resetFaviconCache: { [weak self] in self?.controller.resetFaviconCache() },
                sendFeedback: { [weak self] in self?.showFeedback() }
            )
            let window = NSWindow(contentViewController: NSHostingController(rootView: view))
            window.title = "Heliarc setup"
            window.styleMask = [.titled, .closable]
            window.isReleasedWhenClosed = false
            window.center()
            setupWindow = window
        }
        setupWindow?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    @objc private func showFeedback() {
        // Closing the window discards a draft, so a later open starts a fresh form.
        if feedbackWindow?.isVisible != true {
            feedbackSession = FeedbackSession()
            let view = FeedbackView(session: feedbackSession, permissions: permissions, settings: settings) { [weak self] in
                self?.feedbackWindow?.close()
                self?.feedbackWindow = nil
            }
            let window = NSWindow(contentViewController: NSHostingController(rootView: view))
            window.title = "Heliarc feedback"
            window.styleMask = [.titled, .closable]
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.center()
            feedbackWindow = window
        }
        feedbackWindow?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    /// A feedback send in flight keeps its window open so it can't be sent twice or lose its result.
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        sender !== feedbackWindow || !feedbackSession.isSubmitting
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
        let updateItem = menu.addItem(
            withTitle: "Check for updates…",
            action: #selector(SPUStandardUpdaterController.checkForUpdates(_:)),
            keyEquivalent: ""
        )
        updateItem.target = updateService.updaterController
        menu.addItem(withTitle: "Send feedback…", action: #selector(showFeedback), keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit Heliarc", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        item.menu = menu
        statusItem = item
    }
}

let application = NSApplication.shared
let delegate = AppDelegate()
application.delegate = delegate
application.run()
