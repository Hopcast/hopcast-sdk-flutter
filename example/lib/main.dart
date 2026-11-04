// This demo drives dialogs from a controller through the global navigator key
// (never a widget context captured across an await), so the async-gap lint does
// not apply here.
// ignore_for_file: use_build_context_synchronously
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show PlatformException, Uint8List;
import 'package:hopcast_flutter/hopcast_flutter.dart';
import 'package:path_provider/path_provider.dart';

import 'src/friendly_name.dart';
import 'src/home_page.dart';
import 'src/incoming_dialog.dart';
import 'src/trust.dart';

/// Discovery namespace for this demo. Only devices built with the SAME serviceId
/// discover each other. On iOS `_hopcastdemo._tcp` MUST be listed in
/// NSBonjourServices in ios/Runner/Info.plist (checked by build()).
const String kDemoServiceId = 'hopcastdemo';

/// Client SDK key used for the one-time device enrollment (provision).
/// Replace with YOUR key, or inject it at build time:
///   flutter run --dart-define=HOPCAST_SDK_KEY=pk_live_…
const String kDemoSdkKey = String.fromEnvironment(
  'HOPCAST_SDK_KEY',
  defaultValue: 'pk_live_demo',
);

/// User identifier associated with this device at enrollment. In a real app
/// this is your logged-in user's id.
const String kDemoUserId = String.fromEnvironment(
  'HOPCAST_USER_ID',
  defaultValue: 'demo-user',
);

/// Operating mode, injectable at build time:
///   flutter run --dart-define=HOPCAST_MODE=hybrid   (offlineOnly | onlineOnly | hybrid)
/// Online / hybrid open a cloud session after provisioning (see onlineEvents).
final HopcastMode kDemoMode = HopcastMode.parse(
  const String.fromEnvironment('HOPCAST_MODE', defaultValue: 'offlineOnly'),
);

final GlobalKey<NavigatorState> navigatorKey = GlobalKey<NavigatorState>();

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const HopcastDemoApp());
}

class HopcastDemoApp extends StatelessWidget {
  const HopcastDemoApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Hopcast Demo',
      navigatorKey: navigatorKey,
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF3F6FE4)),
        useMaterial3: true,
      ),
      home: const _Bootstrapper(),
    );
  }
}

/// A file received from a peer.
class ReceivedFile {
  ReceivedFile({required this.path, required this.from, required this.at});
  final String path;
  final String from;
  final DateTime at;

  String get name => path.split(Platform.pathSeparator).last;
}

/// Progress of an in-flight send (sender side).
class SendProgress {
  SendProgress({required this.label, this.endpointIds = const []});
  final String label;
  final List<String> endpointIds;
  double? fraction; // 0..1 or null (indeterminate)
  bool done = false;
  String? summary;

  /// Transfer id of a started trySendFiles (for cancelTransfer).
  String? transferId;

  /// Recipients that reached a terminal state (finished / cancelled / failed).
  final Map<String, HopcastTransferState> terminal = {};

  /// Set when the send was refused as too large for Bluetooth: the cap the
  /// app may shrink the payload under (the SDK proposes, the app decides).
  int? bluetoothCap;
  int fileCount = 1;
}

/// Holds all Hopcast state for the demo and orchestrates the SDK.
///
/// This is the generic wiring a real app would replicate: build + permissions +
/// startSharing on launch, a live neighbours list, the incoming-invitation trust
/// policy, and received-file tracking.
class HopcastController extends ChangeNotifier {
  HopcastController(this._appContext);

  final BuildContext Function() _appContext;
  final _hopcast = HopcastFlutter.instance;

  String deviceName = '…';
  bool ready = false;
  bool permissionDenied = false;
  bool wifiOn = true;
  String? provisionError;

  /// Missing Info.plist / manifest entries reported by build (0.6.0): the
  /// SDK does not start its engine until they are fixed.
  HopcastIntegrationException? integrationError;

  /// Online mode status line (null in offlineOnly).
  String? cloudStatus;
  HopcastTransferHandoff? lastHandoff;

  List<HopcastNeighbor> neighbors = const [];

  /// Neighbors with capabilities (platform, links, maxFileBytes) — 0.6.0.
  Map<String, HopcastPeer> peers = const {};
  HopcastOfflineTransport? transport;

