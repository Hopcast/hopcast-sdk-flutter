# API reference

Everything is reached through the singleton `HopcastFlutter.instance`.
French version: [api.fr.md](api.fr.md).

There is **no transport to choose**: the native SDKs run one automatic mode
(Bluetooth LE + peer-to-peer Wi-Fi), and `build()` checks the integration
requirements ([below](#integration-requirements-060)).

```dart
import 'package:hopcast_flutter/hopcast_flutter.dart';
final hopcast = HopcastFlutter.instance;
```

Top-level constants:

| Constant | Value | Notes |
|---|---|---|
| `kHopcastDefaultServiceId` | `'hopcast'` | Default discovery namespace — override per app. |
| `kHopcastFlutterVersion` | `'0.7.2'` | Package version. |
| `kHopcastDefaultBluetoothMaxFileBytes` | `262144` | Native default Bluetooth cap (256 KiB per send). |
| `kHopcastMaxBluetoothMaxFileBytes` | `2097152` | Upper bound of `build(bluetoothMaxFileBytes:)`. |
| `kHopcastMaxAppBytes` | `24000` | Largest `sendBytes` payload. |

---

## `HopcastFlutter`

### Methods

| Method | Description |
|---|---|
| `Future<void> build({required String deviceId, String serviceId = 'hopcast', HopcastMode mode = HopcastMode.offlineOnly, HopcastOnlineConfig? onlineConfig, bool autoDisconnectAfterTransfer = true, int? bluetoothMaxFileBytes, bool? backgroundWifiUpgrade, bool keepSharingInBackground = false, @Deprecated HopcastOfflineTransport? offlineTransport})` | Builds the native SDK and **checks the integration requirements**: if one is missing, the engine does not start and `integrationError()` names it (`build` itself does not throw for that; see `buildOrThrow`). **Idempotent** (one native instance per process until `release`). `deviceId` = name advertised to peers (unique per device; in online/hybrid mode the SDK advertises `deviceUuid` and carries `deviceId` as `HopcastPeerInfo.alias`); `serviceId` = discovery namespace (iOS: `_<serviceId>._tcp` in `NSBonjourServices`); `mode`/`onlineConfig` = see [Online mode](#online-mode). `autoDisconnectAfterTransfer`: **Android only**, effective with the deprecated `androidNearby` migration transport. Other options: see [below](#060-additions). |
| `Future<void> buildOrThrow({…same parameters…})` | **0.6.0.** Same as `build`, then throws a `HopcastIntegrationException` naming every missing requirement. |
| `Future<HopcastIntegrationException?> integrationError()` | **0.6.0.** Missing integration requirements found by the last `build`, or `null`. |
| `Future<void> provision({required String sdkKey, required String userId})` | **One-time online device enrollment** — call after `build`, typically right after your app login. Persists the device identity in the platform secure store (Keystore/Keychain); it then stays valid offline indefinitely and serves both offline and online modes. **Idempotent**: succeeds immediately without network while an identity exists. Until it succeeds once, the SDK is **inert**. Throws `HopcastIdentityException` (a `PlatformException`, code `PROVISION_FAILED` / `NOT_BUILT`), or `PlatformException` `BAD_ARGS`. |
| `Future<bool> isProvisioned()` | Whether a device identity is already persisted. `false` ⇒ call `provision` (once, online). |
| `Future<bool> isDisabled()` | **0.7.2.** `true` once the backend revoked the SDK key this build uses (kill switch, see `sdkDisabled`). Persisted across launches; only a `provision` with a **new** SDK key brings the SDK back. Android: `false` before `build`. |
| `Future<void> clearIdentity()` | Drops the persisted identity — the SDK is inert again until the next `provision`. Sequence `clearIdentity()` → `provision(…)` re-enrolls under a different `sdkKey`/`userId` on both platforms. |
| `Future<String> deviceUuid()` | Backend-assigned `device_id` (`"unknown"` until provisioned). |
| `Future<HopcastMode> mode()` | Mode the SDK was built with. |
| `Future<List<String>> getRequiredPermissions()` | Android: runtime permissions needed on this API level. iOS: the `Info.plist` keys the SDK requires. |
| `Future<List<String>> missingPermissions()` | **0.6.0.** Android runtime permissions the user has not granted yet (empty = all granted); not an integration error. Always empty on iOS. |
| `Future<bool> requestPermissions()` | Requests the missing permissions (Android); `true` once all granted. Best-effort `true` on iOS (the system prompts on first use). |
| `Future<void> startSharing()` | Starts advertising + discovery (continuous while running) — the offline-mode toggle (native `enableOfflineMode`). No-op in `onlineOnly`, while unprovisioned and while `integrationError()` is set. |
| `Future<void> stopSharing()` | Stops advertising/discovery and tears down connections. |
| `Future<bool> isWifiEnabled()` | Android: `true` if Wi-Fi is on (large files between Android phones need it). Best-effort `true` on iOS. |
| `Future<String?> sendFiles({required List<String> endpointIds, required List<String> filePaths, String? metadata})` | **Deprecated (0.6.0)** — use `trySendFiles`. Sends files to peers; returns a bulk id, or `null` if nothing could be sent. Too large for Bluetooth with no Wi-Fi possible → an id, then `transferFailed(tooLargeForBluetooth)` + `failed` per recipient. |
| `Future<void> acceptTransfer(String transferId)` | Accepts an incoming invitation (receiver). |
| `Future<void> rejectTransfer(String transferId)` | Rejects an incoming invitation (receiver). |
| `Future<void> release()` | Releases the SDK and native resources (clears `integrationError()`; iOS: forgets the configuration kept for the early build). `build` again to reuse. |

### Streams

| Stream | Emits |
|---|---|
| `Stream<List<HopcastNeighbor>> neighbors` | A **full snapshot** of nearby devices on every change (empty list = nobody in range). Self is excluded; de-duplicated by `endpointId`; a late subscriber gets the last snapshot immediately. |
| `Stream<Map> transfers` | The **raw** transfer event maps (exact wire contract). Each has a `type` key + type-specific fields — see the table below. |
| `Stream<HopcastTransferEvent> transferEvents` | Typed convenience wrapper over `transfers`. |
| `Stream<HopcastOnlineEvent> onlineEvents` | Online-mode events (`EventChannel("hopcast/online")`). |
| `Stream<HopcastTransferHandoff> transferHandoffs` | Orchestrated-transfer summaries (`EventChannel("hopcast/handoffs")`). |
| `Stream<List<HopcastPeer>> peers` | 0.6.0 — neighbours **with capabilities** (`EventChannel("hopcast/peers")`). |
| `Stream<HopcastAppBytes> appBytes` | 0.6.0 — small messages from peers (`EventChannel("hopcast/appBytes")`). |
| `Stream<HopcastPendingPayload> pendingPayloads` | 0.6.0 — receiver: "a large payload waits for you" (Bluetooth wake) (`EventChannel("hopcast/pendingPayloads")`). iOS: notices received before Dart listens are replayed (≤ 32). |
| `Stream<HopcastOutgoingPendingPayload> outgoingPendingPayloads` | **0.6.0** — sender: "this send waits for Wi-Fi with that recipient" (`EventChannel("hopcast/outgoingPendingPayloads")`). |
| `Stream<HopcastSdkDisabledReason> sdkDisabled` | **0.7.2** — kill switch: emits **once** when the native SDK shuts down for good because the tenant revoked the SDK key (`403 {"error":"sdk key revoked"}` on the token refresh) (`EventChannel("hopcast/sdkDisabled")`). A notification fired before Dart listens is replayed to the first listener; at a later launch nothing is emitted, read `isDisabled()`. From then on every call is a silent no-op. |

---

## Integration requirements (0.6.0)

The SDK imposes its requirements and never degrades silently. `build()` checks
them; if one is missing the device-to-device engine does not start.

| Type | Content |
|---|---|
| `HopcastIntegrationException` (`implements Exception`) | `missing` (`List<HopcastIntegrationRequirement>`, never empty), `message` (native text). Returned by `integrationError()`, thrown by `buildOrThrow()`. `toString()` lists every item. |
| `HopcastIntegrationRequirement` | `kind`, `name` (key / mode / service / permission / service class), `type` (foreground service type), `requiredApiLevel`, `actualApiLevel`, `description` (native text). `toString()` is human-readable, e.g. `Info.plist: UIBackgroundModes must contain bluetooth-peripheral`. |
| `HopcastIntegrationRequirementKind` | iOS: `infoPlistKey` (`NSBluetoothAlwaysUsageDescription`, `NSLocalNetworkUsageDescription`), `backgroundMode` (`bluetooth-central`, `bluetooth-peripheral`), `bonjourService` (`_<serviceId>._tcp`). Android: `manifestPermission` (`android.permission.…`), `foregroundService` (`fr.hopcast.sdk.service.HopcastService`, `connectedDevice`), `minApiLevel` (26). `unknown`. |

While it is set: `startSharing` / `enableOnlineMode` do nothing, `trySendFiles`
returns `refused(notReady)`, `sendFiles` returns `null`, `connectedPeers()` is
empty; provisioning keeps working. Android runtime permissions not granted yet
are **not** an integration error (`missingPermissions()`).

---

## 0.6.0 additions

Same names and meaning as the native SDKs 0.6.0 (iOS `HopcastKit`, Android
`sdk-hopcast-android`). **The SDK proposes, the app decides**: capabilities and
precise outcomes are reported; compression, waiting for Wi-Fi, cancelling are
app decisions.

Links chosen by the SDK:

| Pair | Discovery, `sendBytes`, files ≤ cap | Larger files |
|---|---|---|
| iPhone ↔ iPhone | Bluetooth LE (Wi-Fi when a channel is open) | Network.framework (AWDL): the send waits for Wi-Fi, the peer is woken over Bluetooth |
| Android ↔ Android (API 29+) | Bluetooth LE (Wi-Fi when a channel is open) | Wi-Fi Direct (Wi-Fi Aware fallback), no user dialog |
| iPhone ↔ Android | Bluetooth LE | none: refused up front (`tooLargeForBluetooth`) |

### Methods

| Method | Description |
|---|---|
| `build(offlineTransport: HopcastOfflineTransport?)` | **Deprecated (0.6.0).** Leave it `null`: the automatic mode. Migration escape hatch only during a mixed rollout with plugin 0.4.x phones (`androidNearby`, `iosNetworkAndMultipeer`, `iosMultipeer`; they give up Bluetooth) — see [integration.md §7](integration.md#7-migration). |
| `build(bluetoothMaxFileBytes: int?)` | Bluetooth cap, 0…2 097 152 (default 262 144; `0` = never files over Bluetooth). Throws `ArgumentError` out of range. |
| `build(backgroundWifiUpgrade: bool?)` | **iOS only** — Wi-Fi fetch in a ~25 s background window on a Bluetooth wake (native default `true`). |
| `build(keepSharingInBackground: bool)` | **Android only** — keep advertising/discovery in the background (start the `connectedDevice` foreground service). Default `false`. |
| `Future<HopcastOfflineTransport?> offlineTransport()` | Diagnostics: `bluetoothAndWifi` = the automatic mode; another value = a deprecated migration transport. `null` before `build`. |
| `Future<HopcastSendFilesResult> trySendFiles({required List<String> endpointIds, required List<String> filePaths, String? metadata, bool? disconnectAfterTransfer})` | Typed send: `isStarted` + `transferId`, or `isRefused` + `refusalReason` (`HopcastSendRefusalReason`). A refusal creates nothing and emits no event. Above the Bluetooth cap: started and **waits for Wi-Fi** when the peer `canUpgradeToWifi` (`outgoingPendingPayloads`), refused `tooLargeForBluetooth` otherwise. Returns at once. **Since 0.7.2** (native 0.7.2, both platforms) a recipient that is discovered but not linked yet is connected by the SDK itself: the send is `started`, waits for the link (≤ 25 s, all recipients of the call wait together), and a recipient still not linked then fails alone with `transferFailed(connectionTimeout)` + `failed`. `noConnectedRecipient` only when no recipient is connected or known (unknown / lost ids). `tooLargeForBluetooth` is decided immediately for connected recipients, after the link for the others (then `transferFailed(tooLargeForBluetooth)`). `disconnectAfterTransfer` is Android only. |
| `Future<void> cancelTransfer(String transferId)` | Cancels a transfer in any state, for all recipients, from either side; then only `stateChanged(cancelled)` per recipient. Unknown / finished id: no-op. Also accepts a legacy `sendFiles` bulk id. |
| `Future<HopcastPeerInfo?> peerInfo(String endpointId)` | Capabilities of a neighbour now (`null` if unknown, or with a migration transport). |
| `Future<List<HopcastNeighbor>> connectedPeers()` | Neighbours with an established link now. |
| `Future<void> inviteNeighbors(List<String> endpointIds)` | Connection request. The automatic mode links neighbours over Bluetooth by itself, and since 0.7.2 `trySendFiles` connects to discovered-not-linked recipients on its own: no need to invite before sending files. Still useful to warm a link up ahead of time (the send then starts at once) or before `sendBytes` (which only reaches connected neighbours), and needed with a migration transport. |
| `Future<bool> sendBytes({required List<String> endpointIds, required Uint8List bytes})` | Small message ≤ 24 000 bytes to connected peers; `false` if none connected / too large. Received on `appBytes`. |

### Types

| Type | Content |
|---|---|
| `HopcastOfflineTransport` | Diagnostics / deprecated migration escape hatch. `bluetoothAndWifi` = **the automatic mode** (iOS `.networkAndBluetooth` / Android `BLE_WIFI_DIRECT`; `isAutomatic`). Migration: `androidNearby` (Android `NEARBY`, reaches 0.5.2 / plugin 0.4.x Android phones), `iosNetworkAndMultipeer` (`.both`) and `iosMultipeer` (reach 0.4.1 / plugin 0.4.x iPhones). Lab only: `bluetooth`, `androidBleWifiAware`, `iosNetwork`. `reachesOtherPlatform`, `usesBluetooth`. |
| `HopcastPeer` | `neighbor` (`endpointId`, `displayName`) + `info` (`HopcastPeerInfo?`), `platform`, **`label`** (`info?.alias ?? displayName`, the name to show). |
| `HopcastPeerInfo` | `platform` (`HopcastPeerPlatform` `ios`/`android`/`unknown`), `links` (`Set<HopcastPeerLink>` `wifi`/`bluetooth`), `wifiCapabilities` (`wifi:nw`, `wifi:p2p`, `wifi:aware`), `maxFileBytes` (`int?`, `null` = no limit, a Wi-Fi channel is open; over Bluetooth `min(local cap, peer cap)`), `isForeground`, **`canUpgradeToWifi`** (`true` = a send above `maxFileBytes` waits for Wi-Fi; `false` = refused `tooLargeForBluetooth`: iPhone ↔ Android, Wi-Fi off, Android API < 29), **`alias`** (human name when `displayName` is a technical id, online / hybrid modes; else `null`); helpers `hasWifi`, `hasBluetooth`, `fits(totalBytes)`, `wouldBeRefused(totalBytes)`. |
| `HopcastSendFilesResult` | `.started(transferId)` / `.refused(reason)`; `isStarted`, `isRefused`, `transferId`, `refusalReason`. |
| `HopcastSendRefusalReason` | `notReady`, `sourceUnreadable`, `noConnectedRecipient` (since 0.7.2: no recipient connected **or known**; a discovered-not-linked recipient no longer triggers it), `tooLargeForBluetooth`, `unknown`. |
| `HopcastTransferErrorReason` | `peerDisconnected`, `invitationRejected`, `sourceUnreadable`, `storageFailure`, `payloadFailure`, **`tooLargeForBluetooth`** (too large for Bluetooth and no Wi-Fi possible, found out after the start — recipient's Wi-Fi off, Wi-Fi lost — or legacy `sendFiles`), `cancelled`, `connectionTimeout` (the awaited Wi-Fi channel never came up within 10 min, or — since 0.7.2 — a discovered-not-linked recipient was not linked within 25 s of the send), `stalled` (Android Nearby migration transport), `backendError`, `controlChannelError`, `unknown`. On `HopcastTransferEvent.errorReason` and `HopcastTransferOutcome.errorReason`. |
| `HopcastTransferState` | `idle`, `invited`, `accepted`, `inProgress`, `finished`, `cancelled`, `failed`, `unknown`; `isTerminal`. |
| `HopcastAppBytes` | `from` (`HopcastNeighbor`), `bytes` (`Uint8List`). |
| `HopcastPendingPayload` | Receiver side. `transferId`, `sender`, `totalBytes`, `fileCount`, `mimeType`, `customMetadata` (`Uint8List?`, ≤ 2 048 bytes), `preferredWifi` (`nw`/`p2p`/`aware`), `expiresAt` (`DateTime`), `upgrade` (`HopcastPendingUpgrade` `inProgress`/`deferredUntilForeground`/`unavailable`). Delivered once per transfer id; the `invitation` follows over Wi-Fi. |
| `HopcastSdkDisabledReason` | **0.7.2.** Why the SDK shut itself down: `sdkKeyRevoked`, `unknown`. |
| `HopcastOutgoingPendingPayload` | **0.6.0.** Sender side. `transferId`, `recipient` (`HopcastNeighbor`), `expiresAt` (10 min after the send; then `connectionTimeout`), `upgrade` (`inProgress` until the recipient answers, then possibly `deferredUntilForeground`). Once per (transfer, recipient), again on `deferredUntilForeground`. |

### Transfer events (additions)

| `type` / field | Notes |
|---|---|
| `stateChanged` | **New.** Per-recipient state change: `transferId`, `isReceiver`, `state` (`HopcastTransferState`), `peerName`, `endpointId`. Terminal outcomes of a `trySendFiles` send: `finished`, `cancelled`, `failed` (preceded by `transferFailed` with the typed reason). |
| `endpointId` | **New** on `invitation`, `transferProgress`, `fileProgress`, `fileCompleted`, `fileFailed`, `transferFailed`, `stateChanged`. |
| `reasonCode` / `errorReason` | **New** cross-platform reason (`peerDisconnected`…) on `fileFailed` / `transferFailed` and in `bulkFinished` outcomes. The old `reason` string (platform spelling) is **deprecated** but still filled. |

Sender-side behaviour change (native 0.6.0, all transports): a recipient that
rejects the invitation now ends in `failed` + `transferFailed(invitationRejected)`
(was `cancelled`), and a recipient leaving mid-send always gets `failed` +
`transferFailed(peerDisconnected)`. On iOS the legacy `bulkFinished` outcome of
a cancelled recipient now reads `CANCELLED` (was `PAYLOADFAILURE`).

---

## `HopcastNeighbor`

| Field | Type | Notes |
|---|---|---|
| `endpointId` | `String` | Opaque, **volatile** transport id — pass to `trySendFiles`. Changes between sessions; **never persist**. |
| `displayName` | `String` | The peer's advertised name (the `deviceId` it built with). |

---

## Transfer events

Every event carries `type` (see `HopcastTransferType`), `transferId` (String) and
`isReceiver` (bool). Additional fields by type:

| `type` | Extra fields |
|---|---|
| `invitation` | `senderName` (String), `fileCount` (int), `totalBytes` (int), `meta` (String?) — **receiver side**; approve with `acceptTransfer`/`rejectTransfer` |
| `bulkStarted` | `totalPeers` (int), `totalFiles` (int) — sender side |
| `transferProgress` | `bytesTransferred` (int), `totalBytes` (int), `peerName` (String) |
| `fileProgress` | `fileName` (String), `bytesTransferred` (int), `totalBytes` (int), `peerName` (String) |
| `fileCompleted` | `fileName` (String), `localPath` (String — **absolute path of the received file**), `fileIndex` (int), `fileTotal` (int), `peerName` (String) |
| `fileFailed` | `fileName` (String), `reason` (String), `peerName` (String) |
| `transferFailed` | `reason` (String), `peerName` (String) |
| `bulkFinished` | `outcomes`: list of `{ peerName, status, reason? }` |
| `unknown` | — (unmapped; ignore) |

> `reason` / `status` are the native SDK's **enum names** (e.g. `PEERDISCONNECTED`,
> `INVITATIONREJECTED`, `SUCCESS`, `FAILED`). Treat them as opaque strings and keep
> a default branch.

### `HopcastTransferType` (enum)

`invitation`, `bulkStarted`, `transferProgress`, `fileProgress`, `fileCompleted`,
`fileFailed`, `transferFailed`, `bulkFinished`, `unknown`.

### `HopcastTransferEvent`

Typed view of an event map. Fields mirror the table above
(`type`, `isReceiver`, `transferId`, `peerName`, `fileName`, `localPath`,
`reason`, `bytesTransferred`, `totalBytes`, `fileIndex`, `fileTotal`,
`totalPeers`, `totalFiles`, `senderName`, `fileCount`, `meta`, `outcomes`).

Convenience getters:

| Getter | Meaning |
|---|---|
| `isInvitation` / `isFileCompleted` / `isBulkFinished` / `isFailed` | type shortcuts |
| `progressFraction` | `bytesTransferred / totalBytes` in `[0,1]`, or `null` if indeterminate |
| `anyOutcomeSuccess` | at least one recipient succeeded (`bulkFinished`) |
| `wasRejected` | the transfer was declined / sender blocked |

### `HopcastTransferOutcome`

One entry of `bulkFinished.outcomes`.

| Field | Type | Notes |
|---|---|---|
| `peerName` | `String` | recipient display name |
| `status` | `String` | `SUCCESS` or `FAILED` |
| `reason` | `String?` | failure reason when `FAILED` |
| `isSuccess` | `bool` | `status == 'SUCCESS'` |

---

## A typical event sequence

**Sender** (`sendFiles` to 1 peer, 2 files):

```
bulkStarted → transferProgress* → fileProgress* → fileCompleted (×2) → bulkFinished
```

**Receiver** (after accepting an `invitation`):

```
invitation → (acceptTransfer) → transferProgress* → fileProgress* → fileCompleted (×2)
```

---

## Online mode

Available when built with `HopcastMode.onlineOnly` or `HopcastMode.hybrid`
(+ `HopcastOnlineConfig`), once provisioned. Every call is a native no-op
otherwise.

| Method | Description |
|---|---|
| `Future<void> enableOnlineMode()` | Opens the cloud session (presence, instructions, acks); also starts the radios. Idempotent. Replayed automatically after a successful `provision` if requested earlier. |
| `Future<void> disableOnlineMode()` | Closes the cloud session; offline sharing keeps running if it was on. |
| `Future<void> reportDownloadedFile({required HopcastInfraType infraType, required List<String> contentIds})` | `has/new` — this device now holds the contents (downloaded by the app, or already stored). |
| `Future<void> reportRemovedFile(List<String> contentIds)` | `has/remove` — contents deleted locally. |
| `Future<String?> declareNeed({required String contentId, required int ttlSeconds})` | `needs/new` — ask the backend to deliver the content D2D. Returns the `needId`, or `null`. Avoid calling it while one of your own `sendFiles` is still running (wait for `bulkFinished`). |
| `Future<void> cancelNeed(String needId)` | `needs/cancel`. |
| `Future<void> handleFcmMessage(Map<String, dynamic> data)` | Forward a raw FCM data message (unknown messages are ignored). |
| `Future<void> handleFcmToken(String token)` | Forward a refreshed FCM token. |

### `HopcastMode` (enum)

`offlineOnly` (default) · `onlineOnly` · `hybrid`.

### `HopcastOnlineConfig`

| Field | Type | Default | Notes |
|---|---|---|---|
| `brokerUrl` | `String?` | `null` ⇒ `wss://mqtt.hopcast.io/mqtt` | Override for staging only. |
| `isSecondaryFcm` | `bool` | `true` | The app owns FCM (e.g. `firebase_messaging`) and forwards via `handleFcm*`. |
| `runAsService` | `bool` | `false` | Android foreground-service intent; no-op on iOS. |

### `HopcastInfraType` (enum)

`d2d` · `wifi` · `cellular` · `stored` (wire `already_stored`).

### `HopcastOnlineEvent`

| `type` (`HopcastOnlineEventType`) | Field | Native callback |
|---|---|---|
| `filesToBeDownloaded` | `fileIds` | `onFilesToBeDownloaded` |
| `cloudReady` | `deviceUuid` | `onCloudReady` (may repeat after reconnections) |
| `cloudDisconnected` | — | `onCloudDisconnected` (SDK retries itself) |
| `cloudError` | `reason` | `onCloudError` |

### `HopcastTransferHandoff`

Emitted at the end of every **orchestrated** transfer (user-triggered
`sendFiles` transfers are not reported here).

| Field | Type | Notes |
|---|---|---|
| `instructionId` | `String` | Backend instruction executed. |
| `status` | `HopcastHandoffStatus` | `success` / `failure`. |
| `reason` | `String?` | Failure cause (camelCase, e.g. `peerDisconnected`). |
| `bytesTotal` | `int?` | Σ applicative bytes from this device's point of view; `null` if not measurable. |
| `files` | `List<HopcastHandoffFile>?` | `fileId`, `bytes`, `direction` (`download` / `upload`). |

---

## `HopcastIdentityException`

Thrown by `provision`. Extends `PlatformException` (`code` = `PROVISION_FAILED`
or `NOT_BUILT`).

| Field | Type | Notes |
|---|---|---|
| `error` | `HopcastIdentityError` | `server`, `invalidResponse`, `notProvisioned`, `transport`, `notBuilt`, `sdkDisabled` (0.7.2: the SDK key was revoked, no network call), `unknown`. |
| `statusCode` | `int?` | HTTP status when `error == server`. |
