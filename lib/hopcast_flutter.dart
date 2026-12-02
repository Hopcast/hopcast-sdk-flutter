/// Hopcast device-to-device (D2D) file sharing for Flutter.
///
/// AirDrop-style peer-to-peer file sharing between nearby phones. Discovery and
/// transfers are fully **offline** (no server in the data path), but the SDK
/// requires a **one-time online enrollment** ([HopcastFlutter.provision]) that
/// registers the device against the Hopcast backend; exchange reports are then
/// queued locally and uploaded opportunistically when connectivity returns. The
/// proprietary core ships as hardened binaries (an Android AAR resolved from
/// Maven, an iOS XCFramework vendored in this package); this Dart layer is only a thin, typed
/// facade over the platform channels.
///
/// See [HopcastFlutter] for the public API.
library hopcast_flutter;

import 'dart:async';

import 'package:flutter/services.dart';

import 'src/hopcast_identity_exception.dart';
import 'src/hopcast_integration.dart';
import 'src/hopcast_neighbor.dart';
import 'src/hopcast_offline_transport.dart';
import 'src/hopcast_online.dart';
import 'src/hopcast_peer.dart';
import 'src/hopcast_sdk_disabled.dart';
import 'src/hopcast_send.dart';
import 'src/hopcast_transfer_event.dart';
import 'src/hopcast_transfer_handoff.dart';

export 'src/hopcast_identity_exception.dart';
export 'src/hopcast_integration.dart';
export 'src/hopcast_neighbor.dart';
export 'src/hopcast_offline_transport.dart';
export 'src/hopcast_online.dart';
export 'src/hopcast_peer.dart';
export 'src/hopcast_sdk_disabled.dart';
export 'src/hopcast_send.dart';
export 'src/hopcast_transfer_event.dart';
export 'src/hopcast_transfer_handoff.dart';

/// Version of this package.
const String kHopcastFlutterVersion = '0.7.2';

/// Default Bluetooth file cap of the native SDKs (256 KiB, sum of the files
/// of one send). See [HopcastFlutter.build] `bluetoothMaxFileBytes`.
const int kHopcastDefaultBluetoothMaxFileBytes = 262144;

/// Upper bound accepted by the native SDKs for `bluetoothMaxFileBytes` (2 MiB).
const int kHopcastMaxBluetoothMaxFileBytes = 2097152;

/// Largest payload accepted by [HopcastFlutter.sendBytes].
const int kHopcastMaxAppBytes = 24000;

/// Default discovery service id. **Override it** with a value unique to your
/// app (see [HopcastFlutter.build]) — on iOS `_<serviceId>._tcp` must be listed
/// in `NSBonjourServices` in your `Info.plist`.
const String kHopcastDefaultServiceId = 'hopcast';

/// Thin, typed Dart facade over the native Hopcast SDK (Android + iOS).
///
/// All proprietary logic lives in the bundled, pre-hardened binaries; this class
/// only marshals calls and events across the platform channels:
///
/// * `MethodChannel("hopcast/methods")`
/// * `EventChannel("hopcast/neighbors")` — full neighbour snapshots
/// * `EventChannel("hopcast/transfers")` — typed transfer lifecycle events
/// * `EventChannel("hopcast/online")` — online-mode events (cloud session…)
/// * `EventChannel("hopcast/handoffs")` — orchestrated transfer handoffs
/// * `EventChannel("hopcast/peers")` — neighbour snapshots with capabilities
/// * `EventChannel("hopcast/appBytes")` — small app messages ([sendBytes])
/// * `EventChannel("hopcast/pendingPayloads")` — Bluetooth wake notices
/// * `EventChannel("hopcast/sdkDisabled")` — kill switch (revoked SDK key)
/// * `EventChannel("hopcast/outgoingPendingPayloads")` — sends waiting for Wi-Fi
///
/// The same Dart API drives both platforms, in **one automatic mode**: the
/// SDK uses Bluetooth LE for discovery, wake-up, messages and small files and
/// switches silently to peer-to-peer Wi-Fi for large files between phones of
/// the same platform. There is no transport to choose. **Android ↔ iPhone**
/// exchanges use Bluetooth only: files are limited to the Bluetooth cap
/// (256 KiB by default, see [HopcastPeerInfo.maxFileBytes]).
///
/// **The SDK imposes its requirements**: [build] checks the `Info.plist`
/// (iOS) or the merged manifest and API level (Android); if anything is
/// missing the engine does not start and [integrationError] names every
/// missing item ([buildOrThrow] throws it).
///
/// **The SDK proposes, the app decides**: the plugin exposes what each peer
/// can do ([peers], [peerInfo]) and reports precise outcomes
/// ([trySendFiles] refusals, typed [HopcastTransferErrorReason]s); compressing
/// under the Bluetooth cap, waiting for Wi-Fi, cancelling are app decisions.
///
/// Typical lifecycle:
///
/// ```dart
/// final hopcast = HopcastFlutter.instance;
/// await hopcast.buildOrThrow(deviceId: 'My-Phone', serviceId: 'myapp');
/// await hopcast.requestPermissions(); // Android runtime permissions
/// if (!await hopcast.isProvisioned()) {
///   // One-time, requires connectivity — typically right after your app login.
///   await hopcast.provision(sdkKey: 'pk_live_YOUR_KEY', userId: user.id);
/// }
/// await hopcast.startSharing();
/// hopcast.neighbors.listen((peers) { /* update UI */ });
/// // …later
/// await hopcast.release();
/// ```
///
/// Until [provision] has succeeded once on the device, the SDK is **inert**:
/// every D2D call ([startSharing], [trySendFiles], [acceptTransfer]…) is a native
/// no-op that only logs a warning.
class HopcastFlutter {
  HopcastFlutter._();