  /// Last small message received through appBytes / last Bluetooth wake notice.
  String? lastMessage;
  final List<ReceivedFile> received = [];
  SendProgress? sending;
  double? incomingFraction; // receive progress (null = idle)

  StreamSubscription<List<HopcastNeighbor>>? _neighborsSub;
  StreamSubscription<HopcastTransferEvent>? _transfersSub;
  StreamSubscription<HopcastOnlineEvent>? _onlineSub;
  StreamSubscription<HopcastTransferHandoff>? _handoffsSub;
  StreamSubscription<List<HopcastPeer>>? _peersSub;
  StreamSubscription<HopcastAppBytes>? _appBytesSub;
  StreamSubscription<HopcastPendingPayload>? _pendingSub;
  StreamSubscription<HopcastOutgoingPendingPayload>? _outgoingPendingSub;
  bool _dialogShowing = false;

  Future<void> init() async {
    deviceName = await friendlyDeviceName();
    notifyListeners();

    // 1. Build the SDK (idempotent). deviceId = the name shown to peers. No
    //    transport to choose: one automatic mode (Bluetooth LE + Wi-Fi). The SDK
    //    checks the integration (Info.plist / manifest) and refuses to start its
    //    engine if something is missing: show it, it is a build problem.
    try {
      await _hopcast.buildOrThrow(
        deviceId: deviceName,
        serviceId: kDemoServiceId,
        mode: kDemoMode,
        onlineConfig: const HopcastOnlineConfig(), // ignored in offlineOnly
      );
    } on HopcastIntegrationException catch (e) {
      debugPrint('$e');
      integrationError = e;
      notifyListeners();
      return;
    }
    transport = await _hopcast.offlineTransport();

    // 2. Runtime permissions the user has not granted yet (Android; empty on
    //    iOS, which prompts by itself on first use).
    if ((await _hopcast.missingPermissions()).isNotEmpty &&
        !await _hopcast.requestPermissions()) {
      permissionDenied = true;
      notifyListeners();
      return;
    }

    // 3. One-time device enrollment (requires connectivity the first time).
    //    Until it succeeds once, the SDK is inert (startSharing/sendFiles no-op).
    if (!await _hopcast.isProvisioned()) {
      try {
        await _hopcast.provision(sdkKey: kDemoSdkKey, userId: kDemoUserId);
      } on HopcastIdentityException catch (e) {
        provisionError = e.error == HopcastIdentityError.server
            ? 'HTTP ${e.statusCode}'
            : (e.message ?? e.error.name);
        notifyListeners();
      } on PlatformException catch (e) {
        provisionError = e.message ?? e.code;
        notifyListeners();
        // Keep going: discovery streams get wired and provision can be retried
        // later by restarting the app once online.
      }
    }

    // 4. Wire the streams BEFORE sharing so we don't miss early events.
    _neighborsSub = _hopcast.neighbors.listen((list) {
      neighbors = list;
      notifyListeners();
    });
    _transfersSub = _hopcast.transferEvents.listen(_onTransfer);
    _peersSub = _hopcast.peers.listen((list) {
      peers = {for (final p in list) p.endpointId: p};
      notifyListeners();
    });
    _appBytesSub = _hopcast.appBytes.listen((m) {
      lastMessage =
          '${peers[m.from.endpointId]?.label ?? m.from.displayName}: '
          '${utf8.decode(m.bytes, allowMalformed: true)}';
      notifyListeners();
    });
    _pendingSub = _hopcast.pendingPayloads.listen((p) {
      // A real app would post a local notification here.
      lastMessage =
          '${p.sender.displayName} has ${p.fileCount} file(s) '
          '(${p.totalBytes} B) waiting for Wi-Fi (${p.upgrade.name})';
      notifyListeners();
    });
    // Sender side: a send above the Bluetooth cap to a same-platform peer
    // waits for Wi-Fi instead of failing.
    _outgoingPendingSub = _hopcast.outgoingPendingPayloads.listen((p) {
      if (sending?.transferId == p.transferId) {
        sending!.summary =
            'Waiting for Wi-Fi with ${peers[p.recipient.endpointId]?.label ?? p.recipient.displayName}'
            '${p.upgrade == HopcastPendingUpgrade.deferredUntilForeground ? ' (until it opens the app)' : ''}…';
        notifyListeners();
      }
    });

    // 4b. Online / hybrid: cloud session events + orchestrated transfer handoffs.
    if (kDemoMode != HopcastMode.offlineOnly) {
      cloudStatus = 'Cloud: connecting…';
      _onlineSub = _hopcast.onlineEvents.listen((e) {
        switch (e.type) {
          case HopcastOnlineEventType.cloudReady:
            cloudStatus = 'Cloud: ready (${e.deviceUuid})';
            break;
          case HopcastOnlineEventType.cloudDisconnected:
            cloudStatus = 'Cloud: disconnected (retrying)';
            break;
          case HopcastOnlineEventType.cloudError:
            cloudStatus = 'Cloud error: ${e.reason}';
            break;
          case HopcastOnlineEventType.filesToBeDownloaded:
            cloudStatus = 'Backend wants ${e.fileIds.length} file(s)';
            break;
          case HopcastOnlineEventType.unknown:
            break;
        }
        notifyListeners();
      });
      _handoffsSub = _hopcast.transferHandoffs.listen((h) {
        lastHandoff = h;
        notifyListeners();
      });
      await _hopcast.enableOnlineMode();
    }

    // 5. Start advertising + discovery.
    await _hopcast.startSharing();

    wifiOn = await _hopcast.isWifiEnabled();
    ready = true;
    notifyListeners();
  }

