# Snippets

Short, copy-paste recipes. See [`example/`](../example/) for the whole flow.

## Bootstrap (build → permissions → provision → share)

```dart
final hopcast = HopcastFlutter.instance;

try {
  // No transport to choose; checks Info.plist / manifest requirements.
  await hopcast.buildOrThrow(deviceId: myUniqueName, serviceId: 'myapp');
} on HopcastIntegrationException catch (e) {
  // Build problem (missing Info.plist key, connectedDevice service…).
  for (final r in e.missing) {
    log('Hopcast requirement missing: $r');
  }
  return;
}
if ((await hopcast.missingPermissions()).isNotEmpty &&
    !await hopcast.requestPermissions()) {
  // Inform the user: nearby sharing can't start.
  return;
}

// One-time online enrollment; the SDK is inert until it succeeds once.
if (!await hopcast.isProvisioned()) {
  try {
    await hopcast.provision(sdkKey: 'pk_live_…', userId: user.id);
  } on PlatformException catch (e) {
    // Offline or rejected: retry later (e.g. next launch, once online).
    log('provision failed: ${e.message}');
  }
}

await hopcast.startSharing();
```

## Discover nearby devices

```dart
final sub = hopcast.neighbors.listen((peers) {
  // Full snapshot on every change. Empty = nobody in range.
  for (final p in peers) {
    print('${p.displayName}  (${p.endpointId})');
  }
});
```

## Send files to selected peers, with progress (0.6.0)

```dart
final ids = selectedPeers.map((p) => p.endpointId).toList(); // resolve fresh!
final r = await hopcast.trySendFiles(
  endpointIds: ids,
  filePaths: ['/path/a.bin', '/path/b.jpg'],
  metadata: 'My caption',
);
if (r.isRefused) {
  // Nothing was created, no event will follow. The app decides.
  switch (r.refusalReason!) {
    case HopcastSendRefusalReason.tooLargeForBluetooth:
      // Bluetooth-only peer (e.g. iPhone <-> Android): shrink under the cap.
      final cap = (await hopcast.peerInfo(ids.first))?.maxFileBytes;
      print('Recompress under $cap bytes, or give up');
      break;
    default:
      print('Not sent: ${r.refusalReason!.name}');
  }
  return;
}

final transferId = r.transferId!;
hopcast.transferEvents
    .where((e) => !e.isReceiver && e.transferId == transferId)
    .listen((e) {
  switch (e.type) {
    case HopcastTransferType.transferProgress:
      final pct = ((e.progressFraction ?? 0) * 100).round();
      print('Sending to ${e.peerName}: $pct%');
      break;
    case HopcastTransferType.transferFailed:
      // invitationRejected, connectionTimeout, tooLargeForBluetooth (Wi-Fi off/lost)…
      print('${e.peerName}: ${e.errorReason?.name}');
      break;
    case HopcastTransferType.stateChanged:
      if (e.isTerminalState) print('${e.peerName}: ${e.state!.name}');
      break;
    default:
      break;
  }
});

// Above the Bluetooth cap with a same-platform peer: the send waits for Wi-Fi.
hopcast.outgoingPendingPayloads
    .where((p) => p.transferId == transferId)
    .listen((p) => print('Waiting for Wi-Fi with ${p.recipient.displayName} '
        '(${p.upgrade.name}, until ${p.expiresAt})'));

// Changed your mind (e.g. the content already reached its destination):
await hopcast.cancelTransfer(transferId); // then only stateChanged(cancelled)
```

## Peers and their capabilities (0.6.0)

```dart
hopcast.peers.listen((peers) {
  for (final p in peers) {
    final info = p.info; // null before the first Bluetooth HELLO
    print('${p.label} ${p.platform.name} '
        'links=${info?.links.map((l) => l.name)} max=${info?.maxFileBytes} '
        'wifiLater=${info?.canUpgradeToWifi}');
    // Decide before sending a 2 MB photo:
    if (info != null && info.wouldBeRefused(2000000)) {
      // iPhone <-> Android: recompress under info.maxFileBytes first.
    }
  }
});
```

## Small messages (0.6.0)

```dart
hopcast.appBytes.listen((m) => print('${m.from.displayName}: ${utf8.decode(m.bytes)}'));
await hopcast.sendBytes(
  endpointIds: [peer.endpointId],
  bytes: Uint8List.fromList(utf8.encode('hello')), // ≤ 24 000 bytes
);
```

## Receive: approve invitations and collect files

```dart
hopcast.transferEvents.where((e) => e.isReceiver).listen((e) async {
  switch (e.type) {
    case HopcastTransferType.invitation:
      final id = e.transferId!;
      final accept = await askUser(e.senderName, e.fileCount, e.totalBytes);
      accept ? await hopcast.acceptTransfer(id) : await hopcast.rejectTransfer(id);
      break;
    case HopcastTransferType.fileCompleted:
      final path = e.localPath!;   // absolute path in the SDK inbox
      // move/copy `path` into your own storage
      break;
    default:
      break;
  }
});
```

## Minimal trust policy (blocked / allowed / ask)

```dart
Future<void> onInvitation(HopcastTransferEvent e) async {
  final id = e.transferId!, sender = e.senderName ?? 'Unknown';
  if (await trust.isBlocked(sender)) return hopcast.rejectTransfer(id);
  if (await trust.isAllowed(sender)) return hopcast.acceptTransfer(id);
  // Unknown device → your mode: accept everyone, or prompt.
  final decision = await promptUser(sender);
  decision ? await hopcast.acceptTransfer(id) : await hopcast.rejectTransfer(id);
}
```

## Teardown

```dart
await sub.cancel();
await hopcast.stopSharing();
await hopcast.release();
```

## Online mode (hybrid)

```dart
await hopcast.build(
  deviceId: 'My-Phone',
  serviceId: 'myapp',
  mode: HopcastMode.hybrid,
  onlineConfig: const HopcastOnlineConfig(),
);
hopcast.onlineEvents.listen((e) {
  switch (e.type) {
    case HopcastOnlineEventType.cloudReady:
      print('cloud ready as ${e.deviceUuid}');
      break;
    case HopcastOnlineEventType.filesToBeDownloaded:
      print('backend wants ${e.fileIds}');
      break;
    default:
      break;
  }
});
hopcast.transferHandoffs.listen((h) =>
    print('instruction ${h.instructionId}: ${h.status.name}, ${h.bytesTotal} B'));
await hopcast.enableOnlineMode();
```

## Typed provisioning errors

```dart
try {
  await hopcast.provision(sdkKey: 'pk_live_YOUR_KEY', userId: user.id);
} on HopcastIdentityException catch (e) {
  if (e.error == HopcastIdentityError.server) print('HTTP ${e.statusCode}');
}
```
