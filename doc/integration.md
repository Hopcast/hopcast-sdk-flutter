# Integration guide — Android & iOS

This guide covers everything a host app must configure to use `hopcast_flutter`.
For the full API surface see [api.md](api.md); for platform-specific behaviour
see [platform_notes.md](platform_notes.md). French version:
[integration.fr.md](integration.fr.md).

**There is no transport to choose.** The native SDKs (0.6.0+, currently 0.7.2) run one automatic
mode: Bluetooth LE for discovery, wake-up, messages and small files, and a
silent switch to peer-to-peer Wi-Fi for large files between phones of the same
platform (iPhone: Network.framework / AWDL; Android: Wi-Fi Direct, Wi-Fi Aware
as fallback). iPhone ↔ Android uses Bluetooth only.

**The SDK imposes its requirements.** `build()` checks the items of §R below; if
one is missing it does **not** start the device-to-device engine and reports
every missing item ([`integrationError()`](api.md#integration-requirements-060),
or a `HopcastIntegrationException` thrown by `buildOrThrow()`). No silent
fallback.

---

## R. Requirements checked by `build()` (summary)

| Platform | Requirement | Reported as (`HopcastIntegrationRequirementKind`) |
|---|---|---|
| iOS | `NSBluetoothAlwaysUsageDescription` (non-empty) | `infoPlistKey` |
| iOS | `UIBackgroundModes` contains `bluetooth-central` **and** `bluetooth-peripheral` | `backgroundMode` |
| iOS | `NSLocalNetworkUsageDescription` (non-empty) | `infoPlistKey` |
| iOS | `NSBonjourServices` contains `_<serviceId>._tcp` | `bonjourService` |
| Android | device on API level 26+ | `minApiLevel` |
| Android | the SDK's merged manifest permissions (missing only if you removed them with `tools:node="remove"`) | `manifestPermission` |
| Android | a `<service>` with `android:foregroundServiceType="connectedDevice"` (e.g. the SDK's `HopcastService`), checked on API 29+ | `foregroundService` |

```dart
try {
  await HopcastFlutter.instance.buildOrThrow(deviceId: name, serviceId: 'myapp');
} on HopcastIntegrationException catch (e) {
  // A build / manifest problem, never a user choice: fail loudly in development.
  debugPrint('Hopcast integration incomplete: ${e.missing}');
}
// or: await build(...); final e = await HopcastFlutter.instance.integrationError();
```

While the error is set: `startSharing`, `enableOnlineMode` do nothing,
`trySendFiles` returns `refused(notReady)`, `connectedPeers()` is empty.
Provisioning keeps working. Fix `Info.plist` / `AndroidManifest.xml` and
relaunch. Android runtime permissions the **user** has not granted yet are not
an integration error: see `missingPermissions()` (§2.4).

---

## 0. Add the dependency

```yaml
# app/pubspec.yaml
dependencies:
  hopcast_flutter:
    git:
      url: https://github.com/Hopcast/hopcast-sdk-flutter
      ref: 0.7.2   # release tag
```

```bash
flutter pub get
```

The plugin **auto-registers** on both platforms (Flutter plugin loader) — no
manual wiring in `MainActivity` or `AppDelegate`.

---

## 1. Choose a `serviceId`

`serviceId` is the discovery namespace: **only devices built with the same
`serviceId` see each other**. Pick a short, app-specific, lowercase, ASCII value
(letters/digits, no spaces), e.g. `"myapp"`.

```dart
await HopcastFlutter.instance.build(deviceId: 'My-Phone', serviceId: 'myapp');
```

On **iOS** `_<serviceId>._tcp` must be listed in `NSBonjourServices` in
`Info.plist` (see §3); `build()` checks it (`bonjourService`). The value is
normalized (lowercase letters, digits and `-`, at most 15 characters): use a
value that already has that form.

If you omit `serviceId`, it defaults to `'hopcast'` (Android additionally falls
back to the host package name when the value is blank). **Always set it
explicitly** for a shipped app.

---

## 2. Android setup

### 2.1 Min SDK

The device-to-device engine needs **API level 26** (Android 8.0) on the device;
below, `build()` reports `minApiLevel` and the engine does not start. The
library itself still compiles with `minSdk 21`; set your app's `minSdk` to 26
to keep older devices out of the store. Large files over Wi-Fi Direct (no system
dialog) need API 29+; on API 26–28 `canUpgradeToWifi` is `false` and larger
files are refused with `tooLargeForBluetooth`.

```kotlin
// build.gradle.kts
defaultConfig {
    minSdk = maxOf(flutter.minSdkVersion, 26)
}
```

### 2.2 Core library desugaring

The SDK uses `java.time` / `java.nio` APIs and therefore requires **core library
desugaring** on the host app. In `android/app/build.gradle.kts`:

```kotlin
android {
    compileOptions {
        isCoreLibraryDesugaringEnabled = true
    }
}

dependencies {
    coreLibraryDesugaring("com.android.tools:desugar_jdk_libs:2.1.4")
}
```

<details>
<summary>Groovy equivalent</summary>

```groovy
android {
    compileOptions {
        coreLibraryDesugaringEnabled true
    }
}
dependencies {
    coreLibraryDesugaring 'com.android.tools:desugar_jdk_libs:2.1.4'
}
```
</details>

Without it the build fails with *"Dependency 'fr.hopcast:sdk-hopcast-android'
requires core library desugaring to be enabled"*.

### 2.3 Packaging exclusions

Some transitive jars of the SDK (Nearby / Netty) ship duplicate `META-INF`
entries that collide at package time. Add to the app `android { }` block:

```kotlin
// build.gradle.kts
packaging {
    resources {
        excludes += setOf(
            "META-INF/INDEX.LIST",
            "META-INF/io.netty.versions.properties",
            "META-INF/DEPENDENCIES",
            "META-INF/LICENSE", "META-INF/LICENSE.txt",
            "META-INF/NOTICE", "META-INF/NOTICE.txt",
        )
        pickFirsts += setOf("META-INF/native-image/**")
    }
}
```

<details>
<summary>Groovy equivalent (<code>build.gradle</code>)</summary>

```groovy
android {
    packaging {
        resources {
            excludes += [
                'META-INF/INDEX.LIST', 'META-INF/io.netty.versions.properties',
                'META-INF/DEPENDENCIES', 'META-INF/LICENSE', 'META-INF/LICENSE.txt',
                'META-INF/NOTICE', 'META-INF/NOTICE.txt',
            ]
            pickFirsts += ['META-INF/native-image/**']
        }
    }
}
```
</details>

### 2.4 Permissions

All Bluetooth / Wi-Fi / location / foreground-service permissions are **declared
by the bundled AAR** and merged into your app automatically — you do **not**
need to add `<uses-permission>` entries yourself. **Do not remove them** with
`tools:node="remove"`: `build()` reports a removed one as `manifestPermission`.

Runtime permissions must then be **granted by the user** before
`startSharing()`. They are not an integration error: the engine is built, but
Bluetooth and Wi-Fi stay silent until they are granted.

```dart
final missing = await HopcastFlutter.instance.missingPermissions(); // [] on iOS
if (missing.isNotEmpty) {
  final granted = await HopcastFlutter.instance.requestPermissions();
  if (!granted) {
    // Nearby sharing cannot start — inform the user.
  }
}
```

`getRequiredPermissions()` returns the full list for the current API level if
you want to drive your own consent UX:

| API level | Runtime permissions | User-facing group |
|---|---|---|
| 31+ (Android 12+) | `BLUETOOTH_SCAN`, `BLUETOOTH_CONNECT`, `BLUETOOTH_ADVERTISE` | "Nearby devices" |
| 33+ (Android 13+) | `NEARBY_WIFI_DEVICES` (Wi-Fi Direct / Aware), `POST_NOTIFICATIONS` | "Nearby devices", "Notifications" |
| 29–32 | `ACCESS_FINE_LOCATION` (+ `ACCESS_COARSE_LOCATION` on 31–32) | "Location" |
| 26–28 | `ACCESS_COARSE_LOCATION` | "Location" |

### 2.4b Foreground service `connectedDevice` (required)

The SDK needs a live process to keep Bluetooth links, scan and advertising in
the background and in Doze. **Declare a foreground service of type
`connectedDevice`** in `android/app/src/main/AndroidManifest.xml` — the SDK's
own `HopcastService`, or give your own foreground service that type. Without it
`build()` reports `foregroundService` and the engine does not start:

```xml
<application …>
    <service
        android:name="fr.hopcast.sdk.service.HopcastService"
        android:exported="false"
        android:foregroundServiceType="connectedDevice" />
</application>
```

The SDK merges `FOREGROUND_SERVICE` and `FOREGROUND_SERVICE_CONNECTED_DEVICE`.
Apps that target API 34+ declare the `connectedDevice` foreground service use in
the Play Console.

**Background.** By default the plugin stops advertising + discovery when the app
goes to the background. For Bluetooth links in the background pass
`keepSharingInBackground: true` to `build()` **and** start the service from a
**visible** activity after the Bluetooth permissions are granted (Android 14+
refuses `startForeground(connectedDevice)` otherwise). The plugin does not start
it for you: start `HopcastService` (or your own service) from your native code.

### 2.5 The native AAR (Maven)

Since 0.6.0 the SDK (`fr.hopcast:sdk-hopcast-android:0.7.2`, binary only, R8
hardened) is resolved from the **public static Maven repository**
`https://raw.githubusercontent.com/Hopcast/hopcast-sdk-android/main/maven`. The
plugin injects that repository (restricted to the `fr.hopcast` group) into
every Gradle project of your build: nothing to declare. If your
`settings.gradle(.kts)` uses `RepositoriesMode.FAIL_ON_PROJECT_REPOS`, add the
repository to `dependencyResolutionManagement` yourself.

The POM pulls the SDK's transitive dependencies from your `google()` /
`mavenCentral()` (Nearby, OkHttp, HiveMQ, `io.netty:netty-codec-http`…).

Testing a locally built native SDK only: `HOPCAST_MAVEN_LOCAL=1 flutter build apk`
(or the Gradle property `hopcastMavenLocal=true`) resolves `fr.hopcast:*` from
`~/.m2` first.

### 2.6 R8 / minified release builds

No rule to write. The AAR ships consumer rules that R8 applies to your app
automatically (full mode, AGP 8+ default): the SDK's public API and services,
the MQTT stack (HiveMQ / Netty / JCTools) and the `-dontwarn` entries for the
optional classes those libraries reference. Since SDK 0.5.2 the
device-to-device protocol uses no reflection, so a debug build and a release
build of your app exchange files normally (0.4.0 release builds could crash
with `ClassCastException … LinkedTreeMap` or `Can't find '[toLeakAwareBuffer]'`).
Don't `-keep` / `-dontshrink` the whole SDK in your own rules — not needed.

---

## 3. iOS setup

### 3.1 Deployment target

The plugin requires **iOS 15.0** (Xcode 27 no longer builds for older
targets). Ensure your Runner's iOS Deployment Target is ≥ 15.0 (Xcode → Runner
target → General), and in `ios/Podfile`:

```ruby
platform :ios, '15.0'
```

### 3.2 Info.plist entries (required)

Add these to `ios/Runner/Info.plist`. **All five are checked by `build()`**; if
one is missing the engine does not start (`integrationError()`):

```xml
<key>NSBluetoothAlwaysUsageDescription</key>
<string>Used to exchange messages and files with nearby phones, without a network.</string>
<key>NSLocalNetworkUsageDescription</key>
<string>Used to send large files to nearby iPhones.</string>
<key>NSBonjourServices</key>
<array>
    <string>_myapp._tcp</string>   <!-- _<serviceId>._tcp -->
</array>
<key>UIBackgroundModes</key>
<array>
    <string>bluetooth-central</string>
    <string>bluetooth-peripheral</string>
</array>
```

| Entry | Why | Missing → |
|---|---|---|
| `NSBluetoothAlwaysUsageDescription` | Bluetooth LE: discovery, wake-up, messages, small files, iPhone ↔ Android | `infoPlistKey` |
| `UIBackgroundModes` `bluetooth-central` + `bluetooth-peripheral` | links in the background and screen locked, relaunch after the system terminated the app (state restoration) | `backgroundMode` |
| `NSLocalNetworkUsageDescription` | peer-to-peer Wi-Fi (Network.framework / AWDL) for large files between iPhones | `infoPlistKey` |
| `NSBonjourServices` `_<serviceId>._tcp` | same | `bonjourService` |

Background modes are `Info.plist` keys: no entitlement is needed, a wildcard
provisioning profile is enough. `_<serviceId>._udp` is only needed by the
deprecated MultipeerConnectivity migration transports (§7).

There is no explicit API to request the Bluetooth / "Local Network" permissions
on iOS: the system prompts on first use (the first `startSharing()`). A user who
refuses Bluetooth is a runtime state, not an integration error: the SDK keeps
running and finds no peer. `requestPermissions()` returns `true` best-effort and
`missingPermissions()` is always empty.

**Background relaunch.** iOS may relaunch a terminated app in the background for
a Bluetooth event; the SDK must then be built during launch. The plugin does it
by itself from the configuration of the last successful `build()` (see
[lifecycle.md](lifecycle.md#ios-early-build-on-launch)). Nothing to add to your
`AppDelegate`.

### 3.3 The XCFramework (HopcastKit)

The SDK is the public binary `HopcastKit.xcframework` 0.7.2 (device + simulator
slices, library evolution, iOS 14+), vendored by the plugin's podspec from
`ios/Frameworks/` — nothing to declare. In the published package it is already
in place. (Plugin ≤ 0.4.x vendored a privately built `HopcastSDKKit`; the
module name changed, the Dart API did not.)

> **Testing transfers requires two real devices.** The simulator builds and links
> fine, but iOS peer discovery/transfer only works on hardware.

---

## 4. Wire it up (Dart)

```dart
final hopcast = HopcastFlutter.instance;

// build (checks the integration) → permissions → provision (once, online) → start.
try {
  await hopcast.buildOrThrow(deviceId: myUniqueName, serviceId: 'myapp');
} on HopcastIntegrationException catch (e) {
  debugPrint('$e'); // names every missing Info.plist / manifest entry
  return;
}
if ((await hopcast.missingPermissions()).isNotEmpty) {
  await hopcast.requestPermissions();
}
if (!await hopcast.isProvisioned()) {
  await hopcast.provision(sdkKey: 'pk_live_…', userId: user.id);
}
await hopcast.startSharing();

// Neighbours with capabilities (full snapshot on every change).
final sub = hopcast.peers.listen((peers) { /* update UI with peer.label */ });

// Transfer events (invitations, progress, completion).
final evs = hopcast.transferEvents.listen((e) async {
  switch (e.type) {
    case HopcastTransferType.invitation:
      await hopcast.acceptTransfer(e.transferId!); // your policy decides
      break;
    case HopcastTransferType.fileCompleted:
      // e.localPath = absolute path of the received file
      break;
    default:
      break;
  }
});

// …on teardown:
await sub.cancel();
await evs.cancel();
await hopcast.release();
```

See [snippets.md](snippets.md) for focused discovery / send / receive examples,
and the runnable [`example/`](../example/) app for the whole flow with a UI.

---

## 5. Provisioning & exchange reporting

Since 0.3.0 the SDK requires a **provisioned device identity**:

- `provision(sdkKey: 'pk_live_YOUR_KEY', userId: …)` performs a one-time enrollment
  against the Hopcast backend. Call it **after** `build()`, while the device is
  online — typically right after your app's first login. Your `sdkKey` is
  provided by Hopcast; `userId` is your own user identifier.
- The identity is persisted in the platform secure store, survives restarts,
  and stays valid **offline indefinitely**. Guard with `isProvisioned()` to
  skip the call on later launches.
- **Until provisioned, the SDK is inert**: `startSharing`, `trySendFiles` (→ `notReady`),
  `acceptTransfer`… silently do nothing. Sharing starts automatically once
  `provision` succeeds if it had been requested.
- Exchange reporting is automatic: transfers are recorded on-device and
  uploaded when connectivity is available. No integration work. These two
  flows (enrollment + reports) are the SDK's only network touchpoints — the
  D2D data path itself never touches a server.

- `provision` is **idempotent**: while an identity exists it succeeds without
  any network call. Failures throw a `HopcastIdentityException`
  (`error == server` with `statusCode`, `transport`, `invalidResponse`…).

---

## 6. Online mode (optional)

By default (`HopcastMode.offlineOnly`) nothing changes. To let the Hopcast
backend orchestrate D2D transfers, build in `onlineOnly` or `hybrid`:

```dart
await hopcast.buildOrThrow(
  deviceId: 'My-Phone',
  serviceId: 'myapp',
  mode: HopcastMode.hybrid,
  onlineConfig: const HopcastOnlineConfig(), // isSecondaryFcm: true by default
);
if (!await hopcast.isProvisioned()) {
  await hopcast.provision(sdkKey: 'pk_live_YOUR_KEY', userId: user.id);
}
hopcast.onlineEvents.listen(onOnlineEvent);
hopcast.transferHandoffs.listen(onHandoff);
await hopcast.enableOnlineMode();

// After a download performed by your app:
await hopcast.reportDownloadedFile(
    infraType: HopcastInfraType.cellular, contentIds: ['content-42']);
// Ask the backend to deliver a content from a nearby device:
final needId = await hopcast.declareNeed(contentId: 'content-43', ttlSeconds: 3600);
```

- The cloud session authenticates with the provisioned identity — no extra
  credential. `deviceUuid()` returns the backend `device_id`, which is also the
  name advertised to peers in online / hybrid mode; the `deviceId` given to
  `build()` travels next to it as `HopcastPeerInfo.alias`. Show `peer.label`
  (`alias ?? displayName`).
- `hybrid`: `startSharing`/`stopSharing` drive the offline (user-initiated)
  subsystem, `enableOnlineMode`/`disableOnlineMode` the cloud one; both can be
  on at the same time. `onlineOnly`: only the cloud flow.
- Don't call `declareNeed` while one of your own sends is still running
  (wait for its `bulkFinished`): the orchestrated delivery would compete with
  it for the device's single D2D link. The Android SDK 0.5.2 serializes these
  cases natively, but the plugin does not expose its transfer-state API (not
  available on iOS), so track your sends through `transferEvents`.

### 6.1 Push (FCM)

The backend wakes sleeping devices with an FCM data push. In Flutter the app
normally owns FCM through `firebase_messaging`, so keep
`isSecondaryFcm: true` (default) and forward:

```dart
FirebaseMessaging.onMessage.listen((m) => hopcast.handleFcmMessage(m.data));
FirebaseMessaging.instance.onTokenRefresh.listen(hopcast.handleFcmToken);
final token = await FirebaseMessaging.instance.getToken();
if (token != null) await hopcast.handleFcmToken(token);
```

Forwarding every message is safe — the SDK ignores what is not its own.
Without push, the cloud session still works whenever the app is alive.

**Android:** the native SDK declares `firebase-messaging` as `compileOnly`;
apps using push already ship it via `firebase_messaging`. Without it the SDK
degrades to "no push".

---

## 7. Migration

### From plugin 0.4.x

1. Bump the dependency to `ref: 0.7.2`. The 0.4.x Dart API still compiles.
2. **Add the requirements of §R**: the five iOS `Info.plist` entries (0.4.x only
   needed the local network ones) and, on Android, the `connectedDevice`
   foreground service (§2.4b); raise the app `minSdk` to 26. Without them the
   engine does not start (`integrationError()`).
3. **0.6.0 phones do not see 0.4.x phones**: 0.4.x used MultipeerConnectivity
   (iOS) and Nearby Connections (Android); 0.6.0 uses Bluetooth LE + Wi-Fi.
   During a mixed-version rollout only, the deprecated escape hatch
   `build(offlineTransport: …)` keeps talking to 0.4.x phones:
   - iOS: `HopcastOfflineTransport.iosNetworkAndMultipeer` (Network.framework
     first, MultipeerConnectivity fallback) or `iosMultipeer`; add
     `_<serviceId>._udp` to `NSBonjourServices`.
   - Android: `HopcastOfflineTransport.androidNearby`.
   These values give up Bluetooth (no background, no iPhone ↔ Android, no
   `peers` capabilities). The integration requirements are still checked.
   **Remove the option once every phone runs 0.6.0.**
4. Prefer `trySendFiles` to `sendFiles` (typed refusals); read
   `peerInfo()` / `peers` (`maxFileBytes`, `canUpgradeToWifi`) before sending
   media.
5. A rejected invitation now ends, for that recipient, in `stateChanged(failed)`
   + `transferFailed(invitationRejected)` (0.4.x: cancelled); a recipient
   leaving mid-send always gets `failed` + `peerDisconnected`. Update UI code
   that treated "cancelled" as "rejected" (`HopcastTransferEvent.wasRejected`
   covers both).
6. `switch` statements over `HopcastTransferErrorReason` gain
   `tooLargeForBluetooth` (and `connectionTimeout`).