  // --- Sending ---------------------------------------------------------------

  /// Generates [count] demo files (~[kb] KB each) in a temp folder, then sends
  /// them to [endpointIds] with `trySendFiles`. A real app would send
  /// user-selected files instead (e.g. via a file picker) — the call is
  /// identical.
  Future<void> sendDemoFiles({
    required List<String> endpointIds,
    int count = 1,
    int kb = 256,
  }) async {
    if (endpointIds.isEmpty) return;
    final paths = await _makeDemoFiles(count, kb);
    final progress = SendProgress(
      label:
          'Sending $count file${count == 1 ? '' : 's'} ($kb KB each) to '
          '${endpointIds.length} peer${endpointIds.length == 1 ? '' : 's'}…',
      endpointIds: endpointIds,
    )..fileCount = count;
    sending = progress;
    notifyListeners();

    final result = await _hopcast.trySendFiles(
      endpointIds: endpointIds,
      filePaths: paths,
      metadata: 'Demo bundle ($count file${count == 1 ? '' : 's'})',
    );
    if (result.isStarted) {
      progress.transferId = result.transferId;
      notifyListeners();
      return; // progress + outcome arrive through _onTransfer (stateChanged…)
    }
    // Refused: nothing was created and no event will follow. The app decides.
    progress
      ..done = true
      ..summary = _refusalText(result.refusalReason!, endpointIds);
    if (result.refusalReason == HopcastSendRefusalReason.tooLargeForBluetooth) {
      progress.bluetoothCap = _smallestCap(endpointIds);
    }
    notifyListeners();
  }

  /// App decision after a `tooLargeForBluetooth` refusal: regenerate the demo
  /// payload under the Bluetooth cap and send again (a real app would
  /// recompress the image / video instead).
  Future<void> resendUnderCap() async {
    final s = sending;
    final cap = s?.bluetoothCap;
    if (s == null || cap == null || cap <= 0) return;
    // Keep a small margin for the metadata / framing.
    final kb = ((cap * 0.9) / 1024 / s.fileCount).floor();
    if (kb < 1) return;
    await sendDemoFiles(endpointIds: s.endpointIds, count: s.fileCount, kb: kb);
  }

  /// Cancels the in-flight send for all recipients (no further event but
  /// `stateChanged(cancelled)`).
  Future<void> cancelSending() async {
    final id = sending?.transferId;
    if (id != null) await _hopcast.cancelTransfer(id);
  }

  /// Sends a small text message (≤ 24 000 bytes) to [endpointIds].
  Future<void> ping(List<String> endpointIds) async {
    if (endpointIds.isEmpty) return;
    await _hopcast.inviteNeighbors(endpointIds); // no-op on Bluetooth links
    final ok = await _hopcast.sendBytes(
      endpointIds: endpointIds,
      bytes: Uint8List.fromList(utf8.encode('Hello from $deviceName')),
    );
    lastMessage = ok ? 'Message sent' : 'Message not sent (no link yet)';
    notifyListeners();
  }

