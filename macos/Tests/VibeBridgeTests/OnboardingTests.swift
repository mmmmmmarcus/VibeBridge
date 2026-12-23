import XCTest
@testable import VibeBridge

final class OnboardingTests: XCTestCase {
    private func isolatedDefaults() -> UserDefaults {
        let name = "VibeBridge.OnboardingTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        addTeardownBlock { UserDefaults(suiteName: name)?.removePersistentDomain(forName: name) }
        return defaults
    }

    func testFirstRunCompletesWithoutCreatingASiriMapping() {
        let defaults = isolatedDefaults()
        XCTAssertTrue(OnboardingState.needsPresentation(defaults: defaults))
        OnboardingState.complete(defaults: defaults)
        XCTAssertFalse(OnboardingState.needsPresentation(defaults: defaults))
        XCTAssertNil(defaults.object(forKey: "siriButtonAction"))
    }

    func testExistingInstallKeepsItsMappingAndDoesNotForceOnboarding() {
        let defaults = isolatedDefaults()
        defaults.set(ButtonAction.rightCmd.rawValue, forKey: "siriButtonAction")
        XCTAssertFalse(OnboardingState.needsPresentation(defaults: defaults))
        OnboardingState.complete(defaults: defaults)
        XCTAssertEqual(defaults.string(forKey: "siriButtonAction"), ButtonAction.rightCmd.rawValue)
        XCTAssertEqual(defaults.integer(forKey: OnboardingState.completionKey), 1)
    }

    @MainActor func testGuideStartsAtWelcomeAndEndsWithPermissions() {
        let model = OnboardingModel(access: OnboardingAccess())
        XCTAssertEqual(model.page, .welcome)
        XCTAssertEqual(OnboardingPage.allCases, [.welcome, .permissions])
        model.page = .permissions
        model.access.bluetooth = true
        XCTAssertEqual(model.page, .permissions)
    }
}