  /// The shared singleton instance.
  static final HopcastFlutter instance = HopcastFlutter._();

  static const MethodChannel _methods = MethodChannel('hopcast/methods');
  static const EventChannel _neighborsChannel =
      EventChannel('hopcast/neighbors');
  static const EventChannel _transfersChannel =
      EventChannel('hopcast/transfers');
  static const EventChannel _onlineChannel = EventChannel('hopcast/online');
  static const EventChannel _handoffsChannel = EventChannel('hopcast/handoffs');
  static const EventChannel _peersChannel = EventChannel('hopcast/peers');
  static const EventChannel _appBytesChannel = EventChannel('hopcast/appBytes');
  static const EventChannel _pendingPayloadsChannel =
      EventChannel('hopcast/pendingPayloads');
  static const EventChannel _outgoingPendingPayloadsChannel =
      EventChannel('hopcast/outgoingPendingPayloads');
  static const EventChannel _sdkDisabledChannel =
      EventChannel('hopcast/sdkDisabled');

  Stream<List<HopcastPeer>>? _peers;
  Stream<HopcastAppBytes>? _appBytes;
  Stream<HopcastPendingPayload>? _pendingPayloads;
  Stream<HopcastOutgoingPendingPayload>? _outgoingPendingPayloads;
  Stream<List<HopcastNeighbor>>? _neighbors;
  Stream<Map<dynamic, dynamic>>? _transfers;
  Stream<HopcastOnlineEvent>? _online;
  Stream<HopcastTransferHandoff>? _handoffs;
  Stream<HopcastSdkDisabledReason>? _sdkDisabled;

  /// Stream of the current set of nearby devices.
  ///
  /// A **full snapshot** is emitted on every change (an empty list means nobody
  /// is in range). The local device is excluded and entries are de-duplicated by
  /// `endpointId`. A late subscriber immediately receives the last known snapshot.
  Stream<List<HopcastNeighbor>> get neighbors {
    return _neighbors ??= _neighborsChannel.receiveBroadcastStream().map(
        (event) => ((event as List?) ?? const [])
            .whereType<Map>()
            .map((e) => HopcastNeighbor.fromMap(e))
            .toList(growable: false));
  }

  /// Stream of the nearby devices **with their current capabilities**
  /// (platform, links, Wi-Fi technologies, [HopcastPeerInfo.maxFileBytes],
  /// foreground state). Since 0.6.0.
  ///
  /// Same semantics as [neighbors] (full snapshot on every change, self
  /// excluded, de-duplicated, last snapshot replayed to a late subscriber),
  /// plus a new snapshot whenever a peer's links or limits change (native
  /// `PeerLinksListener`). [HopcastPeer.info] is `null` before the peer's
  /// first Bluetooth HELLO, or with a deprecated migration transport. Show
  /// [HopcastPeer.label] (the peer's alias in online / hybrid modes).
  Stream<List<HopcastPeer>> get peers {
    return _peers ??= _peersChannel.receiveBroadcastStream().map((event) =>
        ((event as List?) ?? const [])
            .whereType<Map>()
            .map((e) => HopcastPeer.fromMap(e))
            .toList(growable: false));
  }

  /// Small application messages received from peers (sent with [sendBytes],
  /// ≤ 24 000 bytes). Since 0.6.0. No invitation, no transfer id, no
  /// transfer event.
  Stream<HopcastAppBytes> get appBytes {
    return _appBytes ??= _appBytesChannel
        .receiveBroadcastStream()
        .where((e) => e is Map)
        .map((e) => HopcastAppBytes.fromMap(e as Map));
  }

  /// "A large payload waits for you" notices (Bluetooth wake), once per
  /// transfer id; the regular `invitation` with the same transfer id follows
  /// over Wi-Fi. Post a local notification here if your app wants one.
  /// Since 0.6.0.
  ///
  /// iOS: notices that arrive before Dart listens (e.g. a background
  /// relaunch by Bluetooth, see `doc/lifecycle.md`) are kept natively (up to
  /// 32) and replayed to the first listener.
  Stream<HopcastPendingPayload> get pendingPayloads {
    return _pendingPayloads ??= _pendingPayloadsChannel
        .receiveBroadcastStream()
        .where((e) => e is Map)
        .map((e) => HopcastPendingPayload.fromMap(e as Map));
  }

