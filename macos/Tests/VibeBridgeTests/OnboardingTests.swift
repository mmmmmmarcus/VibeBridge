import RemoteAudioProtocol
import XCTest
import SwiftUI
@testable import VibeBridge

final class OnboardingTests: XCTestCase {
    private func isolatedDefaults() -> UserDefaults {
        let name = "VibeBridge.OnboardingTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        addTeardownBlock { UserDefaults(suiteName: name)?.removePersistentDomain(forName: name) }
        return defaults
    }

    func testFirstRunRemainsPendingUntilAnAssignableMappingIsConfirmed() {
        let defaults = isolatedDefaults()
        XCTAssertTrue(OnboardingState.needsPresentation(defaults: defaults))
        XCTAssertFalse(OnboardingState.complete(action: .advancedMenu, defaults: defaults))
        XCTAssertTrue(OnboardingState.needsPresentation(defaults: defaults))
        XCTAssertNil(defaults.string(forKey: "siriButtonAction"))
        XCTAssertTrue(OnboardingState.complete(action: .rightOpt, defaults: defaults))
        XCTAssertEqual(defaults.string(forKey: "siriButtonAction"), ButtonAction.rightOpt.rawValue)
        XCTAssertFalse(OnboardingState.needsPresentation(defaults: defaults))
    }

    func testExistingInstallKeepsItsMappingAndDoesNotForceOnboarding() {
        let defaults = isolatedDefaults()
        defaults.set(ButtonAction.rightCmd.rawValue, forKey: "siriButtonAction")
        XCTAssertFalse(OnboardingState.needsPresentation(defaults: defaults))
        XCTAssertEqual(defaults.string(forKey: "siriButtonAction"), ButtonAction.rightCmd.rawValue)
        XCTAssertEqual(defaults.integer(forKey: OnboardingState.completionKey), 1)
    }

    func testGuideFollowsTheRequestedOrder() {
        XCTAssertEqual(OnboardingPage.all, [.welcome, .setup, .siri, .deleteWord, .newLine,
                                            .arrowKeys, .advancedMenu, .cursor])
    }
}