  int? _smallestCap(List<String> endpointIds) {
    int? cap;
    for (final id in endpointIds) {
      final c = peers[id]?.info?.maxFileBytes;
      if (c != null && (cap == null || c < cap)) cap = c;
    }
    return cap ?? kHopcastDefaultBluetoothMaxFileBytes;
  }

  String _refusalText(HopcastSendRefusalReason r, List<String> ids) {
    switch (r) {
      case HopcastSendRefusalReason.tooLargeForBluetooth:
        return 'Too large for Bluetooth (cap ${_smallestCap(ids)} B, no Wi-Fi '
            'possible with this phone, e.g. iPhone ↔ Android).';
      case HopcastSendRefusalReason.noConnectedRecipient:
        return 'Not sent: no recipient connected.';
      case HopcastSendRefusalReason.sourceUnreadable:
        return 'Not sent: file unreadable.';
      case HopcastSendRefusalReason.notReady:
        return 'Not sent: SDK not ready (not provisioned?).';
      case HopcastSendRefusalReason.unknown:
        return 'Not sent.';
    }
  }

  Future<List<String>> _makeDemoFiles(int count, int kb) async {
    final tmp = await getTemporaryDirectory();
    final dir = Directory(
      '${tmp.path}${Platform.pathSeparator}hopcast_outbox_${DateTime.now().microsecondsSinceEpoch}',
    );
    await dir.create(recursive: true);
    final payload = List<int>.filled(1024, 65); // 1 KB of 'A'
    final paths = <String>[];
    for (var i = 0; i < count; i++) {
      final f = File('${dir.path}${Platform.pathSeparator}demo_${i + 1}.bin');
      final sink = f.openWrite();
      for (var k = 0; k < kb; k++) {
        sink.add(payload);
      }
      await sink.close();
      paths.add(f.path);
    }
    return paths;
  }

  // --- Incoming events + trust policy ---------------------------------------

  Future<void> _onTransfer(HopcastTransferEvent e) async {
    switch (e.type) {
      case HopcastTransferType.invitation:
        await _handleInvitation(e);
        break;

      case HopcastTransferType.bulkStarted:
        sending ??= SendProgress(label: 'Sending…');
        notifyListeners();
        break;

      case HopcastTransferType.transferProgress:
      case HopcastTransferType.fileProgress:
        if (e.isReceiver) {
          incomingFraction = e.progressFraction;
        } else {
          sending?.fraction = e.progressFraction;
        }
        notifyListeners();
        break;

      case HopcastTransferType.fileCompleted:
        if (e.isReceiver && e.localPath != null && e.localPath!.isNotEmpty) {
          received.insert(
            0,
            ReceivedFile(
              path: e.localPath!,
              from: e.peerName ?? 'nearby device',
              at: DateTime.now(),
            ),
          );
          incomingFraction = null;
          notifyListeners();
        }
        break;

      case HopcastTransferType.bulkFinished:
        if (sending != null) {
          final outcomes = e.outcomes ?? const [];
          final n = outcomes.length;
          final okN = outcomes.where((o) => o.isSuccess).length;
          sending!
            ..done = true
            ..fraction = 1.0
            ..summary = e.anyOutcomeSuccess
                ? 'Delivered to $okN/$n peer${n == 1 ? '' : 's'}.'
                : 'Delivery failed to all $n peer${n == 1 ? '' : 's'}.';
          notifyListeners();
        }
        break;

      case HopcastTransferType.transferFailed:
      case HopcastTransferType.fileFailed:
        if (e.isReceiver) {
          incomingFraction = null;
          notifyListeners();
        }
        // Sender side: the per-recipient outcome arrives with stateChanged;
        // keep the typed reason to explain it.
        if (!e.isReceiver && e.type == HopcastTransferType.transferFailed) {
          _failReasons[e.endpointId ?? e.peerName ?? '?'] =
              e.errorReason ?? HopcastTransferErrorReason.unknown;
        }
        break;

      case HopcastTransferType.stateChanged:
        _onStateChanged(e);
        break;

      case HopcastTransferType.unknown:
        break;
    }
  }

