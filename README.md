# ReplayOps iOS SDK

```ruby
pod 'ReplayOps', :git => 'https://github.com/cundaai/replayops-ios.git', :tag => '0.6.2'   # CocoaPods (trunk is read-only since 2.12.2026)
```
```swift
.package(url: "https://github.com/cundaai/replayops-ios", from: "0.6.2")   // Swift Package Manager
```

> **React Native, Flutter, Android or .NET MAUI?** Use `@replayops/react-native`
> (npm), `replayops_flutter` (pub.dev), `ai.replayops:replayops-android` (Maven
> Central) or `ReplayOps.Maui` (NuGet); they bring this SDK with them on iOS.
> Every platform step by step, including what React Native and Flutter apps need
> on Android: [replayops.ai/docs/mobile](https://replayops.ai/docs/mobile).

Session replay for native iOS apps. A UIKit/SwiftUI app has no DOM, so instead
of a mutation stream this records what the screen actually looked like — masked
and downscaled on the device — plus the touches and screen changes between
frames.

```swift
import ReplayOps

var config = ReplayOpsConfig(
  projectId: "…",
  apiKey: "ro_live_…",          // public, project-scoped
  endpoint: "https://replayops.ai"
)
ReplayOps.start(config)
ReplayOps.identify(userId: "u_42", traits: ["plan": "pro"])
```

Objective-C apps use `ROReplayOps` and `ROConfig`, which forward to the same SDK:

```objc
@import ReplayOps;

ROConfig *config = [[ROConfig alloc] initWithProjectId:@"…" apiKey:@"ro_live_…"
                                              endpoint:@"https://replayops.ai"];
[ROReplayOps startWithConfig:config];
[ROReplayOps identify:@"u_42" traits:@{@"plan": @"pro"}];
```

## What is captured

| | |
| --- | --- |
| Frames | Change-driven: an idle screen produces none, an unchanged one is never re-sent. ~25–30 KB per frame on a phone at the default scale/quality. |
| Touches | Taps, double taps, long presses, scrolls and swipes, named by the control around the finger: its accessibility identifier, label or title. Name one yourself with `ReplayOps.setName("Pay", for: button)` or, in SwiftUI, `.replayOpsName("Pay")`. With `maskAllText` titles are not sent. |
| Screens | From `viewDidAppear`, sent as `app://ScreenName`. Containers (navigation, tab bar) and system controllers are not screens. A name given with `ReplayOps.setScreen("Cart")` stays with that screen when the user comes back to it. They become journey steps, so funnels and path analysis work the same as on the web. |
| Custom events | `ReplayOps.track("checkout_started", properties: [...])`. |

## Privacy

Masking happens **before** the image is encoded, so a masked value never exists
in the bytes that leave the device.

| Default | Behaviour |
| ------- | --------- |
| `maskInputs = true` | Every text field and text view is masked — typed values are the ones that are almost always personal. |
| always on | Secure fields, and fields whose `textContentType` is a password, one-time code, card number or phone number. Not configurable. |
| `maskAllText = false` | Labels stay readable, matching the web SDK. Turn it on for apps that show sensitive data everywhere. |
| `maskWebViews = true` | Every `WKWebView` is covered whole: its fields are DOM elements this SDK can't see. |
| always on | A `FlutterView` (Flutter without the `replayops_flutter` plugin) is covered whole. |
| `ReplayOps.mask(view)` | Mark anything else — an image, a chart, a signature, a label with a card number. |
| `.replayOpsMask()` | The same for a SwiftUI view: `Text(account.iban).replayOpsMask()`. Covers whatever the view draws. |

**SwiftUI.** `TextField`, `SecureField` and multi-line `TextField(axis: .vertical)`
are UIKit fields underneath and masked like them (secure fields always).
`maskAllText` also covers SwiftUI `Text`, which iOS 26 draws as bare layers
with no view behind them; the SDK walks the layer tree to find them. Images
and anything else private: `.replayOpsMask()`. Verified on the iOS 26.5
simulator; see `docs/mobile-masking-test-report.md`.

### PIN and OTP screens

Where a finger lands on a keypad is the PIN. Pause touch recording while such a
screen is open:

```swift
.onAppear { ReplayOps.pauseTouchTracking() }      // SwiftUI
.onDisappear { ReplayOps.resumeTouchTracking() }
// UIKit: viewDidAppear / viewWillDisappear; Objective-C: [ROReplayOps pauseTouchTracking]
```

While paused no touch reaches the session: no position, no kind, no target, so
nothing in the replay, the heatmap, rage-tap detection or Live. Frames are still
captured and masked; mask the keypad and the dots too, so a pressed key can't
show in a frame. A gesture that began or ended while paused is dropped whole.
The pause is not tied to a recording (it holds across `stop`/`start`).

The keyboard needs no pause from 0.6.2: touches on the system keyboard, on your
own `inputView` and on the bar above it (`inputAccessoryView`) are never
recorded. A button in that bar works as before and leaves no tap.

### Consent (KVKK/GDPR)

`config.requireConsent = true` records nothing until `ReplayOps.optIn()`.
`ReplayOps.optOut()` stops, deletes what was not sent and the anonymous id, and
is remembered across launches. The package ships Apple's privacy manifest
(`PrivacyInfo.xcprivacy`). It declares no tracking; what to answer in App
Store Connect's privacy details is in the ReplayOps documentation, "Mobile SDKs:
store and privacy compliance".

## Configuration worth knowing

| Option | Default | Meaning |
| ------ | ------- | ------- |
| `samplingRate` | `1.0` | Fraction of launches recorded. |
| `minFrameIntervalMs` | `400` | Floor between frames; capture is change-driven on top of it. |
| `maxFrameIntervalMs` | `5000` | How often an unchanged screen is sent again while someone watches live; a recording carries it once. |
| `frameScale` / `frameQuality` | `1.0` / `0.6` | Frame resolution as a fraction of the screen's logical **points**, and JPEG quality. 1.0 is one pixel per point — the fidelity the player draws at, so the image needs no resampling. Lower it to trade legibility for bytes. |
| `maxFrameDimension` | `1200` | Longest edge in pixels. Caps large screens; applied on top of `frameScale`, never above it. |
| `maxBatchEvents` / `flushIntervalMs` | `12` / `10000` | Upload triggers, whichever comes first. |
| `debugLogging` | `false` | Logs what is captured and what the collector answers. Integration only. |

## Local development

```bash
swift build                    # library
swift test                     # the pure rules, crash report parsing, hang watchdog (needs Xcode)
Tests/CrashHandler/run.sh      # crashes real processes and checks the signal handler (macOS, CLT only)
scripts/build-xcframework.sh   # ReplayOps.xcframework (device + simulator), for binary distribution
```

`DemoApp/` is a self-driving app used to verify the whole path against a real
collector — it scrolls, navigates and comes back on its own, so a verification
run needs no UI automation:

```bash
SDK=$(xcrun --sdk iphonesimulator --show-sdk-path)
cd DemoApp
xcrun --sdk iphonesimulator clang -c -target arm64-apple-ios17.0-simulator -isysroot "$SDK" \
  -I ../Sources/ReplayOpsCrash/include ../Sources/ReplayOpsCrash/crash.c -o /tmp/ro-crash.o
xcrun --sdk iphonesimulator swiftc -target arm64-apple-ios17.0-simulator \
  -sdk "$SDK" -framework UIKit -framework WebKit -framework SwiftUI -import-objc-header ../Sources/ReplayOpsCrash/include/ReplayOpsCrash.h \
  main.swift SwiftUIProbe.swift ../Sources/ReplayOps/*.swift /tmp/ro-crash.o -o ReplayOpsDemo.app/ReplayOpsDemo

UDID=$(xcrun simctl list devices available | grep -m1 -o '[0-9A-F-]\{36\}')
xcrun simctl boot "$UDID"; xcrun simctl install "$UDID" ReplayOpsDemo.app
export SIMCTL_CHILD_RO_PROJECT=… SIMCTL_CHILD_RO_KEY=… SIMCTL_CHILD_RO_ENDPOINT=… SIMCTL_CHILD_RO_AUTOPILOT=1
xcrun simctl launch --terminate-running-process "$UDID" ai.replayops.demo

# 0.5.0 SwiftUI masking: RO_SCREEN=swiftui (RO_MASK_ALL_TEXT=1 for maskAllText, RO_PIN=1 opens the
# PIN pad, RO_DUMP_LAYERS=1 writes the window's layer classes to tmp/layers.txt for a new iOS release)
# 0.2.0 failures: RO_ACTION=swiftcrash | segv | hang (launch again to send a crash)
SIMCTL_CHILD_RO_ACTION=swiftcrash xcrun simctl launch --terminate-running-process "$UDID" ai.replayops.demo
```

## Network, crashes, hangs, performance

All of them ride the channels the browser SDK uses, so a mobile request shows up
in the replay's Network panel, a failure lands in the Error Inbox, and both
count toward the frustration score.

| | |
| --- | --- |
| Network | On by default. A `URLProtocol` sees requests made through `URLSession.shared` and sessions built from `.default`; for a custom configuration call `ReplayOps.instrument(config)`. **Method, URL, status and duration only**, never bodies or headers. Query values are masked (`?email=***`). |
| Crashes | On by default (`recordCrashes`). Uncaught `NSException`s **and fatal signals**: Swift runtime failures (force-unwrapping nil, an out-of-range index, `fatalError`) trap with SIGTRAP, memory errors arrive as SIGSEGV/SIGBUS. A C handler (`Sources/ReplayOpsCrash`) writes the report to disk with async-signal-safe calls only; the next launch symbolicates it and files it under the session that crashed, at the moment it happened. Handlers installed before ours (another crash reporter) still run. |
| App hangs | On by default (`recordHangs`, `appHangThresholdMs = 2000`). A watchdog thread notices the main thread not answering, samples its stack once, and reports the hang with its length when it recovers. |
| Performance | On by default (`recordPerformance`). Every 2 s: frames per second and memory footprint. As they change: slow-frame share, frozen-frame count (over 700 ms), and launch time (process start to first screen, skipped for prewarmed launches). |
| Logs | `ReplayOps.log("card declined", level: .error)` — the Console panel; errors also reach the Error Inbox. Memory warnings are logged by themselves. |

A request that never got a response is recorded as status 0 and counts as a
real failure — unlike the web, where a status-0 cross-origin beacon is normal.

Batches that could not be sent are kept on disk (at most 30, three days) and
sent on a later launch.

## Crash symbolication

Crash frames arrive with the Swift symbol already mangled into them:

    3  MyApp  0x1047  $s5MyApp14CartControllerC8checkoutyyF + 136

ReplayOps demangles that when you resolve the stack — **nothing to upload**:

    3  MyApp  0x1047  MyApp.CartController.checkout() + 136

Frames inside a closure say so (`closure #1 in …`), which is often the whole
answer, and system frames and unreadable symbols are left exactly as they were:
the frame number, binary and address still identify them.

### Release builds (stripped)

An App Store or TestFlight build is stripped of its symbol table, so the app
can name only exported functions: its own frames arrive as
`MyApp 0x… 0x104a00000 + 81234`. Upload the symbols from the build's dSYM and
ReplayOps names them again:

    scripts/replayops-symbols.sh build/MyApp.app.dSYM symbols/   # from this package

That writes one small `<uuid>.symbols` file per binary (function names and
addresses only, no source). Upload them on **Admin → Sourcemaps**; they are
recognised by name. A crash finds its file by the binary's UUID, listed in the
report's "Binary Images", so the release field is only a label and one upload
serves every crash of that build. For a build phase or CI step, set
`REPLAYOPS_API`, `REPLAYOPS_TOKEN`, `REPLAYOPS_ORG`, `REPLAYOPS_PROJECT` and
`REPLAYOPS_RELEASE` and the script uploads as it goes. With Xcode Cloud or
fastlane the dSYM is in the archive (`*.xcarchive/dSYMs/`).

## Not yet

**File and line numbers** in crash frames: the uploaded symbols name the
function, not the line. That needs the dSYM's DWARF line table on the server.

**Chat and remote control** are web-only: both need an input path back into the
app, which a screen-frame stream does not have. Live co-browsing itself works —
a mobile visitor appears in the operator's Live list next to the web ones and
streams frames while watched.
