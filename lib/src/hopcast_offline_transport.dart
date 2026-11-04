/// The device-to-device links the native SDK runs on — **diagnostics, and a
/// deprecated migration escape hatch only. Apps do not choose a transport.**
///
/// Since 0.6.0 the native SDKs run **one automatic mode**: Bluetooth LE
/// for discovery, wake-up, messages and small files, and a silent switch to
/// peer-to-peer Wi-Fi for large files between phones of the same platform
/// (iPhone: Network.framework / AWDL; Android: Wi-Fi Direct, Wi-Fi Aware as
/// fallback). iPhone ↔ Android uses Bluetooth only. [HopcastFlutter.offlineTransport]
/// then reads [bluetoothAndWifi].
///
/// Passing a value to [HopcastFlutter.build] (`offlineTransport:`) is
/// **deprecated**: it exists only for a mixed-version rollout, to keep
/// talking to phones still on plugin 0.4.x / native 0.4.1 (iOS) or 0.5.2
/// (Android). See `doc/integration.md` § Migration.
///
/// | Dart | iOS (`HopcastKit`) | Android (`sdk-hopcast-android`) | Use |
/// |---|---|---|---|
/// | [bluetoothAndWifi] | `.networkAndBluetooth` | `BLE_WIFI_DIRECT` | the automatic mode (default) |
/// | [androidNearby] | default kept | `NEARBY` | migration: reach 0.5.2 Android phones |
/// | [iosNetworkAndMultipeer] | `.both` | default kept | migration: reach 0.4.1 iPhones |
/// | [iosMultipeer] | `.multipeer` | default kept | migration: reach 0.4.1 iPhones |
/// | [bluetooth], [androidBleWifiAware], [iosNetwork] | `.bluetooth` / default / `.network` | `BLE` / `BLE_WIFI_AWARE` / default | lab and tests only |
///
/// The migration values give up Bluetooth: no background operation, no
/// iPhone ↔ Android.
enum HopcastOfflineTransport {
  /// **The automatic mode** (default on both platforms): Bluetooth LE for
  /// discovery, wake-up, messages and small files, plus peer-to-peer Wi-Fi
  /// for large files between phones of the same platform. Reaches the other
  /// platform over Bluetooth (files up to the Bluetooth cap).
  bluetoothAndWifi('bluetoothAndWifi'),

  /// Lab / tests only: Bluetooth LE without Wi-Fi.
  bluetooth('bluetooth'),

  /// Android, lab only: like [bluetoothAndWifi] with Wi-Fi Aware preferred.
  androidBleWifiAware('androidBleWifiAware'),

  /// Android, **migration escape hatch**: Google Nearby Connections, to keep
  /// talking to Android phones on plugin 0.4.x (native 0.5.2) during a mixed
  /// rollout. Android ↔ Android only, no Bluetooth wake, no iPhone.
  androidNearby('androidNearby'),

  /// iOS, lab only: Network.framework (AWDL, TLS-PSK), no Bluetooth.
  iosNetwork('iosNetwork'),

  /// iOS, **migration escape hatch**: MultipeerConnectivity, to keep talking
  /// to iPhones on plugin 0.4.x (native 0.4.1) during a mixed rollout.
  iosMultipeer('iosMultipeer'),

  /// iOS, **migration escape hatch**: Network.framework first,
  /// MultipeerConnectivity fallback (~10 s). Reaches 0.4.1 iPhones.
  iosNetworkAndMultipeer('iosNetworkAndMultipeer');

  const HopcastOfflineTransport(this.wire);

  /// Value sent over the platform channel.
  final String wire;

  /// Whether this is the automatic mode (the default since 0.6.0).
  bool get isAutomatic => this == bluetoothAndWifi;

  /// Whether this transport can reach a phone of the other platform.
  bool get reachesOtherPlatform =>
      this == bluetoothAndWifi ||
      this == bluetooth ||
      this == androidBleWifiAware;

  /// Whether this transport uses Bluetooth LE (Bluetooth file cap applies,
  /// peer capabilities are reported by [HopcastFlutter.peerInfo]).
  bool get usesBluetooth => reachesOtherPlatform;

  /// Parses a wire value; `null` for an unknown or missing value.
  static HopcastOfflineTransport? parse(String? raw) {
    for (final t in values) {
      if (t.wire == raw) return t;
    }
    return null;
  }
}
