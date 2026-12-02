# Changelog

All notable changes to `hopcast_flutter` are documented here.

## 0.7.2 — 2026-12-03

Wraps the native SDKs **0.7.2** (iOS `HopcastKit`, was 0.6.0 — Android
`fr.hopcast:sdk-hopcast-android`, was 0.6.0). Release notes (EN / FR):
[doc/RELEASE_NOTES-0.7.2.md](doc/RELEASE_NOTES-0.7.2.md) ·
[doc/RELEASE_NOTES-0.7.2.fr.md](doc/RELEASE_NOTES-0.7.2.fr.md). No Dart API
removed or changed; no new `Info.plist` / manifest entry; wire protocol
unchanged (0.7.2 phones exchange with 0.6.0 phones).

### Changed

- **Sending to a discovered, not yet connected neighbour works on both
  platforms.** Native 0.7.2 `trySendFiles` / `sendFiles` connect by themselves
  to discovered-not-linked recipients: the send is `started`, waits for the
  link (≤ 25 s, all recipients of the call together), and a recipient still not
  linked fails alone with `transferFailed(connectionTimeout)` + `failed`.
  `noConnectedRecipient` is now returned only when no recipient is connected or
  known. `tooLargeForBluetooth` for a not-yet-linked recipient is decided once
  linked (`transferFailed(tooLargeForBluetooth)`).
- iOS bridge: `trySendFiles` calls the native SDK directly. The 0.6.0
  invite-and-poll workaround (up to 25 s before calling the SDK) is removed — it
  would have doubled the wait. Android already called the SDK directly. The
  deprecated `sendFiles` keeps its `bulkStarted … bulkFinished` bracket.
- Docs: `trySendFiles`, `inviteNeighbors` (optional for files, still useful to
  warm a link up or before `sendBytes`), `noConnectedRecipient`,
  `connectionTimeout`, platform notes and troubleshooting updated.
- Native SDK references in `tool/native_sdks.env` (single source of truth):
  Android 0.7.2, iOS 0.7.2 (release asset + SwiftPM checksum).

### Added

- **SDK key revocation kill switch** (native 0.7.2 on both platforms; prepared
  as an unreleased 0.6.1). `HopcastFlutter.sdkDisabled`
  (`Stream<HopcastSdkDisabledReason>`, channel `hopcast/sdkDisabled`): emitted
  once when the native SDK shuts down for good after
  `403 {"error":"sdk key revoked"}` on the token refresh; a notification fired
  before Dart listens is kept natively and replayed to the first listener.
  `HopcastFlutter.isDisabled()` (method `isDisabled`).
  `HopcastIdentityError.sdkDisabled` (`provision` with the revoked key, no
  network call). The bridges register the native `SdkDisabledListener` before
  the native `build()`, so the expired-JWT probe at SDK start is never missed.
- `test/hopcast_sdk_disabled_test.dart` (mocked channels).

### Not exposed

- Watch Together (native 0.7.x, iOS and Android) is **not** exposed by the
  Flutter plugin; it stays off (opt-in natively, never enabled by the plugin).

## 0.6.0

Released 2026-11-04. Wraps the native SDKs **0.6.0** (iOS `HopcastKit`, was
0.4.1 — Android `fr.hopcast:sdk-hopcast-android`, was 0.5.2): Bluetooth LE
transports, **iPhone ↔ Android**, one automatic mode, typed outcomes. "The SDK
proposes, the app decides." Release notes and migration (EN / FR):
[doc/RELEASE_NOTES-0.6.0.md](doc/RELEASE_NOTES-0.6.0.md) ·
[doc/RELEASE_NOTES-0.6.0.fr.md](doc/RELEASE_NOTES-0.6.0.fr.md).

### Changed

- **One automatic mode** on both platforms (Bluetooth LE + peer-to-peer Wi-Fi
  between phones of the same platform); leave `build(offlineTransport:)` `null`.
- `build()` checks the integration requirements (iOS `Info.plist`: Bluetooth
  usage, `bluetooth-central` / `bluetooth-peripheral` background modes, local
  network usage, `_<serviceId>._tcp` Bonjour service; Android: API ≥ 26, merged
  manifest permissions, `connectedDevice` foreground service). When one is
  missing the engine does not start (no silent fallback).
- **Android binary**: resolved from the public static Maven repository
  (`raw.githubusercontent.com/Hopcast/hopcast-sdk-android/main/maven`) instead
  of the bundled `android/repo/`. Testing a local native build:
  `HOPCAST_MAVEN_LOCAL=1`.
