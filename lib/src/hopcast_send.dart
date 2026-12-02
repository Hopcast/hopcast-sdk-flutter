import 'dart:typed_data';

import 'hopcast_neighbor.dart';

/// Why [HopcastFlutter.trySendFiles] created no transfer. A refused send
/// creates nothing, sends nothing and **emits no transfer event**.
enum HopcastSendRefusalReason {
  /// The SDK is not built, not provisioned, or released.
  notReady,

  /// No readable, non-empty file among `filePaths`.
  sourceUnreadable,

  /// None of the recipients is connected or known (or the list is empty).
  /// Since 0.7.2 a recipient that is discovered but not linked yet does not
  /// cause this refusal: the SDK connects to it by itself (≤ 25 s, then
  /// `transferFailed` with `connectionTimeout`).
  noConnectedRecipient,

  /// A recipient is reachable over Bluetooth only, no Wi-Fi channel can be
  /// brought up with it ([HopcastPeerInfo.canUpgradeToWifi] `false`: iPhone ↔
  /// Android, Wi-Fi off, Android API < 29), and the **total** size of the
  /// files exceeds [HopcastPeerInfo.maxFileBytes]. One such recipient refuses
  /// the whole send. The app decides: shrink the file under the cap, send to
  /// the other recipients only, or give up.
  tooLargeForBluetooth,

  /// A reason this version of the package does not know.
  unknown;

  static HopcastSendRefusalReason parse(String? raw) {
    switch (_normalize(raw)) {
      case 'notready':
        return HopcastSendRefusalReason.notReady;
      case 'sourceunreadable':
        return HopcastSendRefusalReason.sourceUnreadable;
      case 'noconnectedrecipient':
        return HopcastSendRefusalReason.noConnectedRecipient;
      case 'toolargeforbluetooth':
        return HopcastSendRefusalReason.tooLargeForBluetooth;
      default:
        return HopcastSendRefusalReason.unknown;
    }
  }
}

/// Outcome of [HopcastFlutter.trySendFiles]: either [isStarted] with a
/// [transferId] (the outcome then arrives per recipient on
/// [HopcastFlutter.transferEvents]: `stateChanged` finished / cancelled /
/// failed, `transferFailed` with a typed reason), or refused with a
/// [refusalReason] (nothing was created, no event follows).
class HopcastSendFilesResult {
  const HopcastSendFilesResult.started(String this.transferId)
      : refusalReason = null;

  const HopcastSendFilesResult.refused(
      HopcastSendRefusalReason this.refusalReason)
      : transferId = null;

  /// The transfer id, set when [isStarted]. Pass it to
  /// [HopcastFlutter.cancelTransfer].
  final String? transferId;

  /// Why nothing was sent, set when [isRefused].
  final HopcastSendRefusalReason? refusalReason;

  bool get isStarted => transferId != null;
  bool get isRefused => refusalReason != null;

  /// Parses the platform-channel map `{transferId}` / `{refusal}`.
  factory HopcastSendFilesResult.fromMap(Map<dynamic, dynamic>? map) {
    final id = map?['transferId'];
    if (id is String && id.isNotEmpty) {
      return HopcastSendFilesResult.started(id);
    }
    return HopcastSendFilesResult.refused(
        HopcastSendRefusalReason.parse(map?['refusal']?.toString()));
  }

  @override
  bool operator ==(Object other) =>
      other is HopcastSendFilesResult &&
      other.transferId == transferId &&
      other.refusalReason == refusalReason;

  @override
  int get hashCode => Object.hash(transferId, refusalReason);

  @override
  String toString() => isStarted
      ? 'HopcastSendFilesResult.started($transferId)'
      : 'HopcastSendFilesResult.refused(${refusalReason!.name})';
}

/// A small application message received through [HopcastFlutter.appBytes]
/// (sent by a peer with [HopcastFlutter.sendBytes], ≤ 24 000 bytes).
class HopcastAppBytes {
  const HopcastAppBytes({required this.from, required this.bytes});

  /// The sender.
  final HopcastNeighbor from;

  /// The payload, as sent.
  final Uint8List bytes;

  factory HopcastAppBytes.fromMap(Map<dynamic, dynamic> map) {
    final raw = map['bytes'];
    return HopcastAppBytes(
      from: HopcastNeighbor.fromMap(map),
      bytes: raw is Uint8List
          ? raw
          : Uint8List.fromList(((raw as List?) ?? const []).cast<int>()),
    );
  }

  @override
  String toString() =>
      'HopcastAppBytes(${from.displayName}, ${bytes.length} B)';
}

/// What the receiving phone will do about a [HopcastPendingPayload].
enum HopcastPendingUpgrade {
  /// The Wi-Fi channel is being brought up now.
  inProgress,

  /// iOS in the background: fetched when the app returns to the foreground
  /// (or within the short background window, if it succeeds).
  deferredUntilForeground,

  /// No Wi-Fi possible (e.g. Wi-Fi off): the sender will fail.
  unavailable,

  /// A value this version of the package does not know.
  unknown;

  static HopcastPendingUpgrade parse(String? raw) {
    switch (_normalize(raw)) {
      case 'inprogress':
        return HopcastPendingUpgrade.inProgress;
      case 'deferreduntilforeground':
        return HopcastPendingUpgrade.deferredUntilForeground;
      case 'unavailable':
        return HopcastPendingUpgrade.unavailable;
      default:
        return HopcastPendingUpgrade.unknown;
    }
  }
}