  /// Per-recipient terminal states of a trySendFiles send. A rejected
  /// invitation is `failed` + `invitationRejected` since 0.6.0 (it was
  /// `cancelled` before).
  final Map<String, HopcastTransferErrorReason> _failReasons = {};

  void _onStateChanged(HopcastTransferEvent e) {
    final s = sending;
    if (e.isReceiver || s == null || e.transferId != s.transferId) return;
    final state = e.state ?? HopcastTransferState.unknown;
    if (!state.isTerminal) return;
    s.terminal[e.endpointId ?? e.peerName ?? '?'] = state;
    if (s.terminal.length < s.endpointIds.length) {
      notifyListeners();
      return;
    }
    final n = s.terminal.length;
    final ok = s.terminal.values
        .where((v) => v == HopcastTransferState.finished)
        .length;
    final cancelled = s.terminal.values.any(
      (v) => v == HopcastTransferState.cancelled,
    );
    s
      ..done = true
      ..fraction = 1.0
      ..summary = cancelled
          ? 'Cancelled.'
          : 'Delivered to $ok/$n peer${n == 1 ? '' : 's'}'
                '${_failReasons.isEmpty ? '' : ' (${_failReasons.values.map((r) => r.name).toSet().join(', ')})'}.';
    _failReasons.clear();
    notifyListeners();
  }

  /// The MANUAL-policy decision, mirroring a real app:
  /// blocked → reject; allowed → accept; unknown → per the accept mode
  /// ("everyone" → accept, "ask" → prompt).
  Future<void> _handleInvitation(HopcastTransferEvent e) async {
    final id = e.transferId;
    final sender = e.senderName ?? 'Unknown device';
    if (id == null) return;

    if (await Trust.instance.isBlocked(sender)) {
      await _hopcast.rejectTransfer(id);
      return;
    }
    if (await Trust.instance.isAllowed(sender)) {
      await _hopcast.acceptTransfer(id);
      return;
    }

    final mode = await Trust.instance.acceptMode();
    if (mode == AcceptMode.everyone) {
      await _hopcast.acceptTransfer(id);
      return;
    }

    // "ask" mode: prompt the user. The context is resolved fresh from the global
    // navigator key (not captured across the await), so it is safe to use here.
    final ctx = _appContext();
    if (_dialogShowing) {
      await _hopcast.rejectTransfer(id);
      return;
    }
    _dialogShowing = true;
    final decision = await showIncomingRequestDialog(
      ctx,
      senderName: sender,
      fileCount: e.fileCount,
      totalBytes: e.totalBytes,
      meta: e.meta,
    );
    _dialogShowing = false;

    switch (decision) {
      case IncomingDecision.accept:
        await _hopcast.acceptTransfer(id);
        break;
      case IncomingDecision.always:
        await Trust.instance.allow(sender);
        await _hopcast.acceptTransfer(id);
        break;
      case IncomingDecision.block:
        await Trust.instance.block(sender);
        await _hopcast.rejectTransfer(id);
        break;
      case IncomingDecision.reject:
      case null:
        await _hopcast.rejectTransfer(id);
        break;
    }
    notifyListeners();
  }

  void clearSending() {
    sending = null;
    notifyListeners();
  }

  @override
  void dispose() {
    _neighborsSub?.cancel();
    _transfersSub?.cancel();
    _onlineSub?.cancel();
    _handoffsSub?.cancel();
    _peersSub?.cancel();
    _appBytesSub?.cancel();
    _pendingSub?.cancel();
    _outgoingPendingSub?.cancel();
    _hopcast.release();
    super.dispose();
  }
}

/// Boots the controller and shows the home page (or a permission-denied screen).
class _Bootstrapper extends StatefulWidget {
  const _Bootstrapper();

  @override
  State<_Bootstrapper> createState() => _BootstrapperState();
}

class _BootstrapperState extends State<_Bootstrapper> {
  late final HopcastController _controller = HopcastController(
    () => navigatorKey.currentContext ?? context,
  );

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _controller.init());
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _controller,
      builder: (context, _) => HomePage(controller: _controller),
    );
  }
}