- **iOS binary**: the public `HopcastKit.xcframework` (module `HopcastKit`)
  replaces the privately built `HopcastSDKKit`; not committed in the source
  repo, vendored in the public distribution.
- A 0.6.0 phone does not see a 0.4.x phone (no more MultipeerConnectivity on
  iOS nor Nearby on Android by default) unless you pin the migration transports
  `iosNetworkAndMultipeer` / `androidNearby`.
- Sender side (native): a rejected invitation ends in `failed` +
  `transferFailed(invitationRejected)` (was `cancelled`); a recipient leaving
  mid-send always gets `failed` + `transferFailed(peerDisconnected)`.
- A send waiting for Wi-Fi whose recipient cannot bring Wi-Fi up fails with
  `tooLargeForBluetooth`; the deprecated `sendFiles` above the Bluetooth cap of
  an iPhone ↔ Android pair returns an id followed by
  `transferFailed(tooLargeForBluetooth)` and `failed` per recipient.
- Android: with a Bluetooth transport, `startSharing()` no longer stops /
  restarts the session (that Nearby workaround would drop every link).
- iOS legacy `bulkFinished`: a cancelled recipient reads `CANCELLED` (was
  `PAYLOADFAILURE`); a failed recipient carries the precise reason.
- Example: integration-error screen, required `Info.plist` keys,
  `connectedDevice` service, `minSdk 26`, peers with capabilities,
  `trySendFiles` with refusal handling and "shrink & resend", cancel,
  `sendBytes`; Flutter 3.44 project migrations.
- Removed internal scripts `tool/build_ios_xcframework.sh` and
  `tool/build_android_aar.sh` (binaries now come from the native SDK releases).

### Added

- `build()` options: `bluetoothMaxFileBytes` (0…2 MiB, default 256 KiB),
  `backgroundWifiUpgrade` (iOS only), `keepSharingInBackground` (Android only);
  `offlineTransport` (`HopcastOfflineTransport`, deprecated on arrival:
  migration escape hatch for a mixed rollout with 0.4.x phones —
  `androidNearby`, `iosNetworkAndMultipeer`, `iosMultipeer`;
  `bluetoothAndWifi` = `null`).
- `buildOrThrow()`, `integrationError()`, `HopcastIntegrationException`,
  `HopcastIntegrationRequirement`, `HopcastIntegrationRequirementKind`.
- `missingPermissions()` (Android runtime permissions; empty on iOS);
  `requestPermissions()` requests exactly those.
- `offlineTransport()`, `peerInfo()`, `connectedPeers()`, `inviteNeighbors()`.
- `peers` stream (`HopcastPeer` = neighbour + `HopcastPeerInfo`: platform,
  links, Wi-Fi technologies, `maxFileBytes`, foreground, `canUpgradeToWifi`,
  `alias`, `wouldBeRefused()`; `HopcastPeer.label`) — new
  `EventChannel("hopcast/peers")`.
- `trySendFiles()` → `HopcastSendFilesResult` (`started(transferId)` /
  `refused(HopcastSendRefusalReason)`: `notReady`, `sourceUnreadable`,
  `noConnectedRecipient`, `tooLargeForBluetooth`).
- `cancelTransfer()` (any state, all recipients, either side; legacy bulk ids
  accepted on iOS).
- `sendBytes()` + `appBytes` stream (≤ 24 000 bytes) — new
  `EventChannel("hopcast/appBytes")`.
- `pendingPayloads` stream (`HopcastPendingPayload`, Bluetooth wake) — new
  `EventChannel("hopcast/pendingPayloads")`.
- `outgoingPendingPayloads` stream (`HopcastOutgoingPendingPayload`) — new
  `EventChannel("hopcast/outgoingPendingPayloads")`.
- Transfer events: new `stateChanged` type (`HopcastTransferState`), `endpointId`
  on peer events, cross-platform `reasonCode` → typed
  `HopcastTransferErrorReason` (`errorReason` on events and bulk outcomes,
  incl. `connectionTimeout`, `invitationRejected`, `sourceUnreadable`,
  `tooLargeForBluetooth`); `HopcastOfflineTransport.isAutomatic`.
- iOS: early native build on launch from the last configuration
  (`HopcastEarlyBuild`, opt-out `HopcastEarlyBuild = NO` in `Info.plist`), so a
  Bluetooth background relaunch works before Dart runs; `pendingPayloads` and
  invitations received before Dart listens are replayed.
- Constants `kHopcastFlutterVersion`, `kHopcastDefaultBluetoothMaxFileBytes`,
  `kHopcastMaxBluetoothMaxFileBytes`, `kHopcastMaxAppBytes`.