  /// Sender side: "this send waits for Wi-Fi with that recipient" (the
  /// payload is above the Bluetooth cap and [HopcastPeerInfo.canUpgradeToWifi]
  /// is `true`). Show "waiting for Wi-Fi"; the outcome follows on
  /// [transferEvents]. Since 0.6.0. See [HopcastOutgoingPendingPayload].
  Stream<HopcastOutgoingPendingPayload> get outgoingPendingPayloads {
    return _outgoingPendingPayloads ??= _outgoingPendingPayloadsChannel
        .receiveBroadcastStream()
        .where((e) => e is Map)
        .map((e) => HopcastOutgoingPendingPayload.fromMap(e as Map));
  }

  /// Raw stream of transfer lifecycle events, as delivered by the native bridge.
  ///
  /// Each event is a `Map` with a `type` key (`invitation`, `bulkStarted`,
  /// `transferProgress`, `fileProgress`, `fileCompleted`, `fileFailed`,
  /// `transferFailed`, `stateChanged`, `bulkFinished`) plus type-specific
  /// fields. This is the
  /// exact wire contract; prefer [transferEvents] for a typed view.
  Stream<Map<dynamic, dynamic>> get transfers {
    return _transfers ??= _transfersChannel
        .receiveBroadcastStream()
        .where((e) => e is Map)
        .map((e) => e as Map);
  }

  /// Typed convenience wrapper over [transfers].
  Stream<HopcastTransferEvent> get transferEvents =>
      transfers.map(HopcastTransferEvent.fromMap);

  /// Online-mode events (mirror of the native `OnlineEventListener`): cloud
  /// session up/down, orchestrator errors, files the backend wants this device
  /// to acquire. Only emits when built in [HopcastMode.onlineOnly] /
  /// [HopcastMode.hybrid] with online mode enabled.
  Stream<HopcastOnlineEvent> get onlineEvents {
    return _online ??= _onlineChannel
        .receiveBroadcastStream()
        .where((e) => e is Map)
        .map((e) => HopcastOnlineEvent.fromMap(e as Map));
  }

  /// Typed summaries emitted at the end of every **orchestrated** transfer
  /// (driven by a backend instruction — `instructionId` is always set).
  /// User-triggered ([trySendFiles]) transfers are not reported here: follow them
  /// through [transferEvents].
  Stream<HopcastTransferHandoff> get transferHandoffs {
    return _handoffs ??= _handoffsChannel
        .receiveBroadcastStream()
        .where((e) => e is Map)
        .map((e) => HopcastTransferHandoff.fromMap(e as Map));
  }

  /// Kill switch (since 0.7.2): emits **once** when the native SDK shuts
  /// itself down for good — today only [HopcastSdkDisabledReason.sdkKeyRevoked]
  /// (the tenant revoked the SDK key: `403 {"error":"sdk key revoked"}` on the
  /// token refresh).
  ///
  /// From then on Hopcast is a silent no-op: no cloud session, no
  /// device-to-device, no reporting; every call completes without effect and
  /// [provision] throws [HopcastIdentityError.sdkDisabled] with the same key.
  /// Log it or hide the sharing features; nothing else to do. A build shipping
  /// a new SDK key brings the SDK back through [provision].
  ///
  /// The native side keeps a notification that fires before Dart listens and
  /// replays it to the first listener. At a later launch the SDK starts
  /// already disabled and nothing is emitted: read [isDisabled].
  ///
  /// ```dart
  /// hopcast.sdkDisabled.listen((reason) => log('Hopcast disabled: $reason'));
  /// ```
  Stream<HopcastSdkDisabledReason> get sdkDisabled {
    return _sdkDisabled ??= _sdkDisabledChannel
        .receiveBroadcastStream()
        .map(HopcastSdkDisabledReason.fromEvent);
  }

  /// `true` once the backend revoked the SDK key this build uses (see
  /// [sdkDisabled]). Persisted across launches; only a [provision] with a
  /// **new** SDK key brings the SDK back. Since 0.7.2. On Android this
  /// requires [build] to have been called first (`false` before).
  Future<bool> isDisabled() async =>
      await _methods.invokeMethod<bool>('isDisabled') ?? false;

