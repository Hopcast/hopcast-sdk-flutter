# hopcast_flutter 0.6.0 — release notes and migration

*2026-11-04 · previous release: 0.4.1. French version:
[`RELEASE_NOTES-0.6.0.fr.md`](RELEASE_NOTES-0.6.0.fr.md).*

Native cores: iOS **HopcastKit 0.6.0** (was 0.4.1), Android
**`fr.hopcast:sdk-hopcast-android:0.6.0`** (was 0.5.2).

## Highlights

- **One automatic mode, nothing to choose.** Bluetooth LE for discovery,
  wake-up, messages and small files; the SDK switches silently to peer-to-peer
  Wi-Fi for large files between phones of the same platform (iPhone:
  Network.framework / AWDL; Android: Wi-Fi Direct, Wi-Fi Aware as fallback).
  Phones find and link to each other in the background and, on iOS, after the
  system terminated the app (Bluetooth relaunch).
- **iPhone ↔ Android** over Bluetooth LE: discovery, messages (`sendBytes`) and
  files up to the Bluetooth cap (256 KiB by default). There is no Wi-Fi between
  iPhone and Android: a larger file is refused with a precise reason.
- **The SDK imposes its requirements.** `build()` checks the iOS `Info.plist`
  (Bluetooth usage, Bluetooth background modes, local network usage, Bonjour
  service) and, on Android, the API level, the merged manifest permissions and a
  `connectedDevice` foreground service. If anything is missing the engine does
  not start and `integrationError()` names every item (`buildOrThrow()` throws a
  `HopcastIntegrationException`). No silent fallback.
- **The SDK proposes, the app decides.** `peers` / `peerInfo()` report, per
  neighbour, the platform, links, the largest file sendable now
  (`maxFileBytes`), whether a larger one can wait for Wi-Fi
  (`canUpgradeToWifi`), the foreground state and the human name (`alias`).
  `trySendFiles` returns typed refusals; failures carry typed reasons.
  Compressing under the cap, waiting for Wi-Fi, sending to fewer recipients,
  cancelling: app decisions.
- **"Too large for Bluetooth" is always explicit**: up front
  (`refused(tooLargeForBluetooth)`), through the deprecated `sendFiles`
  (id + `transferFailed(tooLargeForBluetooth)`), and after the start
  (`HopcastTransferErrorReason.tooLargeForBluetooth` when the recipient's Wi-Fi
  is off or Wi-Fi is lost).
- **Large payloads wait for Wi-Fi** between phones of the same platform: the
  receiver is woken (`pendingPayloads`), the sender is told
  (`outgoingPendingPayloads`).
- **iOS early native build**: the plugin rebuilds the SDK during launch from the
  last configuration, so a Bluetooth background relaunch is handled before Dart
  runs; wake notices and invitations received meanwhile are replayed to Dart.

## Fixed

- **Android, Bluetooth LE** (native `sdk-hopcast-android` 0.6.0): a file no
  longer stays at 100 % and then fails after 10 s. The sender keeps at most
  16 KiB ahead of the last PONG. No wire format change.

## One Dart API over both platforms

| Concept | Dart (`HopcastFlutter.instance`) | iOS (HopcastKit) | Android (`HopcastSDK`) |
|---|---|---|---|
| Build, checking requirements | `build()`, `buildOrThrow()` | `build()`, `buildOrThrow()` | same |
| Missing requirements | `integrationError()` → `HopcastIntegrationException` | `integrationError` → `HopcastIntegrationError` | `integrationError` → `HopcastIntegrationException` |
| Runtime permissions to request | `missingPermissions()`, `requestPermissions()` | — (system prompts) | `getMissingPermissions()` |
| Links in use (diagnostics) | `offlineTransport()` (`bluetoothAndWifi` = automatic) | `offlineTransport` | same |
| Bluetooth cap | `build(bluetoothMaxFileBytes:)` | `setBluetoothMaxFileBytes` | same |
| Background Wi-Fi fetch | `build(backgroundWifiUpgrade:)` (iOS only) | `setBackgroundWifiUpgrade` | — |
| Background sharing | `build(keepSharingInBackground:)` (Android only) | Info.plist background modes | `connectedDevice` foreground service |
| Peers + capabilities | `peers` stream, `peerInfo()` → `HopcastPeerInfo` (`canUpgradeToWifi`, `alias`) | `PeerLinksListener`, `peerInfo(endpointId:)` | same |
| Connected now | `connectedPeers()` | `connectedPeers` | same |
| Typed send | `trySendFiles()` → `HopcastSendFilesResult` | `trySendFiles` → `SendFilesResult` | same |
| Refusals | `HopcastSendRefusalReason` `notReady`, `sourceUnreadable`, `noConnectedRecipient`, `tooLargeForBluetooth` | `SendRefusalReason` | same (`UPPER_SNAKE`) |
| Cancel | `cancelTransfer()` | `cancelTransfer(transferId:)` | same |
| Small messages | `sendBytes()`, `appBytes` | `sendBytes`, `setOnAppBytesReceivedListener` | same |
| Receiver: payload waits for Wi-Fi | `pendingPayloads` → `HopcastPendingPayload` | `PendingPayloadListener.onPendingPayload` | same |
| Sender: send waits for Wi-Fi | `outgoingPendingPayloads` → `HopcastOutgoingPendingPayload` | `onOutgoingPendingPayload` | same |
| States | `stateChanged` events, `HopcastTransferState` | `onTransferStateChanged`, `TransferState` | same |
| Failure reasons | `HopcastTransferErrorReason` (`errorReason`, incl. `tooLargeForBluetooth`) | `TransferErrorReason` | same (+ `STALLED`) |

