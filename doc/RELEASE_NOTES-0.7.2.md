# hopcast_flutter 0.7.2 — release notes

*2026-12-03 · previous release: 0.6.0. French version:
[`RELEASE_NOTES-0.7.2.fr.md`](RELEASE_NOTES-0.7.2.fr.md).*

Native cores: iOS **HopcastKit 0.7.2** (was 0.6.0), Android
**`fr.hopcast:sdk-hopcast-android:0.7.2`** (was 0.6.0).

## Highlights

- **Sending to a nearby device that is not connected yet now works, on both
  platforms.** Apps take their recipients from the discovery list (`peers` /
  `neighbors`). The native SDK now connects to a recipient that is discovered
  but not linked yet by itself: `trySendFiles` returns `started` and the
  transfer starts as soon as the link is up.
- **Bounded wait, typed outcome.** The SDK waits at most **25 s** for the links
  it opens. A recipient still not linked then fails alone, through the usual
  transfer events: `transferFailed` with
  `HopcastTransferErrorReason.connectionTimeout`, then `stateChanged(failed)`.
  The other recipients are served normally.
- **No need to invite before sending.** `inviteNeighbors` stays available (to
  warm a link up so the send starts at once, or before `sendBytes`, which only
  reaches connected neighbours) but is no longer required for files.
- **SDK key revocation kill switch.** When the tenant revokes its SDK key in
  the Hopcast console, the native SDK shuts down for good. New in Dart:
  `sdkDisabled` (stream, emitted once), `isDisabled()`,
  `HopcastIdentityError.sdkDisabled`. See below.

## Behaviour change in detail

| Recipient at the time of the call | 0.6.0 | 0.7.2 |
|---|---|---|
| Connected | sent | sent (unchanged) |
| Discovered, not connected | iOS: the bridge invited it and waited up to ~25 s before calling the SDK; Android: `refused(noConnectedRecipient)` if no recipient was connected, silently skipped otherwise | the SDK connects to it; `started`; sent once linked (≤ 25 s), else `transferFailed(connectionTimeout)` + `failed` for that recipient |
| Unknown id (never discovered, or lost) | skipped; `refused(noConnectedRecipient)` if nothing else | unchanged |

- With several recipients, the invitation leaves **once, for all of them**,
  when every recipient that was not linked is linked (or when the 25 s are
  over): files are sent to all recipients in parallel.
- Immediate refusals are unchanged: `notReady`, `sourceUnreadable`, and
  `tooLargeForBluetooth` for recipients that are **already connected**. A
  recipient not linked yet is checked once linked: if it can only be reached
  over Bluetooth and the files exceed its cap, it fails alone with
  `transferFailed(tooLargeForBluetooth)`.
- `cancelTransfer` during the wait reports only `stateChanged(cancelled)`. A
  source file deleted during the wait ends the transfer with
  `transferFailed(sourceUnreadable)`.
- iOS bridge: `trySendFiles` now calls the native SDK directly; the 0.6.0
  invite-and-poll workaround is removed (it would have doubled the wait). The
  call resolves at once on both platforms.
- The deprecated `sendFiles` keeps its behaviour and its
  `bulkStarted … bulkFinished` bracket.

## SDK key revocation (kill switch)

When the tenant revokes its SDK key, the token refresh answers
`403 {"error":"sdk key revoked"}` and the native SDK shuts down for good: no
cloud session, no device-to-device, no reporting; every call becomes a silent
no-op, the credentials are purged, the local reporting queue is kept.

```dart
hopcast.sdkDisabled.listen((reason) {
  // Emitted once (HopcastSdkDisabledReason.sdkKeyRevoked). Log it or hide the
  // sharing features; nothing else to do.
});
if (await hopcast.isDisabled()) { /* already disabled at this launch */ }

// At every launch while not provisioned. No network call when disabled for
// the same key; the new key of a new build brings the SDK back.
if (!await hopcast.isProvisioned()) {
  await hopcast.provision(sdkKey: kHopcastSdkKey, userId: user.id);
  // throws HopcastIdentityException(error: HopcastIdentityError.sdkDisabled)
  // with the revoked key
}
```

- A notification fired before Dart listens is kept natively and replayed to
  the first listener. At a later launch the SDK starts already disabled and
  nothing is emitted: read `isDisabled()` (Android: after `build`).
- **Detection latency.** The SDK does not poll the key. It meets the
  revocation on a token refresh: on a `401` (reporting flush, cloud session)
  and **at SDK start and whenever connectivity returns, if the stored JWT is
  already expired** (one attempt, silent on network failure). With 24 h JWTs, a
  revoked phone that touches the network at least once is shut down **within
  about 24 h, offline device-to-device included**. A phone that never gets
  network again keeps its offline engine.

## What to do when upgrading from 0.6.0

1. Bump the dependency to `ref: 0.7.2`. The 0.6.0 Dart API is unchanged; no new
   `Info.plist` key, manifest entry or permission.
2. If your app invited neighbours and waited before calling `trySendFiles`, you
   can drop that code (it keeps working).
3. `noConnectedRecipient` no longer fires for discovered peers: keep handling
   it for unknown / lost ids, remove any "invite, then retry" path built on it.
4. **Handle `transferFailed(connectionTimeout)` per recipient** (no link within
   25 s): show the failure and offer a retry. Do not read `isStarted` as "the
   peer is connected": the transfer may still be waiting for the link.
5. A mixed send (connected + not-yet-linked recipients) can delay the connected
   ones by up to 25 s. If that matters, send in separate calls.
6. Optionally listen to `sdkDisabled` / check `isDisabled()` (kill switch).

## Compatibility

- Wire protocol unchanged: 0.7.2 phones exchange files and messages with 0.6.0
  phones. The send fix is on the sender side: a 0.6.0 sender keeps the old
  behaviour.
- Same integration requirements as 0.6.0 (iOS 15+, Android API 26+, the
  `Info.plist` entries and the `connectedDevice` foreground service).
- **Watch Together** (native 0.7.x) is **not exposed** by the Flutter plugin:
  it stays off.

## Known limits

- While the SDK waits for a recipient's link, the other recipients of the same
  send wait too (at most 25 s).
- A connection attempt that fails early is not retried within the 25 s; the
  recipient fails at the end of the wait.
- The 0.6.0 limits still apply ([RELEASE_NOTES-0.6.0.md](RELEASE_NOTES-0.6.0.md#limits)).