- `tool/fetch_ios_sdk.sh` and `tool/native_sdks.env` (pinned native references).

### Fixed

- Android, Bluetooth LE (native SDK 0.6.0): a file no longer stays at 100 %
  and then fails after 10 s; the sender keeps at most 16 KiB ahead of the last
  PONG. No wire format change.

### Deprecated (still working, removal planned for 1.0)

- `sendFiles()` → `trySendFiles()`.
- `HopcastTransferEvent.reason` / `HopcastTransferOutcome.reason` (platform
  spelling) → `errorReason` (typed).
- `build(offlineTransport:)` → leave it `null` (automatic mode).

### Not exposed

- The experimental Android access point → iPhone Wi-Fi path
  (`setCrossPlatformWifi` / `WifiSecretSealer`): the native SDKs no longer
  expose it, and there is no plugin hook.
- Android-only native extras (`activeTransfers`, `disconnect`, foreground
  service helpers, trust store…) and iOS-only `.multipeer` specifics beyond the
  transport choice.

## 0.4.1

Android native core `sdk-hopcast-android` **0.5.1 → 0.5.2** (published
artifacts embedded as-is), plus iOS 15 and connection reuse.

### Fixed (Android, via SDK 0.5.2)

- **Online mode reaches `cloudReady`.** The SDK POM now declares
  `io.netty:netty-codec-http` (MQTT over WebSocket); with 0.4.0 the `wss://`
  connection failed. It resolves transitively — no app-side dependency. Remove
  any manual `netty-codec-http` workaround.
- **Minified (R8) release builds.** The D2D protocol no longer uses reflection
  and the AAR's consumer rules now cover HiveMQ / Netty / JCTools and the
  optional OkHttp / Netty classes: fixes `ClassCastException … LinkedTreeMap`,
  `Can't find '[toLeakAwareBuffer]'` and transfers never completing. **No
  Hopcast rule needed in the app.** Debug and release builds interoperate.
- Concurrency between user sends and orchestrated deliveries: no duplicate
  connections, orchestrated sends serialized per peer, a link still in use is
  never torn down by the SDK.

### Added

- `build(autoDisconnectAfterTransfer:)` — **Android only** (ignored on iOS,
  whose session already stays open). `true` (default) keeps the previous
  behaviour; `false` keeps the D2D link open across sends, so consecutive sends
  to the same peer skip the connection + Wi-Fi upgrade (up to ~15 s). Relies on
  SDK 0.5.2, which also honours it on the bulk-send path.

### Changed

- iOS: minimum deployment target **15.0** (podspec + example; Xcode 27 rejects
  < 15). Set `platform :ios, '15.0'` in your `Podfile`.
- Docs: R8 (no rules), netty, keep-connection guidance, mobile-hotspot
  limitation (hotspot on ⇒ no Wi-Fi Direct, transfers stay on Bluetooth),
  don't `declareNeed` during one of your own sends.

### Not exposed

- Android SDK 0.5.2's read-only state (`connectedPeers`, `activeTransfers`,
  `isTransferInProgress`) and `runProtocolSelfCheck()`: no iOS equivalent, so
  they stay out of the cross-platform API (like other Android-only extras).

## 0.4.0

Parity with the native SDKs, now aligned with each other (Android 0.5.1 /
iOS reference). Only features present on **both** platforms are exposed, with
the iOS naming.

### Added

- **Online (cloud-orchestrated) mode.** `build()` takes `mode:`
  (`HopcastMode.offlineOnly` — default, unchanged behaviour — `onlineOnly`,
  `hybrid`) and `onlineConfig:` (`HopcastOnlineConfig`: `brokerUrl`,
  `isSecondaryFcm` — `true` by default, the Flutter/`firebase_messaging` case —
  `runAsService`).
- `enableOnlineMode()` / `disableOnlineMode()`, `reportDownloadedFile()`
  (`HopcastInfraType`), `reportRemovedFile()`, `declareNeed()` /
  `cancelNeed()`, `handleFcmMessage()` / `handleFcmToken()`.
- `onlineEvents` stream (`HopcastOnlineEvent`: `filesToBeDownloaded`,
  `cloudReady`, `cloudDisconnected`, `cloudError`) — new
  `EventChannel("hopcast/online")`.
- `transferHandoffs` stream (`HopcastTransferHandoff`: `instructionId`,
  `status`, `reason`, `bytesTotal`, `files`) — orchestrated transfers only,
  like the native tagged listeners — new `EventChannel("hopcast/handoffs")`.
