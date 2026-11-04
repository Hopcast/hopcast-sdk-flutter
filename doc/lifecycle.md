# Lifecycle & best practices

## Build once, idempotently

`build()` creates a single native instance per process. Calling it again is a
no-op until you `release()`. It's safe to call `build()` on every app start —
wire it into your bootstrap.

```dart
await hopcast.buildOrThrow(deviceId: myUniqueName, serviceId: 'myapp');
if ((await hopcast.missingPermissions()).isNotEmpty) {
  await hopcast.requestPermissions();
}
if (!await hopcast.isProvisioned()) {
  await hopcast.provision(sdkKey: 'pk_live_…', userId: user.id);
}
await hopcast.startSharing();
```

`build()` also checks the integration requirements: use `buildOrThrow()` (or
read `integrationError()`) so that a missing `Info.plist` / manifest entry fails
loudly in development instead of a silent "nobody around".

## iOS: early build on launch

iOS relaunches a terminated app **in the background** for a Bluetooth event
(CoreBluetooth state restoration), and HopcastKit must then be built during
launch — before Dart runs (with the UIScene / implicit-engine templates Dart may
not run at all in such a launch). Since 0.6.0 the plugin handles it
natively:

- each successful Dart `build()` (integration complete) persists its
  configuration in `UserDefaults`; `startSharing()` / `stopSharing()` persist the
  sharing intent; `release()` forgets both;
- on every launch, at `UIApplicationDidFinishLaunchingNotification` (and at
  plugin registration), the plugin rebuilds the SDK from that configuration,
  registers its listeners and, if sharing was on and the device is provisioned,
  starts sharing;
- `pendingPayloads` notices and transfer invitations received before Dart
  listens are kept (up to 32 each) and replayed to the first listener;
- the later Dart `build()` with the same configuration is a no-op; with a
  different one (e.g. a new `serviceId` after an app update) the plugin
  rebuilds with the Dart configuration.

Consequences: on a normal launch the SDK may already be built — and sharing
already started — before your Dart bootstrap; keep calling `build()` as usual.
Call `release()` only when the user really leaves the feature (e.g. logs out),
otherwise the next background relaunch is not handled. To opt out, set the
`Info.plist` key `HopcastEarlyBuild` to `NO`. A host app may also call
`HopcastEarlyBuild.runIfNeeded()` itself at the top of
`application(_:didFinishLaunchingWithOptions:)` (idempotent). Android needs no
equivalent: background operation relies on the `connectedDevice` foreground
service.

## Provision once, right after login

`provision()` is the one call that needs connectivity — do it right after your
app's first login, when the device is guaranteed online. The identity is stored
in the platform secure store and survives restarts and airplane mode; there is
no re-enrollment on later launches (guard with `isProvisioned()`). Until it has
succeeded once, **every D2D call is a native no-op** — a common "nothing
happens" cause. If `provision` fails (offline, rejected key), keep the app
usable and retry on the next launch or connectivity change.

To switch the enrolled user or rotate the tenant key, clear then re-provision:

```dart
await hopcast.clearIdentity();
await hopcast.provision(sdkKey: newKey, userId: newUser.id);
```

## Pick a stable `deviceId`

`deviceId` is what peers see and, if you build a trust policy, the key you match
on. Generate it once and persist it (e.g. an "Adjective + Animal" friendly name,
as the demo does). Don't regenerate it on every launch.

## `endpointId` is volatile

`HopcastNeighbor.endpointId` is only valid for the current discovery session and
changes between sessions. **Never persist it.** Always resolve it from the latest
`neighbors` / `peers` snapshot immediately before calling `trySendFiles`:

```dart
final peers = await hopcast.peers.first;          // or your cached last snapshot
final ids = peers.where(isSelected).map((p) => p.endpointId).toList();
final r = await hopcast.trySendFiles(endpointIds: ids, filePaths: paths);
```

## Subscribe before you share

Attach your `neighbors` and `transferEvents` listeners **before** `startSharing()`
so you don't miss early events. Late subscribers to `neighbors` still get the last
snapshot replayed, but transfer events are not buffered (iOS exception:
invitations and pending payloads received before the very first listener, see
above).

## Bluetooth cap and Wi-Fi

Messages and files up to the Bluetooth cap (256 KiB by default) ride Bluetooth;
larger files need Wi-Fi between phones of the same platform and are refused
between iPhone and Android. Read `peer.info?.maxFileBytes` and
`canUpgradeToWifi` before sending media and decide (recompress, wait, give up).
On Android check `isWifiEnabled()` before a large send and make sure
`missingPermissions()` is empty (`NEARBY_WIFI_DEVICES` on Android 13+).

## Background

iOS keeps Bluetooth running in the background thanks to the `Info.plist`
background modes. Android stops advertising/discovery in the background unless
you build with `keepSharingInBackground: true` and start the `connectedDevice`
foreground service.

## Approve incoming transfers (MANUAL policy)

Every incoming transfer arrives as an `invitation` event; nothing is received
until you call `acceptTransfer` (or `rejectTransfer`). Build your policy on top —
the demo shows allow/block lists plus an "everyone / ask each time" mode.

```dart
hopcast.transferEvents
    .where((e) => e.isInvitation)
    .listen((e) async {
  final id = e.transferId!;
  if (await myPolicy.isBlocked(e.senderName!)) {
    await hopcast.rejectTransfer(id);
  } else {
    await hopcast.acceptTransfer(id);
  }
});
```

## Collect received files

On `fileCompleted` (receiver), `localPath` is the absolute path of the file in
the SDK inbox. Move/copy it into your own storage promptly; the inbox is a cache.

## Release when done

Call `release()` when the sharing feature closes (or the user logs out). It stops
sharing, removes listeners and frees native resources. `build()` again to reuse.

```dart
@override
void dispose() {
  _neighborsSub.cancel();
  _transfersSub.cancel();
  hopcast.release();
  super.dispose();
}
```
