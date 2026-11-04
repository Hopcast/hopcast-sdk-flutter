/// Why a transfer (or one file of it) failed — typed mirror of the native
/// `TransferErrorReason`, identical on both platforms.
///
/// The wire form is the Swift case name on both platforms (`peerDisconnected`,
/// `connectionTimeout`…); older upper-case spellings (`PEER_DISCONNECTED`,
/// `PEERDISCONNECTED`) are accepted too.
enum HopcastTransferErrorReason {
  /// The recipient / sender left during the transfer.
  peerDisconnected,

  /// The receiver rejected the invitation (sender side; was `cancelled`
  /// without reason before 0.6.0).
  invitationRejected,

  /// The source file disappeared or became unreadable **after** the transfer
  /// started.
  sourceUnreadable,

  /// The receiver could not write the file.
  storageFailure,

  /// Link or stream failure, or no progress for 10 s (progress watchdog).
  payloadFailure,

  /// Too large for Bluetooth and no Wi-Fi possible, found out **after** the
  /// send started: the recipient cannot bring Wi-Fi up (e.g. its Wi-Fi is
  /// off), stopped offering any shared Wi-Fi technology while the send
  /// waited, or the Wi-Fi channel was lost before the file left. Also emitted
  /// for every recipient by the deprecated `sendFiles` when the payload is
  /// over the Bluetooth cap of an iPhone ↔ Android pair. Since 0.6.0.
  tooLargeForBluetooth,

  /// Cancelled through the API ([HopcastFlutter.cancelTransfer]).
  cancelled,

  /// The Wi-Fi channel announced by a Bluetooth `pending` never came up
  /// before expiry (10 min); Android Nearby: bulk peer never connected.
  connectionTimeout,

  /// Android Nearby only: no progress within the transfer watchdog.
  stalled,

  /// Online mode: backend error.
  backendError,

  /// Online mode: control-channel error.
  controlChannelError,

  /// Unclassified, or a reason this version of the package does not know.
  unknown;

  /// Parses any spelling (`connectionTimeout`, `CONNECTION_TIMEOUT`,
  /// `CONNECTIONTIMEOUT`); `null` input gives `null`.
  static HopcastTransferErrorReason? parse(String? raw) {
    if (raw == null || raw.isEmpty) return null;
    final n = raw.replaceAll('_', '').toLowerCase();
    for (final r in values) {
      if (r.name.toLowerCase() == n) return r;
    }
    return HopcastTransferErrorReason.unknown;
  }
}

/// Per-recipient transfer state (mirror of the native `TransferState`),
/// carried by [HopcastTransferType.stateChanged] events.
enum HopcastTransferState {
  idle,

  /// Invitation sent / received, not answered yet. Also while a large send
  /// waits for the Wi-Fi channel announced over Bluetooth.
  invited,
  accepted,
  inProgress,

  /// Terminal: delivered.
  finished,

  /// Terminal: cancelled through [HopcastFlutter.cancelTransfer] (either side).
  /// Nothing else follows for that transfer.
  cancelled,

  /// Terminal: failed — the `transferFailed` event carries the typed reason.
  failed,

  /// A state this version of the package does not know.
  unknown;

  bool get isTerminal =>
      this == finished || this == cancelled || this == failed;

  static HopcastTransferState parse(String? raw) {
    final n = (raw ?? '')
        .replaceAll('_', '')
        .toLowerCase()
        .replaceFirst('transfer', '');
    for (final s in values) {
      if (s.name.toLowerCase() == n) return s;
    }
    return HopcastTransferState.unknown;
  }
}

/// The kind of a transfer lifecycle event delivered on
/// [HopcastFlutter.transferEvents] (or as the `type` key of the raw
/// [HopcastFlutter.transfers] maps).
enum HopcastTransferType {
  /// An incoming transfer is requesting approval (receiver side, MANUAL policy).
  /// Answer with [HopcastFlutter.acceptTransfer] / [HopcastFlutter.rejectTransfer].
  invitation,

  /// A multi-file / multi-peer send has started (sender side).
  bulkStarted,

  /// Aggregate byte progress for a transfer.
  transferProgress,

  /// Byte progress for a single file within a transfer.
  fileProgress,

  /// A single file finished; [HopcastTransferEvent.localPath] points to it (receiver).
  fileCompleted,