/// "A large payload waits for you": a neighbor reachable only over Bluetooth
/// announced a transfer too large for Bluetooth; the regular `invitation`
/// (same [transferId]) follows over Wi-Fi when the channel opens (≤ 10 min).
///
/// Delivered **once per transferId** on [HopcastFlutter.pendingPayloads]: the
/// moment to post a local notification (the plugin posts none).
class HopcastPendingPayload {
  const HopcastPendingPayload({
    required this.transferId,
    required this.sender,
    required this.totalBytes,
    required this.fileCount,
    required this.preferredWifi,
    required this.expiresAt,
    required this.upgrade,
    this.mimeType,
    this.customMetadata,
  });

  final String transferId;
  final HopcastNeighbor sender;
  final int totalBytes;
  final int fileCount;

  /// MIME type of the first file, when known.
  final String? mimeType;

  /// The sender's metadata, when ≤ 2 048 bytes (otherwise `null` here; it
  /// still arrives with the invitation).
  final Uint8List? customMetadata;

  /// Wi-Fi technology the sender proposes: `nw` (iPhone), `p2p` (Wi-Fi
  /// Direct), `aware` (Wi-Fi Aware).
  final String preferredWifi;

  /// When the sender gives up (`connectionTimeout` on its side).
  final DateTime expiresAt;

  final HopcastPendingUpgrade upgrade;

  factory HopcastPendingPayload.fromMap(Map<dynamic, dynamic> map) {
    int asInt(dynamic v) => v is num ? v.toInt() : 0;
    final meta = map['customMetadata'];
    final sender = map['sender'];
    return HopcastPendingPayload(
      transferId: (map['transferId'] ?? '').toString(),
      sender: HopcastNeighbor.fromMap(sender is Map ? sender : const {}),
      totalBytes: asInt(map['totalBytes']),
      fileCount: asInt(map['fileCount']),
      mimeType: map['mimeType']?.toString(),
      customMetadata: meta is Uint8List
          ? meta
          : (meta is List ? Uint8List.fromList(meta.cast<int>()) : null),
      preferredWifi: (map['preferredWifi'] ?? '').toString(),
      expiresAt: DateTime.fromMillisecondsSinceEpoch(asInt(map['expiresAtMs'])),
      upgrade: HopcastPendingUpgrade.parse(map['upgrade']?.toString()),
    );
  }

  @override
  String toString() =>
      'HopcastPendingPayload($transferId from ${sender.displayName}, $totalBytes B, ${upgrade.name})';
}

/// Sender side: "your send waits for Wi-Fi with this recipient". The send
/// ([HopcastFlutter.trySendFiles] → started) was above what Bluetooth carries
/// to [recipient], a Wi-Fi channel can be brought up with it
/// ([HopcastPeerInfo.canUpgradeToWifi]), so the transfer is parked (its state
/// stays `invited`) and the recipient was woken over Bluetooth.
///
/// Emitted on [HopcastFlutter.outgoingPendingPayloads] once per (transfer,
/// recipient) when the send is parked ([upgrade] =
/// [HopcastPendingUpgrade.inProgress] until the recipient answers), and again
/// if the recipient answers that it waits for its foreground
/// ([HopcastPendingUpgrade.deferredUntilForeground]). The outcome then arrives
/// on [HopcastFlutter.transferEvents]: progress once Wi-Fi is up, or
/// `transferFailed` with `connectionTimeout` at [expiresAt] /
/// `tooLargeForBluetooth` when Wi-Fi becomes impossible. Since 0.6.0.
class HopcastOutgoingPendingPayload {
  const HopcastOutgoingPendingPayload({
    required this.transferId,
    required this.recipient,
    required this.expiresAt,
    required this.upgrade,
  });

  /// The id returned by [HopcastFlutter.trySendFiles].
  final String transferId;

  /// The recipient the send waits for.
  final HopcastNeighbor recipient;

  /// When the send gives up (`connectionTimeout`), 10 min after the send.
  final DateTime expiresAt;

  /// What the recipient does about it.
  final HopcastPendingUpgrade upgrade;

  factory HopcastOutgoingPendingPayload.fromMap(Map<dynamic, dynamic> map) {
    final r = map['recipient'];
    final exp = map['expiresAtMs'];
    return HopcastOutgoingPendingPayload(
      transferId: (map['transferId'] ?? '').toString(),
      recipient: HopcastNeighbor.fromMap(r is Map ? r : const {}),
      expiresAt:
          DateTime.fromMillisecondsSinceEpoch(exp is num ? exp.toInt() : 0),
      upgrade: HopcastPendingUpgrade.parse(map['upgrade']?.toString()),
    );
  }

  @override
  String toString() =>
      'HopcastOutgoingPendingPayload($transferId to ${recipient.displayName}, ${upgrade.name})';
}

/// Lower-case, no `_`: accepts `tooLargeForBluetooth`, `TOO_LARGE_FOR_BLUETOOTH`,
/// `TOOLARGEFORBLUETOOTH`.
String _normalize(String? raw) => (raw ?? '').replaceAll('_', '').toLowerCase();
