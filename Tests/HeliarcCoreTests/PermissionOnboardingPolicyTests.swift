import HeliarcCore
import XCTest

final class PermissionOnboardingPolicyTests: XCTestCase {
    func testPermissionPollingKeepsIdleZeroWhenSetupClosedOrScreenRecordingGranted() {
        XCTAssertFalse(
            PermissionOnboardingPolicy.shouldPollPermissions(
                setupVisible: false,
                screenRecording: false
            )
        )
        XCTAssertFalse(
            PermissionOnboardingPolicy.shouldPollPermissions(
                setupVisible: true,
                screenRecording: true
            )
        )
    }

    func testPermissionPollingRunsOnlyWhenSetupAwaitsScreenRecording() {
        XCTAssertTrue(
            PermissionOnboardingPolicy.shouldPollPermissions(
                setupVisible: true,
                screenRecording: false
            )
        )
    }

    func testScreenRecordingOpensSettingsOnlyAfterInitialRequest() {
        XCTAssertFalse(
            PermissionOnboardingPolicy.shouldOpenScreenRecordingSettings(
                hasPermission: false,
                previouslyRequested: false
            )
        )
        XCTAssertTrue(
            PermissionOnboardingPolicy.shouldOpenScreenRecordingSettings(
                hasPermission: false,
                previouslyRequested: true
            )
        )
        XCTAssertFalse(
            PermissionOnboardingPolicy.shouldOpenScreenRecordingSettings(
                hasPermission: true,
                previouslyRequested: true
            )
        )
    }

    func testSystemSettingsURLsTargetExpectedPrivacyPanes() {
        XCTAssertEqual(
            PermissionOnboardingPolicy.screenRecordingSettingsURL.absoluteString,
            "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"
        )
        XCTAssertEqual(
            PermissionOnboardingPolicy.automationSettingsURL.absoluteString,
            "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation"
        )
    }

    func testShortcutRegistrationOnlyActivatesForHeliumOrActiveSession() {
        XCTAssertFalse(
            ShortcutRegistrationPolicy.shouldRegisterShortcut(
                hasShortcut: false,
                heliumFrontmost: true,
                sessionActive: true
            )
        )
        XCTAssertFalse(
            ShortcutRegistrationPolicy.shouldRegisterShortcut(
                hasShortcut: true,
                heliumFrontmost: false,
                sessionActive: false
            )
        )
        XCTAssertTrue(
            ShortcutRegistrationPolicy.shouldRegisterShortcut(
                hasShortcut: true,
                heliumFrontmost: true,
                sessionActive: false
            )
        )
        XCTAssertTrue(
            ShortcutRegistrationPolicy.shouldRegisterShortcut(
                hasShortcut: true,
                heliumFrontmost: false,
                sessionActive: true
            )
        )
    }

    func testSanitizedKeyRepeatClampsInvalidAndExtremeSystemValues() {
        let fallback = ShortcutRegistrationPolicy.sanitizedKeyRepeat(delay: 0, interval: -1)
        XCTAssertEqual(fallback.delay, 0.35, accuracy: 0.001)
        XCTAssertEqual(fallback.interval, 0.08, accuracy: 0.001)

        let clampedLow = ShortcutRegistrationPolicy.sanitizedKeyRepeat(delay: 0.01, interval: 0.001)
        XCTAssertEqual(clampedLow.delay, 0.15, accuracy: 0.001)
        XCTAssertEqual(clampedLow.interval, 0.03, accuracy: 0.001)

        let clampedHigh = ShortcutRegistrationPolicy.sanitizedKeyRepeat(delay: 10, interval: 5)
        XCTAssertEqual(clampedHigh.delay, 2.0, accuracy: 0.001)
        XCTAssertEqual(clampedHigh.interval, 0.5, accuracy: 0.001)

        let normal = ShortcutRegistrationPolicy.sanitizedKeyRepeat(delay: 0.4, interval: 0.1)
        XCTAssertEqual(normal.delay, 0.4, accuracy: 0.001)
        XCTAssertEqual(normal.interval, 0.1, accuracy: 0.001)
    }
}