  /// A single file failed.
  fileFailed,

  /// The whole transfer failed (for [HopcastTransferEvent.peerName]);
  /// [HopcastTransferEvent.errorReason] says why.
  transferFailed,

  /// Per-recipient state change ([HopcastTransferEvent.state]): the place to
  /// observe terminal outcomes (`finished`, `cancelled`, `failed`) of a
  /// [HopcastFlutter.trySendFiles] send. Since 0.6.0.
  stateChanged,

  /// A multi-peer send finished; see [HopcastTransferEvent.outcomes] for the
  /// per-recipient result.
  bulkFinished,

  /// An event type this version of the package does not map — ignore it.
  unknown;

  static HopcastTransferType parse(String? raw) {
    switch (raw) {
      case 'invitation':
        return HopcastTransferType.invitation;
      case 'bulkStarted':
        return HopcastTransferType.bulkStarted;
      case 'transferProgress':
        return HopcastTransferType.transferProgress;
      case 'fileProgress':
        return HopcastTransferType.fileProgress;
      case 'fileCompleted':
        return HopcastTransferType.fileCompleted;
      case 'fileFailed':
        return HopcastTransferType.fileFailed;
      case 'transferFailed':
        return HopcastTransferType.transferFailed;
      case 'bulkFinished':
        return HopcastTransferType.bulkFinished;
      case 'stateChanged':
        return HopcastTransferType.stateChanged;
      default:
        return HopcastTransferType.unknown;
    }
  }
}

/// The result of a send towards a single recipient, part of a
/// [HopcastTransferType.bulkFinished] event.
class HopcastTransferOutcome {
  const HopcastTransferOutcome({
    required this.peerName,
    required this.status,
    this.reason,
    this.reasonCode,
  });

  /// Display name of the recipient.
  final String peerName;

  /// `SUCCESS` or `FAILED` (opaque enum name from the native SDK).
  final String status;

  /// Failure reason when [status] is `FAILED` (opaque, platform-specific
  /// spelling), else null.
  @Deprecated('Use errorReason (typed, same on both platforms). '
      'Will be removed in 1.0.')
  final String? reason;

  /// Cross-platform wire form of the failure reason (`peerDisconnected`…),
  /// when the native bridge provides it (0.6.0+).
  final String? reasonCode;

  bool get isSuccess => status == 'SUCCESS';

  /// Typed failure reason when [status] is `FAILED`, else null.
  HopcastTransferErrorReason? get errorReason =>
      // ignore: deprecated_member_use_from_same_package
      HopcastTransferErrorReason.parse(reasonCode ?? reason);

  factory HopcastTransferOutcome.fromMap(Map<dynamic, dynamic> map) =>
      HopcastTransferOutcome(
        peerName: (map['peerName'] ?? '').toString(),
        status: (map['status'] ?? '').toString(),
        reason: map['reason']?.toString(),
        reasonCode: map['reasonCode']?.toString(),
      );
}

/// A strongly-typed view over a `hopcast/transfers` event map.
///
/// The raw map is still available through [HopcastFlutter.transfers]; this class
/// is a convenience wrapper produced by [HopcastFlutter.transferEvents]. Only the
/// fields relevant to a given [type] are populated (see the event table in the
/// README / API reference).
class HopcastTransferEvent {
  const HopcastTransferEvent({
    required this.type,
    required this.isReceiver,
    this.transferId,
    this.peerName,
    this.endpointId,
    this.fileName,
    this.localPath,
    this.reason,
    this.reasonCode,
    this.state,
    this.bytesTransferred,
    this.totalBytes,
    this.fileIndex,
    this.fileTotal,
    this.totalPeers,
    this.totalFiles,
    this.senderName,
    this.fileCount,
    this.meta,
    this.outcomes,
  });

  /// The event kind. Prefer switching on this rather than on the raw string.
  final HopcastTransferType type;

  /// True when this device is the receiver of the transfer, false when sender.
  final bool isReceiver;

  final String? transferId;

  /// Display name of the peer (the other side of the transfer).
  final String? peerName;

  /// `endpointId` of the peer, when the native bridge provides it (0.6.0+;
  /// absent on the iOS legacy `bulkStarted` / `bulkFinished` bracket).
  final String? endpointId;

  final String? fileName;