  /// Builds the native SDK. **Idempotent** — a single native instance exists per
  /// process; a second call is a no-op until [release] (configuration changes
  /// are then ignored).
  ///
  /// **Integration requirements are checked here.** If the app misses one
  /// (iOS: `NSBluetoothAlwaysUsageDescription`, `NSLocalNetworkUsageDescription`,
  /// `UIBackgroundModes` `bluetooth-central` + `bluetooth-peripheral`,
  /// `NSBonjourServices` `_<serviceId>._tcp`; Android: API level ≥ 26, the
  /// SDK's manifest permissions, a `connectedDevice` foreground service), the
  /// device-to-device engine does **not** start and [integrationError] names
  /// every missing item. `build` itself does not throw for that: use
  /// [buildOrThrow] to get a [HopcastIntegrationException].
  ///
  /// * [deviceId] — the name advertised to peers; must be unique per device.
  ///   In [HopcastMode.onlineOnly] / [HopcastMode.hybrid] the SDK advertises
  ///   its backend [deviceUuid] instead and carries [deviceId] as the peer's
  ///   [HopcastPeerInfo.alias].
  /// * [serviceId] — the discovery namespace. Only devices built with the **same**
  ///   `serviceId` see each other. On iOS `_<serviceId>._tcp` must be listed in
  ///   `NSBonjourServices` (normalized: lowercase letters, digits and `-`, at
  ///   most 15 characters).
  /// * [mode] — operating mode, [HopcastMode.offlineOnly] by default.
  /// * [onlineConfig] — required for [HopcastMode.onlineOnly] /
  ///   [HopcastMode.hybrid] (a default [HopcastOnlineConfig] is used if omitted).
  /// * [autoDisconnectAfterTransfer] — **Android only**, effective with the
  ///   deprecated `androidNearby` migration transport: `true` (default) drops
  ///   the link after every send, `false` keeps it across sends. The automatic
  ///   mode keeps its Bluetooth links. Ignored on iOS.
  /// * [bluetoothMaxFileBytes] — since 0.6.0. Largest total size of one send
  ///   over Bluetooth, sent or accepted (default 262 144 = 256 KiB, accepted
  ///   range 0…2 097 152; `0` = never send files over Bluetooth). The
  ///   effective cap with a peer is the smaller of both sides
  ///   ([HopcastPeerInfo.maxFileBytes]).
  /// * [backgroundWifiUpgrade] — since 0.6.0, **iOS only**: on a Bluetooth
  ///   wake for a large payload, try to fetch it over Wi-Fi in a ~25 s
  ///   background window (native default `true`). Ignored on Android.
  /// * [keepSharingInBackground] — since 0.6.0, **Android only**: `false`
  ///   (default) stops advertising + discovery when the app goes to the
  ///   background; `true` keeps them running (start a `connectedDevice`
  ///   foreground service, see `doc/integration.md`). Ignored on iOS
  ///   (CoreBluetooth background modes come from `Info.plist`).
  /// * [offlineTransport] — **deprecated** (since 0.6.0). The SDK chooses
  ///   the links itself; leave it `null`. Kept only as a migration escape
  ///   hatch during a mixed-version rollout (`androidNearby` to reach Android
  ///   phones on plugin 0.4.x, `iosNetworkAndMultipeer` / `iosMultipeer` to
  ///   reach iPhones on plugin 0.4.x); these values give up Bluetooth. See
  ///   `doc/integration.md` § Migration.
  ///
  /// iOS: the configuration of the last successful build is also kept
  /// natively, so the plugin can rebuild the SDK by itself in
  /// `didFinishLaunching` when iOS relaunches the app in the background for a
  /// Bluetooth event (see `doc/lifecycle.md`). [release] forgets it.
  ///
  /// Throws an [ArgumentError] when [bluetoothMaxFileBytes] is out of range.
  Future<void> build({
    required String deviceId,
    String serviceId = kHopcastDefaultServiceId,
    HopcastMode mode = HopcastMode.offlineOnly,
    HopcastOnlineConfig? onlineConfig,
    bool autoDisconnectAfterTransfer = true,
    @Deprecated('The SDK chooses Bluetooth / Wi-Fi itself. Migration escape '
        'hatch only (mixed rollout with plugin 0.4.x phones); see the '
        'migration notes.')
    HopcastOfflineTransport? offlineTransport,
    int? bluetoothMaxFileBytes,
    bool? backgroundWifiUpgrade,
    bool keepSharingInBackground = false,
  }) async {
    await _build(
      deviceId: deviceId,
      serviceId: serviceId,
      mode: mode,
      onlineConfig: onlineConfig,
      autoDisconnectAfterTransfer: autoDisconnectAfterTransfer,
      offlineTransport: offlineTransport,
      bluetoothMaxFileBytes: bluetoothMaxFileBytes,
      backgroundWifiUpgrade: backgroundWifiUpgrade,
      keepSharingInBackground: keepSharingInBackground,
    );
  }

  /// Same as [build], then throws a [HopcastIntegrationException] naming every
  /// missing integration requirement, if any (the native `buildOrThrow`).
  /// Since 0.6.0.
  ///
  /// ```dart
  /// try {
  ///   await hopcast.buildOrThrow(deviceId: name, serviceId: 'myapp');
  /// } on HopcastIntegrationException catch (e) {
  ///   // A build / configuration problem, never a user choice: fail loudly.
  ///   debugPrint('Hopcast integration incomplete: ${e.missing}');
  /// }
  /// ```
  Future<void> buildOrThrow({
    required String deviceId,
    String serviceId = kHopcastDefaultServiceId,
    HopcastMode mode = HopcastMode.offlineOnly,
    HopcastOnlineConfig? onlineConfig,
    bool autoDisconnectAfterTransfer = true,
    @Deprecated('The SDK chooses Bluetooth / Wi-Fi itself. Migration escape '
        'hatch only (mixed rollout with plugin 0.4.x phones); see the '
        'migration notes.')
    HopcastOfflineTransport? offlineTransport,
    int? bluetoothMaxFileBytes,
    bool? backgroundWifiUpgrade,
    bool keepSharingInBackground = false,
  }) async {
    final error = await _build(
      deviceId: deviceId,
      serviceId: serviceId,
      mode: mode,
      onlineConfig: onlineConfig,
      autoDisconnectAfterTransfer: autoDisconnectAfterTransfer,
      offlineTransport: offlineTransport,
      bluetoothMaxFileBytes: bluetoothMaxFileBytes,
      backgroundWifiUpgrade: backgroundWifiUpgrade,
      keepSharingInBackground: keepSharingInBackground,
    );
    if (error != null) throw error;
  }

