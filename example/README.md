# hopcast_flutter — example app

A runnable demo of the `hopcast_flutter` package. It shows the full generic flow
with a UI:

- **Bootstrap** — request permissions, `build(deviceId:, serviceId:,
  offlineTransport: bluetoothAndWifi)`, `startSharing()`; the transport in use
  is shown on the status card.
- **Live peers** — a list that updates as devices appear/disappear, with
  multi-select, platform icon, links and the per-peer file cap (`peers`).
- **Send** — generate demo files (~256 KB each) and `trySendFiles()` to the
  selected peers, with a progress bar (`transferProgress` / `fileProgress`), a
  **Cancel** button (`cancelTransfer`) and a delivery summary built from the
  per-recipient `stateChanged` events and typed `errorReason`s. A refusal is
  shown as such; on `tooLargeForBluetooth` the demo offers **Shrink & resend**
  (regenerates the payload under the peer's cap — the app's decision, not the
  SDK's).
- **Message** — the small button sends a text with `sendBytes()`; incoming
  `appBytes` and `pendingPayloads` notices are shown on the status card.
- **Receive** — an incoming `invitation` dialog (Accept / Decline / Always /
  Block → `acceptTransfer` / `rejectTransfer`), receive progress, and a list of
  received files (their `localPath`).
- **Trust policy** — a minimal allow/block list plus an "accept everyone / ask
  each time" mode (behind the settings icon).

There is **no domain logic** here — everything is expressed in terms of generic
"files".

## Run it

You need **two devices**. With the demo's default transport
(`--dart-define=HOPCAST_TRANSPORT=bluetoothAndWifi`) an iPhone and an Android
phone see each other over Bluetooth (files ≤ 256 KiB across platforms). Use
`HOPCAST_TRANSPORT=native` to keep the native defaults (Android: Nearby).

Release candidate: before the first build, put the iOS binary in place and
resolve the Android AAR from `~/.m2`:

```bash
../tool/fetch_ios_sdk.sh --local <path/to/HopcastKit.xcframework>   # iOS
HOPCAST_MAVEN_LOCAL=1 flutter build apk --debug                      # Android
```

```bash
cd example
flutter pub get
flutter run          # on each device
```

- **Android**: real devices or emulators with Bluetooth/Wi-Fi. Grant the runtime
  permissions when prompted.
- **iOS**: **real devices only** for transfers (peer discovery does not work on
  the simulator). Accept the "Local Network" prompt on first launch.

Give the devices a few seconds to find each other, select a peer, and tap
**Send**.

## Where to look

| File | What it shows |
|---|---|
| `lib/main.dart` | `HopcastController`: build/permissions/share, streams, send, and the incoming-invitation trust policy |
| `lib/src/home_page.dart` | UI: neighbours list, multi-select send, received files, settings |
| `lib/src/incoming_dialog.dart` | the Accept/Decline/Always/Block dialog |
| `lib/src/trust.dart` | generic allow/block + accept-mode policy |
| `lib/src/friendly_name.dart` | stable per-install device name |
| `android/app/build.gradle.kts` | minSdk 21, core library desugaring, packaging excludes |
| `ios/Runner/Info.plist` | `NSLocalNetworkUsageDescription`, `NSBonjourServices`, `NSBluetoothAlwaysUsageDescription`, `UIBackgroundModes` (Bluetooth) |
| `ios/Podfile` | `platform :ios, '15.0'`, pods raised to iOS 15 (Xcode 27) |

The demo's `serviceId` is `hopcastdemo` (see `kDemoServiceId` in `main.dart`),
which matches the `NSBonjourServices` entries in `ios/Runner/Info.plist`.

## Online mode demo

Build with a real SDK key and an online mode to see the cloud session status
and the last orchestrated transfer handoff on the home screen:

```sh
flutter run --dart-define=HOPCAST_SDK_KEY=pk_live_YOUR_KEY --dart-define=HOPCAST_MODE=hybrid
```

`HOPCAST_MODE` accepts `offlineOnly` (default), `onlineOnly` or `hybrid`.
