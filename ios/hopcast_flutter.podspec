#
# Podspec for the Hopcast Flutter plugin (iOS).
# The proprietary core is consumed ONLY as the public hardened binary XCFramework
# HopcastKit (Frameworks/HopcastKit.xcframework) — the same artifact the iOS SDK
# publishes for SPM (github.com/Hopcast/hopcast-sdk-ios, release asset
# HopcastKit.xcframework.zip). No SDK .swift source is bundled here.
#
# Flutter installs plugins as local (:path) pods, so the xcframework must be
# present in ios/Frameworks/ before `pod install`. It is NOT committed in the
# source repository; put it in place with:
#   tool/fetch_ios_sdk.sh --local <path/to/HopcastKit.xcframework>   # release candidate
#   tool/fetch_ios_sdk.sh                                           # public release (URL + SHA-256 pinned in tool/native_sdks.env)
# The public distribution (tool/release_public_flutter.sh) ships it vendored.
#
Pod::Spec.new do |s|
  s.name             = 'hopcast_flutter'
  s.version          = '0.6.0'
  s.summary          = 'Hopcast device-to-device (D2D) file sharing for Flutter (iOS).'
  s.description      = <<-DESC
Flutter/iOS bridge to the Hopcast SDK (device-to-device file sharing: offline, online and hybrid modes).
The SDK is vendored as a hardened binary XCFramework; only the Swift glue (channels) is visible.
                       DESC
  s.homepage         = 'https://github.com/Hopcast/hopcast-sdk-flutter'
  s.license          = { :type => 'Proprietary', :text => 'Proprietary — Hopcast' }
  s.author           = { 'Hopcast' => 'contact@hopcast.io' }
  s.source           = { :path => '.' }

  # Swift glue (plugin + bridge). No SDK source here.
  s.source_files     = 'Classes/**/*'

  # The hardened SDK, as a binary (device + simulator), module "HopcastKit" (public type
  # `enum HopcastSDK`). Dynamic framework: it links CoreBluetooth, NetworkExtension,
  # MultipeerConnectivity… itself.
  s.vendored_frameworks = 'Frameworks/HopcastKit.xcframework'

  s.dependency 'Flutter'
  s.platform = :ios, '15.0'
  s.swift_version = '5.0'

  # Required for a Swift module + embedded dynamic framework.
  s.pod_target_xcconfig = {
    'DEFINES_MODULE' => 'YES',
    'EXCLUDED_ARCHS[sdk=iphonesimulator*]' => 'i386'
  }
end