  Future<HopcastIntegrationException?> _build({
    required String deviceId,
    required String serviceId,
    required HopcastMode mode,
    required HopcastOnlineConfig? onlineConfig,
    required bool autoDisconnectAfterTransfer,
    required HopcastOfflineTransport? offlineTransport,
    required int? bluetoothMaxFileBytes,
    required bool? backgroundWifiUpgrade,
    required bool keepSharingInBackground,
  }) async {
    if (bluetoothMaxFileBytes != null &&
        (bluetoothMaxFileBytes < 0 ||
            bluetoothMaxFileBytes > kHopcastMaxBluetoothMaxFileBytes)) {
      throw ArgumentError.value(bluetoothMaxFileBytes, 'bluetoothMaxFileBytes',
          'must be within 0…$kHopcastMaxBluetoothMaxFileBytes');
    }
    final r = await _methods.invokeMethod<Object?>('build', {
      'deviceId': deviceId,
      'serviceId': serviceId,
      'mode': mode.wire,
      'autoDisconnectAfterTransfer': autoDisconnectAfterTransfer,
      if (mode != HopcastMode.offlineOnly)
        'onlineConfig': (onlineConfig ?? const HopcastOnlineConfig()).toMap(),
      if (offlineTransport != null) 'offlineTransport': offlineTransport.wire,
      if (bluetoothMaxFileBytes != null)
        'bluetoothMaxFileBytes': bluetoothMaxFileBytes,
      if (backgroundWifiUpgrade != null)
        'backgroundWifiUpgrade': backgroundWifiUpgrade,
      'keepSharingInBackground': keepSharingInBackground,
    });
    // Native answer: `{integrationError: {missing, message}}` or `{}`.
    final e = r is Map ? r['integrationError'] : null;
    return e is Map ? HopcastIntegrationException.fromMap(e) : null;
  }

  /// The integration requirements the app misses, as found by the last
  /// [build], or `null` when the integration is complete (or before [build] /
  /// after [release]). While it is set the engine does not exist:
  /// [startSharing] / [enableOnlineMode] do nothing and [trySendFiles] returns
  /// `refused(notReady)`. Fix `Info.plist` / `AndroidManifest.xml` and
  /// relaunch. Since 0.6.0.
  Future<HopcastIntegrationException?> integrationError() async {
    final m =
        await _methods.invokeMethod<Map<dynamic, dynamic>>('integrationError');
    return m == null ? null : HopcastIntegrationException.fromMap(m);
  }

  /// The links actually in use — diagnostics only:
  /// [HopcastOfflineTransport.bluetoothAndWifi] is the automatic mode;
  /// another value means a deprecated migration transport was passed to
  /// [build]. `null` before [build] / after [release]. Since 0.6.0.
  Future<HopcastOfflineTransport?> offlineTransport() async =>
      HopcastOfflineTransport.parse(
          await _methods.invokeMethod<String>('getOfflineTransport'));

  /// Capabilities of a neighbor **right now** (links, Wi-Fi technologies,
  /// [HopcastPeerInfo.maxFileBytes], [HopcastPeerInfo.canUpgradeToWifi],
  /// platform, foreground, alias), or `null` when the peer is unknown.
  /// Since 0.6.0.
  ///
  /// Read it before sending media to decide: above `maxFileBytes`, a peer with
  /// `canUpgradeToWifi` makes the send wait for Wi-Fi, a peer without it
  /// (iPhone ↔ Android) refuses it — recompress under the cap.
  /// [trySendFiles] gives the same answer as a typed refusal.
  Future<HopcastPeerInfo?> peerInfo(String endpointId) async {
    final m = await _methods.invokeMethod<Map<dynamic, dynamic>>(
        'peerInfo', {'endpointId': endpointId});
    return m == null ? null : HopcastPeerInfo.fromMap(m);
  }

  /// Neighbors with an established link right now (snapshot). Since 0.6.0.
  Future<List<HopcastNeighbor>> connectedPeers() async {
    final list = await _methods.invokeMethod<List<dynamic>>('connectedPeers');
    return (list ?? const [])
        .whereType<Map>()
        .map(HopcastNeighbor.fromMap)
        .toList(growable: false);
  }

