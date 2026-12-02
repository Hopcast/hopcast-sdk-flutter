# Troubleshooting

French version: [troubleshooting.fr.md](troubleshooting.fr.md).

## Nothing works: `integrationError()` / `HopcastIntegrationException`

Since 0.6.0 the SDK refuses to start its engine when the app misses an
integration requirement, and names each one (`e.missing`):

| Missing item | Fix |
|---|---|
| `Info.plist: NSBluetoothAlwaysUsageDescription` / `NSLocalNetworkUsageDescription` | add the key with a non-empty text |
| `Info.plist: UIBackgroundModes must contain bluetooth-central` / `bluetooth-peripheral` | add both background modes (no entitlement needed) |
| `Info.plist: NSBonjourServices must contain _<serviceId>._tcp` | add `_<serviceId>._tcp` with the exact `serviceId` passed to `build()` |
| `AndroidManifest: a <service> with android:foregroundServiceType="connectedDevice"` | declare `fr.hopcast.sdk.service.HopcastService` (or type your own foreground service) — [integration.md §2.4b](integration.md#24b-foreground-service-connecteddevice-required) |
| `AndroidManifest: permission android.permission.…` | remove the `tools:node="remove"` that strips it |
| `Android API level 26 (device runs …)` | the device is too old for the device-to-device engine; set `minSdk 26` to keep it out of the store |

Then rebuild and relaunch (the check runs at `build()`). Symptoms while the
error is set: `startSharing()` does nothing, `trySendFiles` returns
`refused(notReady)`, no neighbours. Use `buildOrThrow()` in development so the
problem cannot go unnoticed.

## No devices are discovered

- **Device not provisioned.** Since 0.3.0 the SDK is **inert** until
  `provision()` has succeeded once on the device: `startSharing()` silently
  no-ops (a warning shows in the native logs). Check `isProvisioned()` and call
  `provision(sdkKey: …, userId: …)` while online.
- **Integration error.** See above: check `integrationError()`.
- **Different `serviceId`.** Both devices must build with the **same** `serviceId`.
- **Mixed versions.** A 0.6.0 phone sees neither a plugin 0.4.x phone nor a
  0.6.0 phone built with a deprecated migration transport. Check
  `offlineTransport()` on both sides: `bluetoothAndWifi` everywhere. During a mixed
  rollout see [integration.md §7](integration.md#7-migration).
- **`startSharing()` not called** (or the Android app is backgrounded without
  `keepSharingInBackground`).
- **Permissions not granted** (Android). `missingPermissions()` must be empty:
  without the Bluetooth ("Nearby devices") / location permissions there is no
  discovery.
- **iOS Bluetooth prompt refused.** A runtime state, not an integration error:
  the SDK runs and finds nobody. Re-enable it in iOS Settings → your app →
  Bluetooth (and Local Network for large files).
- **Radios off.** Turn Bluetooth on (both).
- Give it a few seconds — calling `startSharing()` again (e.g. reopening the
  sharing screen) is safe and refreshes discovery.

## Permissions keep being denied (Android)

- The user may have selected "Don't ask again". Send them to app settings.
- On Android 12+, location must be enabled system-wide for BLE scanning to yield
  results in some OEM builds.
- Verify `missingPermissions()` / `getRequiredPermissions()` against what your
  consent UI actually requests.

## Build fails: "requires core library desugaring"

Enable core library desugaring in the host app — see
[integration.md §2.2](integration.md#22-core-library-desugaring).

## Build fails: duplicate `META-INF` / packaging errors (Android)

Add the packaging `excludes` / `pickFirsts` block — see
[integration.md §2.3](integration.md#23-packaging-exclusions).

## Build fails: could not resolve `fr.hopcast:sdk-hopcast-android`

Since 0.6.0 the SDK comes from the public Maven repository
`https://raw.githubusercontent.com/Hopcast/hopcast-sdk-android/main/maven`,
injected into all projects by the plugin's `build.gradle` (0.4.x bundled it in
`android/repo/`). Check network access to `raw.githubusercontent.com`. If
resolution still fails, ensure your app's `settings.gradle` does **not** force
`RepositoriesMode.FAIL_ON_PROJECT_REPOS` (Flutter's default template does not),
or declare the repository in `dependencyResolutionManagement` yourself.
Testing a locally built native SDK: build with `HOPCAST_MAVEN_LOCAL=1` after
`publishToMavenLocal` in the Android SDK repo.

## iOS: "requires a higher minimum iOS deployment version"

Set `platform :ios, '15.0'` in `ios/Podfile` (and bump the Runner deployment
target to ≥ 15.0), then `pod install` — see
[integration.md §3.1](integration.md#31-deployment-target).

## Large files are slow, wait, or fail

- **Above the Bluetooth cap, same platform.** The send waits for Wi-Fi
  (`outgoingPendingPayloads` on the sender, `pendingPayloads` on the receiver).
  An iPhone receiver in the background fetches it in a ~25 s window or when it
  returns to the foreground; after 10 min: `connectionTimeout`.
- **`transferFailed(tooLargeForBluetooth)` after the start.** The recipient
  could not bring Wi-Fi up (Wi-Fi off on Android, Wi-Fi lost). Ask the user to
  turn Wi-Fi on, or shrink the file under the cap.
- **Files under the cap are slow.** That is Bluetooth: 256 KiB take 7–20 s.
  Lower the payload, or keep large media for same-platform peers.
- **Android: mobile hotspot on.** Wi-Fi Direct may be unavailable while the
  Wi-Fi hotspot is on.
- **Android 13+ without `NEARBY_WIFI_DEVICES`.** Wi-Fi Direct / Aware cannot
  come up: check `missingPermissions()`.

## Android release build: transfers never complete / crash in R8 builds

`ClassCastException … LinkedTreeMap`, `Can't find '[toLeakAwareBuffer]'`, or
transfers that never finish in a minified build: plugin ≤ 0.4.0 (SDK 0.5.1)
was not robust to the app's R8 pass. Upgrade to 0.4.1 (SDK 0.5.2) and remove
any Hopcast-specific rule you added as a workaround — none is needed.

## Receiver never gets the file

- The invitation was never accepted. With the MANUAL policy nothing is received
  until `acceptTransfer`. Check your invitation handler runs (listen to
  `transferEvents` before sharing).
- The payload waits for Wi-Fi (`pendingPayloads`): the invitation arrives once
  the Wi-Fi channel opens. On iOS, a notice received while Dart did not listen
  (background relaunch) is replayed to the first listener.
- Look for a `bulkFinished` outcome with `status: FAILED` and inspect its `reason`.

## Nothing sent — `trySendFiles` refused

The refusal reason tells why; nothing was created and no event follows:

- `notReady` — not built / not provisioned / released.
- `sourceUnreadable` — no readable file at the given paths.
- `notReady` also while `integrationError()` is set.
- `noConnectedRecipient` — no recipient connected **or known** (re-resolve
  `endpointId`s from the latest `peers` snapshot). Since 0.7.2 a recipient that
  is discovered but not linked yet no longer causes it: the SDK connects to it
  itself (see below).
- `tooLargeForBluetooth` — a recipient is reachable over Bluetooth only, no
  Wi-Fi can come up with it (`canUpgradeToWifi == false`: iPhone ↔ Android,
  Wi-Fi off, Android API < 29) and the total size exceeds
  `peerInfo().maxFileBytes`. Shrink the payload under the cap (padding
  included) or send to the other recipients only.

## Send started, then a recipient fails with `connectionTimeout`

Since 0.7.2 (native 0.7.2, both platforms) `trySendFiles` connects by itself to
a recipient that is discovered but not linked yet and waits for the link at
most 25 s. A recipient still not linked then gets `transferFailed` with
`HopcastTransferErrorReason.connectionTimeout` and `stateChanged(failed)`; the
other recipients are served. Typical causes: the peer went out of range or was
suspended, Bluetooth off on its side. Show the failure and offer a retry. A
mixed send (connected + not-yet-linked recipients) can delay the connected ones
by up to 25 s: send in separate calls if that matters, or warm the link up with
`inviteNeighbors` beforehand. Do not read `isStarted` as "the peer is
connected": the transfer may still be waiting for the link.

## Nothing sent — `sendFiles` returned `null` (deprecated API)

`null` means the inputs were invalid (no **readable, non-empty** file, no
recipient) or the SDK is not ready. Verify the paths exist and `endpointIds` is
non-empty and freshly resolved. Too large for Bluetooth is not `null`: an
id is returned, then `transferFailed(tooLargeForBluetooth)` per
recipient.

## Online mode: never `cloudReady`

- Plugin 0.4.0 on Android: the bundled SDK 0.5.1 missed
  `io.netty:netty-codec-http` (the WebSocket transport). Fixed in 0.4.1 — drop
  any manual `netty-codec-http` dependency you added as a workaround.
- Built with `HopcastMode.offlineOnly` (default)? Online calls are no-ops —
  pass `mode: HopcastMode.hybrid` / `onlineOnly` to `build()` (the first
  `build()` of the process wins; `release()` first to change it).
- Not provisioned yet? `enableOnlineMode()` is replayed after a successful
  `provision()`, but nothing happens before.
- Check `deviceUuid()` is not `"unknown"`, and that the device can reach the
  broker (`wss://mqtt.hopcast.io/mqtt` unless overridden).

## `provision` throws `HopcastIdentityException`

- `error == server` → inspect `statusCode` (401/403: wrong `sdkKey`).
- `error == transport` → no connectivity; retry once online.
- `error == notBuilt` → call `build()` first.
- `error == sdkDisabled` (0.7.2) → the SDK key this build embeds was revoked
  (kill switch): no network call is made. Only a build shipping a **new** key
  brings the SDK back.

## Everything silently does nothing after working before (kill switch)

Since 0.7.2: if the tenant revoked its SDK key, the native SDK shut down for
good (no cloud session, no device-to-device, no reporting; every call is a
silent no-op). `isDisabled()` returns `true` and `sdkDisabled` emitted
`sdkKeyRevoked` once. The SDK meets the revocation on a token refresh (on a
`401`, and at SDK start / when connectivity returns if the stored JWT has
expired), so a revoked phone that touches the network is shut down within about
24 h, offline engine included. Ship a build with a new SDK key.