  /// Absolute path of a received file (populated on
  /// [HopcastTransferType.fileCompleted], receiver side).
  final String? localPath;

  /// Opaque failure reason (on `*Failed` events), platform-specific spelling
  /// (`PEER_DISCONNECTED` on Android, `PEERDISCONNECTED` on iOS).
  @Deprecated('Use errorReason (typed, same on both platforms). '
      'Will be removed in 1.0.')
  final String? reason;

  /// Cross-platform wire form of the failure reason (`peerDisconnected`,
  /// `connectionTimeout`…), on `*Failed` events (0.6.0+).
  final String? reasonCode;

  /// New per-recipient state, on [HopcastTransferType.stateChanged] events.
  final HopcastTransferState? state;

  /// Typed failure reason, on `transferFailed` / `fileFailed` events.
  HopcastTransferErrorReason? get errorReason =>
      // ignore: deprecated_member_use_from_same_package
      HopcastTransferErrorReason.parse(reasonCode ?? reason);

  final int? bytesTransferred;
  final int? totalBytes;
  final int? fileIndex;
  final int? fileTotal;
  final int? totalPeers;
  final int? totalFiles;

  // --- Incoming invitation only (type == invitation) ---
  final String? senderName;
  final int? fileCount;

  /// Free-form metadata string set by the sender in [HopcastFlutter.sendFiles].
  final String? meta;

  // --- bulkFinished only ---
  final List<HopcastTransferOutcome>? outcomes;

  factory HopcastTransferEvent.fromMap(Map<dynamic, dynamic> map) {
    int? asInt(dynamic v) => (v is num) ? v.toInt() : null;
    final rawOutcomes = map['outcomes'];
    return HopcastTransferEvent(
      type: HopcastTransferType.parse(map['type']?.toString()),
      isReceiver: map['isReceiver'] == true,
      transferId: map['transferId']?.toString(),
      peerName: map['peerName']?.toString(),
      endpointId: map['endpointId']?.toString(),
      fileName: map['fileName']?.toString(),
      localPath: map['localPath']?.toString(),
      reason: map['reason']?.toString(),
      reasonCode: map['reasonCode']?.toString(),
      state: map['state'] == null
          ? null
          : HopcastTransferState.parse(map['state'].toString()),
      bytesTransferred: asInt(map['bytesTransferred']),
      totalBytes: asInt(map['totalBytes']),
      fileIndex: asInt(map['fileIndex']),
      fileTotal: asInt(map['fileTotal']),
      totalPeers: asInt(map['totalPeers']),
      totalFiles: asInt(map['totalFiles']),
      senderName: map['senderName']?.toString(),
      fileCount: asInt(map['fileCount']),
      meta: map['meta']?.toString(),
      outcomes: rawOutcomes is List
          ? rawOutcomes
              .whereType<Map>()
              .map(HopcastTransferOutcome.fromMap)
              .toList(growable: false)
          : null,
    );
  }

  bool get isInvitation => type == HopcastTransferType.invitation;
  bool get isFileCompleted => type == HopcastTransferType.fileCompleted;
  bool get isBulkFinished => type == HopcastTransferType.bulkFinished;
  bool get isFailed =>
      type == HopcastTransferType.transferFailed ||
      type == HopcastTransferType.fileFailed;

  /// A [HopcastTransferType.stateChanged] event with a terminal [state].
  bool get isTerminalState =>
      type == HopcastTransferType.stateChanged && (state?.isTerminal ?? false);

  /// At least one recipient received successfully (bulkFinished).
  bool get anyOutcomeSuccess => (outcomes ?? const []).any((o) => o.isSuccess);

  /// The transfer was rejected (receiver declined, or the sender was blocked).
  bool get wasRejected {
    if (errorReason == HopcastTransferErrorReason.invitationRejected) {
      return true;
    }
    return (outcomes ?? const []).any(
        (o) => o.errorReason == HopcastTransferErrorReason.invitationRejected);
  }

  /// Progress fraction in `[0, 1]`, or null when indeterminate.
  double? get progressFraction {
    final total = totalBytes;
    final done = bytesTransferred;
    if (total == null || done == null || total <= 0) return null;
    return (done / total).clamp(0.0, 1.0);
  }

  @override
  String toString() =>
      'HopcastTransferEvent(${type.name}, receiver=$isReceiver, peer=$peerName)';
}