  /// One-time device enrollment against the Hopcast backend. Call **after**
  /// [build], while the device is online — typically right after the first
  /// login in your app.
  ///
  /// Registers the device with your [sdkKey] (`pk_live_…`) and associates it
  /// with [userId], then persists the device identity (device id + tokens) in
  /// the platform secure store (Android Keystore / iOS Keychain). Once
  /// persisted the identity survives restarts and stays valid **offline
  /// indefinitely**. The same identity serves the offline and online modes.
  ///
  /// **Idempotent** on both platforms: while an identity is persisted the call
  /// succeeds immediately without any network round-trip (the arguments are
  /// then ignored). To re-enroll under a different `sdkKey`/`userId`, call
  /// [clearIdentity] first.
  ///
  /// Until this succeeds once, the SDK is inert: every D2D / reporting call is
  /// a native no-op (see [isProvisioned]).
  ///
  /// The reporting/backend host is fixed and owned by the SDK; the app never
  /// chooses it, so enrollment, token refreshes and deferred exchange reports
  /// always target the same server.
  ///
  /// Throws a [HopcastIdentityException] (a [PlatformException] with
  /// `code: "PROVISION_FAILED"`, or `"NOT_BUILT"` if called before [build])
  /// whose [HopcastIdentityException.error] tells `server` (with
  /// `statusCode`), `invalidResponse`, `transport`… apart, and
  /// [HopcastIdentityError.sdkDisabled] when the SDK key was revoked (since
  /// 0.7.2, see [sdkDisabled]).
  ///
  /// Call it at every launch while [isProvisioned] is `false`: no network
  /// call when already provisioned or disabled for the same key, and it is
  /// this call, with the new key of a new build, that brings a disabled SDK
  /// back.
  Future<void> provision({
    required String sdkKey,
    required String userId,
  }) async {
    try {
      await _methods.invokeMethod('provision', {
        'sdkKey': sdkKey,
        'userId': userId,
      });
    } on PlatformException catch (e) {
      if (e.code == 'PROVISION_FAILED' || e.code == 'NOT_BUILT') {
        throw HopcastIdentityException.fromPlatform(e);
      }
      rethrow;
    }
  }

  /// Whether a device identity is already persisted on this device.
  ///
  /// `false` means the SDK is inert and you must call [provision] (once,
  /// online). On Android this requires [build] to have been called first.
  Future<bool> isProvisioned() async =>
      await _methods.invokeMethod<bool>('isProvisioned') ?? false;

  /// Drops the persisted device identity; the SDK becomes inert again until
  /// the next successful [provision].
  ///
  /// Use it to re-enroll under a different `sdkKey` / `userId` (key rotation,
  /// user switch): `await clearIdentity(); await provision(…)`. The sequence
  /// behaves identically on both platforms.
  Future<void> clearIdentity() => _methods.invokeMethod('clearIdentity');

  /// The backend-assigned device id (`dev_…`) obtained at [provision] — the
  /// identifier the cloud orchestrator uses, and the name advertised to peers
  /// in online / hybrid mode. `"unknown"` until provisioned (or, on Android,
  /// before [build]).
  Future<String> deviceUuid() async =>
      await _methods.invokeMethod<String>('deviceUuid') ?? 'unknown';

  /// The mode the native SDK was built with ([HopcastMode.offlineOnly] before
  /// [build]).
  Future<HopcastMode> mode() async =>
      HopcastMode.parse(await _methods.invokeMethod<String>('getMode'));

  // --- Online mode (HopcastMode.onlineOnly / hybrid) ---

  /// Opens the cloud session (presence, instructions, acks) and makes the
  /// device available for cloud-orchestrated transfers; the radios are started
  /// too. Idempotent. Native no-op while unprovisioned, in
  /// [HopcastMode.offlineOnly], or without an online config.
  Future<void> enableOnlineMode() => _methods.invokeMethod('enableOnlineMode');

  /// Closes the cloud session; the offline subsystem keeps running if it was
  /// on. Idempotent.
  Future<void> disableOnlineMode() =>
      _methods.invokeMethod('disableOnlineMode');

  /// Declares to the backend that this device now holds [contentIds]
  /// (`has/new`), e.g. after a download performed by the app itself. D2D
  /// receptions executed under an instruction are declared automatically.
  Future<void> reportDownloadedFile({
    required HopcastInfraType infraType,
    required List<String> contentIds,
  }) =>
      _methods.invokeMethod('reportDownloadedFile', {
        'infraType': infraType.wire,
        'contentIds': contentIds,
      });

  /// Withdraws [contentIds] from the backend inventory (`has/remove`) after
  /// they were deleted locally.
  Future<void> reportRemovedFile(List<String> contentIds) =>
      _methods.invokeMethod('reportRemovedFile', {'contentIds': contentIds});

  /// Files a need for [contentId] (`needs/new`): the backend orchestrates a D2D
  /// delivery toward this device from a neighbour that has it. Returns the
  /// `needId` (for [cancelNeed]), or `null` when unprovisioned / no online
  /// subsystem.
  ///
  /// Avoid filing a need while one of your own sends is still running
  /// (wait for its `bulkFinished` on [transferEvents]): the orchestrated
  /// delivery would compete with it for the single device-to-device link.
  Future<String?> declareNeed({
    required String contentId,
    required int ttlSeconds,
  }) =>
      _methods.invokeMethod<String>('declareNeed', {
        'contentId': contentId,
        'ttlSeconds': ttlSeconds,
      });