- `deviceUuid()` (backend `device_id`) and `mode()`.
- `HopcastIdentityException` (`error`: `server` + `statusCode`,
  `invalidResponse`, `notProvisioned`, `transport`, `notBuilt`) thrown by
  `provision()`. It **extends `PlatformException`** with the historical codes
  (`PROVISION_FAILED`, `NOT_BUILT`): existing handlers keep working.

### Changed

- `provision()` is documented as **idempotent on both platforms** (no network
  round-trip while an identity exists; `clearIdentity()` first to re-enroll).
- Android: `clearIdentity()` now really drops the identity (the native SDK
  gained the API); it was a no-op before.
- Android: while online mode is enabled the radios are no longer stopped when
  the app goes to background (the receiver of an orchestrated transfer must
  stay reachable); in `onlineOnly` the lifecycle no longer drives sharing.
- Native cores: Android AAR `sdk-hopcast-android:0.5.1`; iOS
  `HopcastSDKKit.xcframework` rebuilt from the current iOS SDK sources.

## 0.3.3

### Fixed

- **Offline exchange reports now actually reach the backend (iOS + Android).**
  The native SDKs defaulted to a backend host (`api.hopcast.fr`) that does not
  resolve. The correct host was only applied when the host app happened to pass
  a URL at `provision()` time, so an already-enrolled device — which never
  re-provisions — silently posted every report into the void and the durable
  exchange queue was never purged. Both native cores now default to the live
  `api.hopcast.io` backend. (The 0.3.1 note below turned out to be incomplete:
  it fixed how records were captured, not where they were sent.)

### Changed

- **The SDK owns its backend URL; the app no longer chooses it.** `provision()`
  no longer accepts an `apiBaseUrl` (Android had it as a positional argument;
  the Dart/native glue no longer forwards one). Staging overrides remain
  available through an internal, test-only hook that is never exposed to the
  host app.
- iOS native core rebuilt as the hardened `HopcastSDKKit.xcframework` 0.3.3;
  Android native core rebuilt as `sdk-hopcast-android` 0.3.3.

## 0.3.2

### Fixed

- **iOS: possible crash when `startSharing()` was called repeatedly** (e.g.
  reopening the sharing screen). Calling `startSharing()` again is now always
  safe on both platforms and refreshes discovery.

### Changed

- iOS native core updated (0.3.1 rebuild): SDK logs are no longer emitted in
  release builds, and the shipped binary is smaller.

## 0.3.1

### Fixed

- **iOS: exchange reports now reach the backend.** Previously no exchange was
  recorded for transfers performed on iOS. Device provisioning was unaffected.

### Added

- **`clearIdentity()`** — drops the persisted device identity; the SDK becomes
  inert again until the next successful `provision`. Use
  `clearIdentity()` → `provision(…)` to re-enroll under a different
  `sdkKey`/`userId` (key rotation, user switch). The sequence behaves
  identically on both platforms.

## 0.3.0

Provisioned identity + automatic exchange reporting.

### Added

- **`provision({sdkKey, userId})`** — one-time online device enrollment, to
  call once after `build()` (typically right after your app login). The device
  identity is persisted in the platform secure store and stays valid offline
  indefinitely.
- **`isProvisioned()`** — whether a device identity is already persisted.

### Changed (breaking)

- **The SDK is inert until provisioned**: `startSharing`, `sendFiles`,
  `acceptTransfer`… silently do nothing while `isProvisioned()` is `false`.
  Existing apps MUST add the `provision` call.
- Transfers are now automatically recorded and reported to the Hopcast backend
  when connectivity is available — no integration work required. The D2D data
  path itself remains fully offline; the one-time enrollment is the only call
  that requires connectivity.

## 0.2.1

First unified Android + iOS release.

### Added

- Unified Dart facade `HopcastFlutter` (singleton) with the same API on both
  platforms.
- Typed models: `HopcastNeighbor`, `HopcastTransferEvent`, `HopcastTransferType`,
  `HopcastTransferOutcome`, plus the raw `Stream<Map> transfers` for direct access.
- **Configurable `serviceId`** on `build(deviceId:, serviceId:)` — discovery
  namespace. On iOS it must match `NSBonjourServices`.
- Consistent transfer lifecycle on both platforms:
  `bulkStarted → transferProgress/fileProgress/fileCompleted → bulkFinished`,
  with manual acceptance of incoming transfers (`invitation` events).
- Runnable `example/` app: permissions, live neighbours, multi-select send with
  progress, incoming-invitation dialog, and a minimal allow/block trust policy.

### Notes

- **No cross-platform interop** (different underlying transports): iOS↔iOS or
  Android↔Android only.
- The shipped binaries are already correctly configured — do not re-process them.
