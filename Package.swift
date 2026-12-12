// swift-tools-version:5.9
import PackageDescription
import Foundation

// scripts/build-xcframework.sh sets this to build a dynamic framework for a
// binary distribution; an app adding the package gets the usual library.
let dynamic = ProcessInfo.processInfo.environment["REPLAYOPS_DYNAMIC"] == "1"

let package = Package(
  name: "ReplayOps",
  platforms: [.iOS(.v14), .macOS(.v12)],
  products: [.library(name: "ReplayOps", type: dynamic ? .dynamic : nil, targets: ["ReplayOps"])],
  targets: [
    // Fatal-signal capture. C, because a crashing process can only run
    // async-signal-safe code; see Sources/ReplayOpsCrash/crash.c.
    .target(name: "ReplayOpsCrash"),
    .target(
      name: "ReplayOps",
      dependencies: ["ReplayOpsCrash"],
      // Apple requires third-party SDKs to declare what they collect and which
      // "required reason" APIs they call. Xcode merges this into the app's
      // privacy report.
      resources: [.copy("PrivacyInfo.xcprivacy")]
    ),
    .testTarget(name: "ReplayOpsTests", dependencies: ["ReplayOps"]),
  ]
)