  /// Cancels a need previously filed with [declareNeed] (`needs/cancel`).
  Future<void> cancelNeed(String needId) =>
      _methods.invokeMethod('cancelNeed', {'needId': needId});

  /// Forwards a raw FCM data message (e.g. `RemoteMessage.data` from
  /// `firebase_messaging`) to the SDK. Messages it does not recognise are
  /// ignored, so forwarding everything is safe. Values are stringified.
  Future<void> handleFcmMessage(Map<String, dynamic> data) =>
      _methods.invokeMethod('handleFcmMessage', {
        'data': data.map((k, v) => MapEntry(k, v?.toString() ?? '')),
      });

  /// Forwards a refreshed FCM registration token to the SDK, which registers
  /// it with the backend so the wake-up push can reach a sleeping app.
  Future<void> handleFcmToken(String token) =>
      _methods.invokeMethod('handleFcmToken', {'token': token});

  /// The permissions the SDK needs on this device / API level: Android
  /// runtime permissions; on iOS the `Info.plist` keys it requires (iOS
  /// prompts by itself on first use, there is nothing to request).
  Future<List<String>> getRequiredPermissions() async {
    final list =
        await _methods.invokeMethod<List<dynamic>>('getRequiredPermissions');
    return (list ?? const []).cast<String>();
  }

  /// Android runtime permissions the **user** has not granted yet (native
  /// `getMissingPermissions()`); empty = all granted. This is not an
  /// integration error: the engine is built, but Bluetooth and Wi-Fi stay
  /// silent until they are granted. Request them ([requestPermissions])
  /// before [startSharing]. Always empty on iOS (the system prompts for
  /// Bluetooth and Local Network on first use). Since 0.6.0.
  Future<List<String>> missingPermissions() async {
    final list =
        await _methods.invokeMethod<List<dynamic>>('getMissingPermissions');
    return (list ?? const []).cast<String>();
  }

  /// Requests the [missingPermissions] (Android); resolves `true` once all
  /// are granted. On iOS this is best-effort `true` (the Bluetooth and Local
  /// Network prompts are shown by the system on first use).
  Future<bool> requestPermissions() async =>
      await _methods.invokeMethod<bool>('requestPermissions') ?? false;

  /// Starts advertising + discovery (continuous while running) — the offline
  /// subsystem toggle (native `startSharing` / `enableOfflineMode`). Native
  /// no-op in [HopcastMode.onlineOnly], while unprovisioned, and while
  /// [integrationError] is set.
  Future<void> startSharing() => _methods.invokeMethod('startSharing');

  /// Stops advertising + discovery and tears down connections.
  Future<void> stopSharing() => _methods.invokeMethod('stopSharing');

  /// Whether Wi-Fi is on (Android). Large files need it between Android
  /// phones; with it off they are refused or fail with `tooLargeForBluetooth`.
  /// On iOS this is best-effort `true`.
  Future<bool> isWifiEnabled() async =>
      await _methods.invokeMethod<bool>('isWifiEnabled') ?? true;

  /// Sends [filePaths] to the given [endpointIds].
  ///
  /// Returns a bulk transfer id, or `null` if nothing could be sent (no readable
  /// file / no recipient). Resolve [endpointIds] from the latest [neighbors]
  /// snapshot **just before** calling — they are volatile.
  ///
  /// [metadata] is an optional free-form string delivered to the receiver in the
  /// `invitation` event (`meta` field).
  ///
  /// Progress and completion are reported through [transfers] / [transferEvents]
  /// (`bulkStarted` → `transferProgress`/`fileProgress`/`fileCompleted` →
  /// `bulkFinished`).
  ///
  /// Deprecated since 0.6.0: [trySendFiles] says **why** nothing was sent
  /// (e.g. [HopcastSendRefusalReason.tooLargeForBluetooth]) instead of a
  /// silent `null`. `sendFiles` keeps its 0.4.x behaviour (on iOS: connect
  /// first, then send, with a synthetic `bulkStarted` / `bulkFinished`
  /// bracket whose id is also accepted by [cancelTransfer]). Since
  /// 0.6.0, a payload too large for Bluetooth with no Wi-Fi possible
  /// returns an id followed, for every recipient, by `transferFailed`
  /// ([HopcastTransferErrorReason.tooLargeForBluetooth]) and `failed`.
  @Deprecated('Use trySendFiles, which returns a typed refusal reason. '
      'Will be removed in 1.0.')
  Future<String?> sendFiles({
    required List<String> endpointIds,
    required List<String> filePaths,
    String? metadata,
  }) =>
      _methods.invokeMethod<String>('sendFiles', {
        'endpointIds': endpointIds,
        'filePaths': filePaths,
        'metadata': metadata,
      });

