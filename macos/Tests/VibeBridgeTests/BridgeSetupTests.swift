import ServiceManagement
import XCTest
@testable import VibeBridge

final class BridgeSetupTests: XCTestCase {
    func testFirstInstallAllowsRegisteringAnUnrecordedDaemon() {
        XCTAssertEqual(PrivilegedHelperState(status: .notFound, bundled: true), .notRegistered)
        XCTAssertEqual(PrivilegedHelperState(status: .notRegistered, bundled: true), .notRegistered)
        XCTAssertEqual(PrivilegedHelperState(status: .requiresApproval, bundled: true), .awaitingApproval)
        XCTAssertEqual(PrivilegedHelperState(status: .enabled, bundled: true), .ready)
        XCTAssertEqual(PrivilegedHelperState(status: .notFound, bundled: false), .unsupported)
    }

    @MainActor func testFreshSetupNeverStartsCaptureOrSkipsApproval() throws {
        var calls = [String]()
        let actions = SettingsActions(setUpHelper: { calls.append("helper") },
                                      installDriver: { calls.append("driver") },
                                      toggleBridge: { calls.append("capture") })
        var diagnostics = SettingsDiagnostics()
        diagnostics.setupIssues = SettingsDiagnostics.setupIssues(helper: .notRegistered, outputDeviceName: nil)
        let first = try XCTUnwrap(diagnostics.nextSetupIssue)
        XCTAssertEqual(first, .audioDriverMissing)
        XCTAssertNotNil(SetupGuide.actionTitle(first))
        XCTAssertNotNil(SetupGuide.guideActionTitle(first))
        SetupGuide.perform(first, actions: actions)
        XCTAssertEqual(calls, ["driver"])
        XCTAssertEqual(diagnostics.nextSetupIssue, first, "Cancelling Installer leaves setup available")
        diagnostics.setupIssues = SettingsDiagnostics.setupIssues(helper: .notRegistered, outputDeviceName: "VibeBridge")
        XCTAssertEqual(diagnostics.nextSetupIssue, .helperNotSetUp)
        SetupGuide.perform(try XCTUnwrap(diagnostics.nextSetupIssue), actions: actions)
        diagnostics.setupIssues = SettingsDiagnostics.setupIssues(helper: .awaitingApproval, outputDeviceName: "VibeBridge")
        XCTAssertEqual(diagnostics.nextSetupIssue, .helperAwaitingApproval)
        diagnostics.setupIssues = SettingsDiagnostics.setupIssues(helper: .ready, outputDeviceName: "VibeBridge")
        XCTAssertNil(diagnostics.nextSetupIssue)
        XCTAssertEqual(calls, ["driver", "helper"])
    }

    func testBlackHoleSkipsInstallationAndStopAlwaysRemainsAvailable() {
        var diagnostics = SettingsDiagnostics()
        diagnostics.setupIssues = SettingsDiagnostics.setupIssues(helper: .ready, outputDeviceName: "BlackHole 2ch")
        XCTAssertNil(diagnostics.nextSetupIssue)
        diagnostics.setupIssues = SettingsDiagnostics.setupIssues(helper: .ready, outputDeviceName: nil)
        XCTAssertEqual(diagnostics.nextSetupIssue, .audioDriverMissing)
        diagnostics.bridgeRunning = true
        XCTAssertNil(diagnostics.nextSetupIssue)
    }
}
