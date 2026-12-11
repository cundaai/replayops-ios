# CocoaPods spec for the ReplayOps iOS SDK. Publishing it (pod trunk push) is a
# release step, see mobile/RELEASING.md; until then an app can point at it
# directly: pod 'ReplayOps', :podspec => '<url of this file at a tag>'.
Pod::Spec.new do |s|
  s.name             = 'ReplayOps'
  s.version          = '0.2.0'
  s.summary          = 'Session replay, crash, hang and performance capture for iOS apps.'
  s.description      = 'Records masked screen frames, touches, screens, network calls, crashes ' \
                       '(exceptions and fatal signals), app hangs and performance for ReplayOps.'
  s.homepage         = 'https://replayops.ai'
  s.license          = { :type => 'MIT' }
  s.author           = 'ReplayOps'
  s.source           = { :git => 'https://github.com/cundaai/replayops-ios.git', :tag => s.version.to_s }

  s.ios.deployment_target = '14.0'
  s.swift_versions   = ['5.9']

  # One module: the C signal handler and the Swift SDK. Swift reaches the C
  # functions through the pod's umbrella header (the Swift package keeps them in
  # a separate ReplayOpsCrash target instead).
  s.source_files         = 'Sources/ReplayOps/**/*.swift', 'Sources/ReplayOpsCrash/**/*.{c,h}'
  s.public_header_files  = 'Sources/ReplayOpsCrash/include/*.h'
  s.resource_bundles     = { 'ReplayOps_Privacy' => ['Sources/ReplayOps/PrivacyInfo.xcprivacy'] }
  s.frameworks           = 'UIKit', 'QuartzCore'
end