  /// Sends [filePaths] to [endpointIds] and says **why** when nothing was
  /// sent. Since 0.6.0 — prefer it to [sendFiles].
  ///
  /// * [HopcastSendFilesResult.isStarted]: the transfer exists; follow it on
  /// [transferEvents] (progress, then per recipient a `stateChanged` with
  /// `finished` / `cancelled` / `failed`, the latter preceded by a
  /// `transferFailed` carrying a typed [HopcastTransferErrorReason]).
  /// * refused ([HopcastSendFilesResult.refusalReason]): nothing was created,
  /// nothing left the device, **no event follows**. With
  /// [HopcastSendRefusalReason.tooLargeForBluetooth] the app decides: shrink
  /// the file under [HopcastPeerInfo.maxFileBytes], send to the other
  /// recipients only, or give up.
  ///
  /// Above the Bluetooth cap with a peer that [HopcastPeerInfo.canUpgradeToWifi]
  /// (same platform), the send is started and **waits for Wi-Fi**: the sender
  /// gets [outgoingPendingPayloads], the receiver [pendingPayloads].
  ///
  /// The call returns immediately on both platforms. Neighbors are linked
  /// automatically over Bluetooth; since native 0.7.2 (plugin 0.7.2) a
  /// recipient that is discovered but not linked yet is connected by the
  /// SDK itself: the send is started, waits for that link (≤ 25 s), and if
  /// it does not come up that recipient gets a `transferFailed` with
  /// [HopcastTransferErrorReason.connectionTimeout]. The send is refused with
  /// [HopcastSendRefusalReason.noConnectedRecipient] only when no recipient
  /// is connected or known.
  ///
  /// [metadata] is delivered to the receiver in the `invitation` event
  /// (`meta`). [disconnectAfterTransfer] is **Android only** (`null` keeps the
  /// [build] default).
  Future<HopcastSendFilesResult> trySendFiles({
    required List<String> endpointIds,
    required List<String> filePaths,
    String? metadata,
    bool? disconnectAfterTransfer,
  }) async {
    final m =
        await _methods.invokeMethod<Map<dynamic, dynamic>>('trySendFiles', {
      'endpointIds': endpointIds,
      'filePaths': filePaths,
      'metadata': metadata,
      if (disconnectAfterTransfer != null)
        'disconnectAfterTransfer': disconnectAfterTransfer,
    });
    return HopcastSendFilesResult.fromMap(m);
  }

  /// Cancels a transfer whatever its state, for **all** its recipients, from
  /// either side. Since 0.6.0.
  ///
  /// Sender side it covers a transfer waiting for acceptance, one waiting for
  /// Wi-Fi (the Bluetooth `pending` is withdrawn) and one in flight. The SDK
  /// then reports `stateChanged(cancelled)` once per recipient and **nothing
  /// else** for that transfer, so the app may delete the source file right
  /// after. Unknown or finished id: no-op. Accepts the id returned by
  /// [trySendFiles] (and by [sendFiles]).
  Future<void> cancelTransfer(String transferId) =>
      _methods.invokeMethod('cancelTransfer', {'transferId': transferId});

  /// Asks [endpointIds] for a connection (the automatic mode links neighbors
  /// over Bluetooth by itself and [trySendFiles] connects to
  /// discovered-not-linked recipients on its own since 0.7.2; needed
  /// before [sendBytes] only with a deprecated migration transport). Connections are auto-accepted on the
  /// other side. Since 0.6.0.
  Future<void> inviteNeighbors(List<String> endpointIds) =>
      _methods.invokeMethod('inviteNeighbors', {'endpointIds': endpointIds});

  /// Sends a small opaque message (≤ [kHopcastMaxAppBytes] = 24 000 bytes) to
  /// already-connected peers, received on [appBytes]. No invitation, no
  /// transfer id, no event. Returns `false` when no recipient is connected or
  /// the payload is too large. Since 0.6.0.
  ///
  /// Over Bluetooth the link is not encrypted: encrypt private content end to
  /// end in the app.
  Future<bool> sendBytes({
    required List<String> endpointIds,
    required Uint8List bytes,
  }) async {
    if (bytes.length > kHopcastMaxAppBytes) return false;
    return await _methods.invokeMethod<bool>('sendBytes', {
          'endpointIds': endpointIds,
          'bytes': bytes,
        }) ??
        false;
  }

  /// Accepts an incoming transfer invitation (MANUAL policy).
  Future<void> acceptTransfer(String transferId) =>
      _methods.invokeMethod('acceptTransfer', {'transferId': transferId});

  /// Rejects an incoming transfer invitation (MANUAL policy).
  Future<void> rejectTransfer(String transferId) =>
      _methods.invokeMethod('rejectTransfer', {'transferId': transferId});

  /// Releases the SDK and all native resources (also clears
  /// [integrationError]). After [release] you may [build] again to reuse the
  /// SDK. iOS: also forgets the configuration kept for the early rebuild on a
  /// Bluetooth background relaunch.
  Future<void> release() => _methods.invokeMethod('release');
}