Wire values on the platform channels use the Swift case names on both
platforms (`tooLargeForBluetooth`, `connectionTimeout`…).

## Integration requirements (checked by `build()`)

| iOS (`Info.plist`) | Android |
|---|---|
| `NSBluetoothAlwaysUsageDescription` (non-empty) | device API level ≥ 26 |
| `UIBackgroundModes` = `bluetooth-central` + `bluetooth-peripheral` | the SDK's merged manifest permissions (do not remove them) |
| `NSLocalNetworkUsageDescription` (non-empty) | a `<service>` with `android:foregroundServiceType="connectedDevice"` (e.g. `fr.hopcast.sdk.service.HopcastService`) |
| `NSBonjourServices` = `_<serviceId>._tcp` | runtime permissions: not an integration error, see `missingPermissions()` |

Details and copy-paste snippets: [integration.md](integration.md).

## Limits

- Files over Bluetooth: **256 KiB per send** (sum of the files) by default,
  0…2 MiB with `bluetoothMaxFileBytes`; effective cap = smaller of both sides
  (`HopcastPeerInfo.maxFileBytes`). 7–20 s per 256 KiB. End-to-end padding
  added by the app counts.
- iPhone ↔ Android: **no Wi-Fi**, larger files are refused with
  `tooLargeForBluetooth`.
- `sendBytes`: ≤ 24 000 bytes. 8 simultaneous Bluetooth links. A send waiting
  for Wi-Fi lives 10 min (`connectionTimeout` at expiry).
- iOS: no sustained peer-to-peer Wi-Fi in the background (only a ~25 s window on
  a Bluetooth wake). A force-quit app is not relaunched by Bluetooth until the
  user opens it.
- Android: API 26–28 is Bluetooth only (`canUpgradeToWifi == false`);
  background operation needs the `connectedDevice` foreground service started
  from a visible activity and `keepSharingInBackground: true`. Swiping the task
  away stops `HopcastService`.
- The Bluetooth link is not encrypted (protocol v1); Wi-Fi Direct / Aware frames
  carry no TLS. Encrypt private content end to end.
- Android advertisements use the Bluetooth SIG test company ID `0xFFFF`
  (provisional, native SDK).

## Migrating from 0.4.x

1. Bump the git `ref` to `0.6.0`. The 0.4.x Dart API still compiles; deprecated
   (warnings): `sendFiles` → `trySendFiles`, `HopcastTransferEvent.reason` /
   `HopcastTransferOutcome.reason` → `errorReason`.
2. **Add the requirements above.** iOS: the `Info.plist` entries (0.4.x only
   needed the local network ones). Android: declare the `connectedDevice`
   foreground service and raise the app `minSdk` to 26. Without them nothing
   starts: check with `buildOrThrow()`.
3. **0.6.0 phones do not see 0.4.x phones** (0.4.x: MultipeerConnectivity on
   iOS, Nearby Connections on Android). During a mixed-version rollout only, use
   the deprecated escape hatch `build(offlineTransport: …)`:
   `HopcastOfflineTransport.iosNetworkAndMultipeer` (or `iosMultipeer`, plus
   `_<serviceId>._udp` in `NSBonjourServices`) on iPhones,
   `HopcastOfflineTransport.androidNearby` on Android phones. These values give
   up Bluetooth (no background, no iPhone ↔ Android). Remove the option once
   every phone runs 0.6.0.
4. **Android dependency resolution**: the AAR comes from
   `https://raw.githubusercontent.com/Hopcast/hopcast-sdk-android/main/maven`
   (injected by the plugin). The merged manifest gains
   `FOREGROUND_SERVICE_CONNECTED_DEVICE`, `CHANGE_NETWORK_STATE` and optional
   `uses-feature` entries; apps targeting API 34+ declare the `connectedDevice`
   foreground service use in the Play Console.
5. **Rejected invitations**: the sender now gets, for that recipient,
   `stateChanged(failed)` + `transferFailed` with
   `errorReason == invitationRejected` (0.4.x: cancelled). A recipient leaving
   mid-send always gets `failed` + `peerDisconnected`. Update UI code that
   treated "cancelled" as "rejected"; `wasRejected` already follows.
6. Prefer `trySendFiles` and handle `tooLargeForBluetooth`; read
   `peer.info?.maxFileBytes` / `canUpgradeToWifi` before sending media. Show
   `peer.label`.
7. Follow the per-recipient outcome of a `trySendFiles` send with
   `stateChanged` (`finished` / `cancelled` / `failed`). The
   `bulkStarted` / `bulkFinished` bracket remains for `sendFiles` only.
8. Plugin enums may gain values in minor releases: unknown wire values parse to
   `unknown` (or `null` for `HopcastOfflineTransport.parse` and links), so keep
   a fallback branch in your `switch` statements.
