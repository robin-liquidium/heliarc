import HeliarcCore
import XCTest

final class PermissionOnboardingPolicyTests: XCTestCase {
    func testAutomationAutoCheckWaitsForAccessibility() {
        XCTAssertFalse(PermissionOnboardingPolicy.shouldAutoCheckAutomation(accessibilityTrusted: false))
        XCTAssertTrue(PermissionOnboardingPolicy.shouldAutoCheckAutomation(accessibilityTrusted: true))
    }

    func testPermissionPollingKeepsIdleZeroWhenSetupClosedAndAccessibilityGranted() {
        XCTAssertFalse(
            PermissionOnboardingPolicy.shouldPollPermissions(
                setupVisible: false,
                accessibility: true,
                screenRecording: false
            )
        )
        XCTAssertFalse(
            PermissionOnboardingPolicy.shouldPollPermissions(
                setupVisible: true,
                accessibility: true,
                screenRecording: true
            )
        )
    }

    func testPermissionPollingRunsWhenAccessibilityMissingOrSetupAwaitsScreenRecording() {
        XCTAssertTrue(
            PermissionOnboardingPolicy.shouldPollPermissions(
                setupVisible: false,
                accessibility: false,
                screenRecording: false
            )
        )
        XCTAssertTrue(
            PermissionOnboardingPolicy.shouldPollPermissions(
                setupVisible: true,
                accessibility: true,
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
            PermissionOnboardingPolicy.accessibilitySettingsURL.absoluteString,
            "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
        )
        XCTAssertEqual(
            PermissionOnboardingPolicy.screenRecordingSettingsURL.absoluteString,
            "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"
        )
        XCTAssertEqual(
            PermissionOnboardingPolicy.automationSettingsURL.absoluteString,
            "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation"
        )
    }
}
