# Platform notes

The Dart API is identical on both platforms, and both run the same automatic
mode (Bluetooth LE + peer-to-peer Wi-Fi), but the Wi-Fi technologies and the OS
rules differ. This page documents the platform-specific behaviour you can
observe from your app. French version: [platform_notes.fr.md](platform_notes.fr.md).

---

## Provisioned identity (both platforms)

The device identity created by `provision()` is stored in the platform secure
store. It survives app restarts and airplane mode — one identity per phone,
no re-enrollment on later launches. While unprovisioned the SDK is inert:
every D2D call silently does nothing. Check `isProvisioned()` when "nothing
happens". Exchange reporting is fully automatic — no Dart-side work is needed.

---

## Integration requirements (both platforms) — 0.6.0

The SDK never degrades silently: a missing `Info.plist` entry (iOS) or manifest
item / API level (Android) keeps the engine off and is reported by
`integrationError()` / `buildOrThrow()` with every missing item
([integration.md §R](integration.md#r-requirements-checked-by-build-summary)).

---

## Links and cross-platform (iPhone ↔ Android) — 0.6.0

There is no transport to choose: the SDK picks the link per peer and per send.

| Pair | Discovery, `sendBytes`, files ≤ cap | Larger files |
|---|---|---|
| iPhone ↔ iPhone | Bluetooth LE (Wi-Fi when a channel is open) | Wi-Fi (Network.framework / AWDL): the send waits for Wi-Fi, the peer is woken over Bluetooth |
| Android ↔ Android (API 29+) | Bluetooth LE (Wi-Fi when a channel is open) | Wi-Fi Direct (Wi-Fi Aware fallback), negotiated over Bluetooth, no user dialog |
| iPhone ↔ Android | Bluetooth LE only | **refused** with `tooLargeForBluetooth` (no Wi-Fi between iPhone and Android) |

**The SDK proposes, the app decides.** The Bluetooth cap (256 KiB per send by
default, sum of the files, configurable 0…2 MiB with `bluetoothMaxFileBytes`,
effective = min of both sides) is reported per peer by `peers` /
`peerInfo().maxFileBytes`, and `canUpgradeToWifi` says what happens above it:

- `true` (same platform, Wi-Fi possible): `trySendFiles` starts and the send
  **waits for Wi-Fi** — the sender gets `outgoingPendingPayloads`, the receiver
  `pendingPayloads`; the file leaves when the Wi-Fi channel opens (≤ 10 min,
  then `connectionTimeout`). If Wi-Fi becomes impossible meanwhile (recipient's
  Wi-Fi off, Wi-Fi lost): `transferFailed(tooLargeForBluetooth)`.
- `false` (iPhone ↔ Android, Wi-Fi off, Android API < 29): `trySendFiles` is
  refused with `HopcastSendRefusalReason.tooLargeForBluetooth` — nothing is
  created and no event follows. Compress the media under the cap, send to the
  other recipients only, or give up: that is the app's call.

If you encrypt and pad end to end, size the plaintext so that the **padded
ciphertext** stays under the cap. 256 KiB take 7–20 s over Bluetooth.

The Bluetooth link is not encrypted (protocol v1); Network.framework uses
TLS-PSK; Wi-Fi Direct / Aware frames are not TLS-protected. Encrypt private
content end to end in the app.

**Display name.** In online / hybrid mode a phone advertises its backend device
id: show `HopcastPeer.label` (`alias ?? displayName`). When a peer's app is
relaunched, its stale entry disappears within ~3 s.

There is no Android access point → iPhone Wi-Fi path: it is not part of the
native public API.

### iOS background relaunch (Bluetooth)

iOS relaunches a terminated app in the background for a Bluetooth event
(CoreBluetooth state restoration; not after a force-quit by the user), and
HopcastKit must then be built during launch. **The plugin does it natively**
(0.6.0): on every launch it rebuilds the SDK from the configuration of the
last successful Dart `build()` before Dart runs, restarts sharing if it was on
and the device is provisioned, and keeps the `pendingPayloads` notices and
transfer invitations received before Dart listens, replaying them to the first
listener. Details and opt-out: [lifecycle.md](lifecycle.md#ios-early-build-on-launch).

---

## iOS

### Background behaviour

| App state | Bluetooth (discovery, links, `sendBytes`, files ≤ cap) | Peer-to-peer Wi-Fi | Large incoming file |
|---|---|---|---|
| Foreground | yes | yes | received over Wi-Fi |
| Background / screen locked | yes (slower discovery) | no sustained Wi-Fi; a ~25 s window on a Bluetooth wake (`backgroundWifiUpgrade`, default on) | `pendingPayloads` once (post a notification); fetched in the window or back in the foreground |
| Terminated by the system | yes: relaunched in the background by Bluetooth (early build) | as background | as background |
| Force-quit by the user | no, until the user opens the app | no | no |

Timers do not run while suspended: resend your own unacknowledged messages on
`peers` changes / on foreground, never only on a timer.

### First send to a new peer

`trySendFiles` returns at once on both platforms. In the automatic mode
neighbours are linked over Bluetooth by themselves; a recipient that is
discovered but not linked yet (or, with a deprecated migration transport such
as `iosMultipeer` / `iosNetworkAndMultipeer`, any recipient not connected yet)
is connected **by the native SDK itself** since 0.7.2 (native 0.7.2, iOS and
Android alike): the send is `started` and waits for the link, at most 25 s for
all recipients of the call together; a recipient still not linked then fails
alone with `transferFailed(connectionTimeout)` + `failed`, the others are
served. `noConnectedRecipient` is only returned when no recipient is connected
or known (unknown / lost `endpointId`s). No need to call `inviteNeighbors`
before sending; it remains useful to warm a link up ahead of time. Up to 0.6.0
the iOS bridge invited and waited (~25 s) itself before calling the SDK; that
workaround is gone. The deprecated `sendFiles` still returns its bulk id
immediately and connects in the background.

### Bulk events

The `bulkStarted … bulkFinished` bracket is delivered on both platforms:
`bulkStarted` right after the (deprecated) `sendFiles`, `bulkFinished` once every recipient
reaches a terminal state (at the latest ~90 s after a stalled send), carrying
the per-peer `outcomes`.

### Repeated `startSharing()`

Calling `startSharing()` again at any time is safe and refreshes discovery —
e.g. when the user reopens your sharing screen.

### `requestPermissions` / `missingPermissions` / `isWifiEnabled`

iOS exposes no API to explicitly request the Bluetooth / "Local Network"
permissions or to read the Wi-Fi state: `requestPermissions()` and
`isWifiEnabled()` return best-effort `true`, `missingPermissions()` is empty.
The prompts are shown by the system on first use (first `startSharing()`).

### Received files location

Received files land in
`<Application Support>/hopcast_inbox/…`; that absolute path is what
`fileCompleted.localPath` reports. Move/copy them out promptly if you want them
elsewhere.

---

## Android

### Binary AAR — do not re-process

The AAR ships already correctly configured. Do **not** re-process it (strip,
shrink, or repackage): doing so can break the SDK and badly regress D2D
throughput. Integrate it as-is. Your app's own R8 pass is fine: the AAR's
consumer rules cover it, no Hopcast rule is needed in your app.

### Foreground service and background

`build()` requires a `connectedDevice` foreground service declared in your
manifest (the SDK's `HopcastService` or your own). Discovery + advertising run
while the app is in the foreground and stop in the background unless you build
with `keepSharingInBackground: true` **and** start that service from a visible
activity once the Bluetooth permissions are granted. Swiping the task away
stops `HopcastService`. API 26–28: Bluetooth only (`canUpgradeToWifi` is
`false`).

### Wi-Fi Direct and Wi-Fi state

Large files between Android phones go over Wi-Fi Direct (Wi-Fi Aware as
fallback), negotiated over Bluetooth, without a system dialog (API 29+). The
receiver needs Wi-Fi on: otherwise the sender gets
`transferFailed(tooLargeForBluetooth)`. `isWifiEnabled()` lets the app nudge the
user. With the Wi-Fi hotspot (tethering) on, Wi-Fi Direct may be unavailable.

### `autoDisconnectAfterTransfer`

Only effective with the deprecated `androidNearby` migration transport (one
Nearby link at a time, released after each send by default). The automatic mode
keeps its Bluetooth links (up to 8) and brings Wi-Fi up per large send.

### Sharing follows the app lifecycle

Discovery + advertising run continuously while the app is in the foreground
and stop in the background (releasing Bluetooth/Wi-Fi) unless
`keepSharingInBackground` is set (see above). Calling `startSharing()` again at
any time is safe.

### Received files location

Received files land in `filesDir/hopcast_inbox/…`; that absolute path is what
`fileCompleted.localPath` reports.

---

## Transport & performance (both platforms)

- Discovery, wake-up, messages and files up to the Bluetooth cap ride
  Bluetooth LE (256 KiB in 7–20 s); larger files ride peer-to-peer Wi-Fi
  between phones of the same platform, switched on by the SDK.
- Large files need Wi-Fi on both devices (Android); otherwise they are refused
  or fail with `tooLargeForBluetooth`.
- Up to 8 simultaneous Bluetooth links; a send waiting for Wi-Fi is kept 10 min.

## Online mode (both platforms)

- Exposed API = the common denominator of the two native SDKs (iOS naming).
  Android-only extras of the native SDK are **not** exposed: the extra
  `TransferHandoff` fields (`sessionId`, `peerDeviceId`, `startedAt`,
  `completedAt`), the legacy single handoff listener (every transfer, incl.
  user-triggered), `provision(context, …)` before build, auto-sync /
  `ContentProvider`, `NeighborArrivalListener`, Wi-Fi state listener, trust
  store and `sessionId`, `activeTransfers`, `isTransferInProgress`,
  `disconnect` and `runProtocolSelfCheck()`: the iOS SDK has no equivalent, so
  the plugin does not expose them. Since 0.6.0 both SDKs share `connectedPeers`
  and the app-bytes channel (`sendBytes` / `appBytes`), which are exposed;
  Android's `getMissingPermissions()` is exposed as `missingPermissions()`
  (empty on iOS).
- Don't `declareNeed` while one of your own sends is still running
  (wait for its `bulkFinished`): the orchestrated delivery would compete for
  the single D2D link. On Android, SDK 0.5.2 queues orchestrated sends per peer
  and never tears down a link still in use, but sequencing them in the app
  keeps the behaviour predictable on both platforms.
- `transferHandoffs` only carries orchestrated transfers (`instructionId` is
  always set), on both platforms.
- In online / hybrid mode the SDK advertises its backend `deviceUuid` to peers
  instead of `deviceId` (which travels as `HopcastPeerInfo.alias`; show
  `HopcastPeer.label`). On iOS the advertised name is fixed at `build()` time
  (before provisioning it is a per-install UUID): if you build before the first
  `provision`, `release()` + `build()` once afterwards so peers see the
  `device_id`. Android resolves it lazily.
- **Android:** while online mode is enabled the bridge keeps the radios on when
  the app goes to background (instead of stopping sharing); in `onlineOnly`
  the app lifecycle does not drive sharing at all.
- `HopcastOnlineConfig.isSecondaryFcm` defaults to `true` in Dart on both
  platforms (the native Android default is `false`), matching the usual
  `firebase_messaging` setup.
