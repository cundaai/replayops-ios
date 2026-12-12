#!/usr/bin/env bash
# Builds ReplayOps.xcframework (device + simulator) from the Swift package, for
# apps that want a binary instead of source (or for a remote SPM binaryTarget).
# Needs Xcode 15+ (xcodebuild); the Command Line Tools alone cannot build iOS.
#
#   mobile/ios/scripts/build-xcframework.sh          # → mobile/ios/build/ReplayOps.xcframework(.zip)
set -euo pipefail
cd "$(dirname "$0")/.."
command -v xcodebuild >/dev/null && xcodebuild -version >/dev/null 2>&1 || {
  echo "xcodebuild not available: install Xcode and run sudo xcode-select -s /Applications/Xcode.app" >&2; exit 1; }

out=build
rm -rf "$out" && mkdir -p "$out"
export REPLAYOPS_DYNAMIC=1   # Package.swift: build the product as a dynamic framework

args=()
for name in ios sim; do
  dest=$( [ "$name" = ios ] && echo "generic/platform=iOS" || echo "generic/platform=iOS Simulator" )
  sdk=$( [ "$name" = ios ] && echo iphoneos || echo iphonesimulator )
  xcodebuild archive -scheme ReplayOps -destination "$dest" \
    -archivePath "$out/$name.xcarchive" -derivedDataPath "$out/dd-$name" \
    SKIP_INSTALL=NO BUILD_LIBRARY_FOR_DISTRIBUTION=YES \
    OTHER_SWIFT_FLAGS='$(inherited) -Xfrontend -alias-module-names-in-module-interface' -quiet

  fw=$(find "$out/$name.xcarchive" -name 'ReplayOps.framework' -type d | head -1)
  [ -n "$fw" ] || { echo "no ReplayOps.framework in $name archive" >&2; exit 1; }
  # SwiftPM leaves the module interface and the resource bundle beside the
  # framework, not in it; a framework a client can import needs both inside.
  products="$out/dd-$name/Build/Intermediates.noindex/ArchiveIntermediates/ReplayOps/BuildProductsPath/Release-$sdk"
  mkdir -p "$fw/Modules"
  cp -R "$products/ReplayOps.swiftmodule" "$fw/Modules/"
  rm -f "$fw/Modules/ReplayOps.swiftmodule/"*.swiftmodule  # interfaces only: they survive compiler updates
  # In an archive build the bundle there is a symlink into UninstalledProducts;
  # copy what it points to (-L), or the framework ships a dangling link that
  # fails code signing in every app that embeds it.
  [ -d "$products/ReplayOps_ReplayOps.bundle" ] && cp -RL "$products/ReplayOps_ReplayOps.bundle" "$fw/"
  # Apple reads a binary SDK's privacy manifest from the framework itself.
  cp Sources/ReplayOps/PrivacyInfo.xcprivacy "$fw/"
  args+=(-framework "$fw")
done

# The module and its main type share a name (ReplayOps.ReplayOps); without the
# alias flag above the generated .swiftinterface does not compile (a long-standing
# Swift issue, fixed by that flag since Swift 5.10).
xcodebuild -create-xcframework "${args[@]}" -output "$out/ReplayOps.xcframework"
(cd "$out" && zip -qry ReplayOps.xcframework.zip ReplayOps.xcframework)
swift package compute-checksum "$out/ReplayOps.xcframework.zip" > "$out/ReplayOps.xcframework.zip.checksum"
echo "built $out/ReplayOps.xcframework.zip (checksum $(cat "$out/ReplayOps.xcframework.zip.checksum"))"
