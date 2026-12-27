#if canImport(UIKit)
import SwiftUI
import XCTest
@testable import ReplayOps

/// What a screen is called in the replay's steps and in Journeys.
final class ScreenNameTests: XCTestCase {
  private final class CheckoutController: UIViewController {}
  private final class SheetController: UIViewController {}
  private final class RNSScreen: UIViewController {}
  private final class _SheetOfTheSystem: UIViewController {}
  private final class RCTFabricModalHostViewController: UIViewController {}
  private final class RNSomethingController: UIViewController {}
  private struct ProfileView: View { var body: some View { Text("x") } }

  private var tracker: ScreenTracker!
  private var seen: [String] = []

  override func setUp() {
    tracker = ScreenTracker()
    seen = []
    tracker.onScreen = { [unowned self] in seen.append($0) }
  }

  func testAContainerIsNotAScreen() {
    tracker.report(CheckoutController())
    tracker.report(UINavigationController())
    tracker.report(UIViewController())
    XCTAssertEqual(seen, ["CheckoutController"])
  }

  /// Every route of a React Native app is the same controller: the name the
  /// app gives in JavaScript is the one that counts.
  func testReactNativesControllersAreNotScreens() {
    tracker.named("Checkout")
    tracker.report(RNSScreen())
    tracker.report(RCTFabricModalHostViewController())
    XCTAssertEqual(seen, [])
    tracker.report(RNSomethingController())
    XCTAssertEqual(seen, ["RNSomethingController"])
  }

  func testTheNameTheAppGaveComesBackWithTheScreen() {
    let checkout = CheckoutController()
    tracker.report(checkout)
    tracker.named("Checkout")
    tracker.report(SheetController())
    tracker.report(checkout)
    XCTAssertEqual(seen, ["CheckoutController", "SheetController", "Checkout"])
  }

  /// "Save Password?" stayed the screen's name after it was answered.
  func testASheetOfTheSystemIsNotAScreen() throws {
    let name = "SFPasswordSavingRemoteViewController_"
    let made = try XCTUnwrap(objc_allocateClassPair(UIViewController.self, "Test\(name.dropLast())", 0))
    objc_registerClassPair(made)
    let sheet = try XCTUnwrap(made as? UIViewController.Type).init()
    tracker.report(CheckoutController())
    tracker.report(sheet)
    XCTAssertEqual(seen, ["CheckoutController"])
    XCTAssertTrue(ScreenTracker.isNoStepBack(sheet))
    // The one around it, in a public framework: `_SFAppPasswordSavingViewController`.
    XCTAssertTrue(ScreenTracker.isNoStepBack(_SheetOfTheSystem()))
  }

  func testAnAnsweredAlertIsNoStepBack() {
    XCTAssertTrue(ScreenTracker.isNoStepBack(UIAlertController(title: "Retry?", message: nil, preferredStyle: .alert)))
    XCTAssertFalse(ScreenTracker.isNoStepBack(CheckoutController()))
    XCTAssertFalse(ScreenTracker.isNoStepBack(RNSScreen()))
  }

  func testASwiftUIScreenIsNamedByItsView() {
    XCTAssertEqual(ScreenTracker.name(of: UIHostingController(rootView: ProfileView())), "ProfileView")
    XCTAssertEqual(ScreenTracker.name(of: UIHostingController(rootView: ProfileView().padding())), "ProfileView")
    XCTAssertNil(ScreenTracker.name(of: UIHostingController(rootView: AnyView(ProfileView()))))
  }
}
#endif
