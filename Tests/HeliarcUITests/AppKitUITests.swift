import AppKit
import CoreGraphics
import HeliarcCore
import XCTest
@testable import Heliarc

/// Fast, non-blocking headless AppKit UI integration tests (zero mouse/keyboard hijacking,
/// zero focus stealing, zero disk bloat).
@MainActor
final class AppKitUITests: XCTestCase {
    override func setUp() {
        super.setUp()
        _ = NSApplication.shared
    }

    private func isolatedDefaults() -> (UserDefaults, String) {
        let suite = "build.robin.heliarc.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        return (defaults, suite)
    }

    private func solidCGImage(width: Int = 64, height: Int = 40, r: UInt8 = 40, g: UInt8 = 120, b: UInt8 = 240) -> CGImage {
        var pixels = [UInt8](repeating: 255, count: width * height * 4)
        for i in stride(from: 0, to: pixels.count, by: 4) {
            pixels[i] = r
            pixels[i + 1] = g
            pixels[i + 2] = b
            pixels[i + 3] = 255
        }
        let ctx = CGContext(
            data: &pixels,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        return ctx.makeImage()!
    }

    func testSwitcherPanelLaysOutTabsSelectsAndRendersOffscreen() throws {
        _ = NSApplication.shared
        let panel = SwitcherPanel(onHover: { _ in }, onClick: { _ in })
        let tabs = [
            BrowserTab(id: "t1", title: "Heliarc — GitHub", url: "https://github.com/robin-liquidium/heliarc"),
            BrowserTab(id: "t2", title: "Design Review Doc with a Very Long Title That Must Truncate Cleanly", url: "https://docs.example.com"),
            BrowserTab(id: "t3", title: "", url: "about:blank"),
            BrowserTab(id: "t4", title: "Linear", url: "https://linear.app"),
        ]
        let thumb = CachedImage(cgImage: solidCGImage(), accent: .blue)
        let favicon = CachedImage(cgImage: solidCGImage(width: 16, height: 16, r: 220, g: 80, b: 60), accent: .red)

        panel.presentOffscreenForTesting(
            tabs: tabs,
            selectedIndex: 0,
            animateSelection: false,
            thumbnails: ["t1": thumb],
            favicons: ["t2": favicon],
            over: NSRect(x: 0, y: 0, width: 1440, height: 900)
        )
        let host = try HeadlessWindowHost(existingWindow: panel)
        defer {
            panel.hideAndClear()
            host.close()
        }

        XCTAssertGreaterThan(panel.frame.width, 800)
        XCTAssertLessThanOrEqual(panel.frame.width, 1_200)
        host.assertLayoutInvariants()
        XCTAssertNotNil(host.findLabel(containing: "Untitled tab"))
        XCTAssertNotNil(host.findLabel(containing: "Heliarc"))

        // Advance selection and update media dynamically without focus stealing.
        panel.select(1)
        panel.setThumbnail(thumb, for: "t2")
        panel.setFavicon(favicon, for: "t4")
        panel.select(3)
        host.assertLayoutInvariants()
        try host.renderOffscreenSnapshot(named: "heliarc-switcher-light")

        host.setAppearance(.darkAqua)
        try host.renderOffscreenSnapshot(named: "heliarc-switcher-dark")
    }

    func testSetupWindowReflectsPermissionsSettingsAndLayoutInvariants() throws {
        let (defaults, suite) = isolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let permissions = PermissionState()
        permissions.automationMessage = "Ready"
        permissions.automationReady = true
        let settings = HeliarcSettings(defaults: defaults)
        let updater = UpdateService(defaults: defaults)

        let controller = SetupWindowController(
            permissions: permissions,
            settings: settings,
            updateService: updater,
            retryAutomation: {},
            requestScreenRecording: {},
            refreshOnActivate: {},
            resetFaviconCache: {},
            sendFeedback: {},
            onClose: {}
        )
        let window = try XCTUnwrap(controller.window)
        let host = try HeadlessWindowHost(existingWindow: window)
        defer { host.close() }

        XCTAssertEqual(window.title, "Heliarc setup")
        host.assertLayoutInvariants()
        XCTAssertNotNil(host.findButton(title: "Check for updates…"))

        // Toggling menu bar visibility reveals the hidden-app hint without overflowing window bounds.
        settings.showMenuBarIcon = false
        let hiddenHint = try XCTUnwrap(host.findLabel(containing: "Heliarc keeps running"))
        XCTAssertFalse(hiddenHint.isHidden)
        permissions.shortcutError = "Shortcut conflict detected"
        host.assertLayoutInvariants()
        try host.renderOffscreenSnapshot(named: "heliarc-setup-light")

        host.setAppearance(.darkAqua)
        try host.renderOffscreenSnapshot(named: "heliarc-setup-dark")
    }

    func testFeedbackWindowUpdatesSendEnabledStateAndCategoryPrompt() throws {
        let (defaults, suite) = isolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let controller = FeedbackWindowController(
            permissions: PermissionState(),
            settings: HeliarcSettings(defaults: defaults),
            onClose: {}
        )
        let window = try XCTUnwrap(controller.window)
        let host = try HeadlessWindowHost(existingWindow: window)
        defer { host.close() }

        XCTAssertEqual(window.title, "Heliarc feedback")
        let sendButton = try XCTUnwrap(host.findButton(title: "Send"))
        XCTAssertFalse(sendButton.isEnabled, "Send should stay disabled until feedback text is entered")

        let textView = try XCTUnwrap(host.allSubviews().compactMap { $0 as? NSTextView }.first)
        textView.string = "Tab switcher layout looks great"
        NotificationCenter.default.post(name: NSText.didChangeNotification, object: textView)
        XCTAssertTrue(sendButton.isEnabled)

        let segmented = try XCTUnwrap(host.allSubviews().compactMap { $0 as? NSSegmentedControl }.first)
        segmented.selectedSegment = 1
        _ = segmented.sendAction(segmented.action, to: segmented.target)
        host.assertLayoutInvariants()
        try host.renderOffscreenSnapshot(named: "heliarc-feedback-light")

        host.setAppearance(.darkAqua)
        try host.renderOffscreenSnapshot(named: "heliarc-feedback-dark")
    }
}
