#if canImport(UIKit)
import SwiftUI
import XCTest
@testable import ReplayOps

/// What a screen is called in the replay's steps and in Journeys.
final class ScreenNameTests: XCTestCase {
  private final class CheckoutController: UIViewController {}
  private final class SheetController: UIViewController {}
  private final class RNSScreen: UIViewController {}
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

  func testASwiftUIScreenIsNamedByItsView() {
    XCTAssertEqual(ScreenTracker.name(of: UIHostingController(rootView: ProfileView())), "ProfileView")
    XCTAssertEqual(ScreenTracker.name(of: UIHostingController(rootView: ProfileView().padding())), "ProfileView")
    XCTAssertNil(ScreenTracker.name(of: UIHostingController(rootView: AnyView(ProfileView()))))
  }
}
#endif
