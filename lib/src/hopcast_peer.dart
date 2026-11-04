import 'hopcast_neighbor.dart';

/// Platform of a peer, as announced in its Bluetooth HELLO.
enum HopcastPeerPlatform {
  ios,
  android,

  /// Not announced (e.g. not seen over Bluetooth yet) or not recognised.
  unknown;

  static HopcastPeerPlatform parse(String? raw) {
    switch (raw) {
      case 'ios':
        return HopcastPeerPlatform.ios;
      case 'android':
        return HopcastPeerPlatform.android;
      default:
        return HopcastPeerPlatform.unknown;
    }
  }
}

/// A link established **now** with a peer.
enum HopcastPeerLink {
  wifi,
  bluetooth;

  static HopcastPeerLink? parse(String? raw) {
    switch (raw) {
      case 'wifi':
        return HopcastPeerLink.wifi;
      case 'bluetooth':
        return HopcastPeerLink.bluetooth;
      default:
        return null;
    }
  }
}

/// What a neighbor can do right now (mirror of the native `PeerInfo`).
///
/// The SDK **proposes**, the app **decides**: read [maxFileBytes] before
/// sending media to a Bluetooth-only peer and shrink it, wait for Wi-Fi or
/// give up — the SDK holds no such policy. A send above the cap is either
/// parked until Wi-Fi comes up ([canUpgradeToWifi] `true`, same-platform peer)
/// or refused with [HopcastSendRefusalReason.tooLargeForBluetooth]
/// ([canUpgradeToWifi] `false`, e.g. iPhone ↔ Android).
///
/// Reported in the automatic mode (the default). With a deprecated migration
/// transport (`androidNearby`, `iosMultipeer`, `iosNetworkAndMultipeer`) there
/// is none.
class HopcastPeerInfo {
  const HopcastPeerInfo({
    required this.platform,
    required this.links,
    required this.wifiCapabilities,
    required this.maxFileBytes,
    required this.isForeground,
    this.canUpgradeToWifi = false,
    this.alias,
  });

  /// iOS / Android, from the peer's Bluetooth HELLO.
  final HopcastPeerPlatform platform;

  /// Links established now (Wi-Fi, Bluetooth).
  final Set<HopcastPeerLink> links;

  /// Wi-Fi technologies the peer offers: `wifi:nw` (iOS Network.framework /
  /// AWDL), `wifi:p2p` (Android Wi-Fi Direct), `wifi:aware` (Android Wi-Fi
  /// Aware).
  final Set<String> wifiCapabilities;

  /// Largest **total** size (sum of the files of one send) sendable to this
  /// peer **now**, in bytes. `null` = no limit (a Wi-Fi channel is open).
  /// Over Bluetooth it is `min(local cap, peer cap)` (256 KiB by default).
  final int? maxFileBytes;

  /// Whether the peer app is in the foreground (last HELLO / STATE).
  final bool isForeground;

  /// `true`: a Wi-Fi channel is open or can be brought up with this peer, so a
  /// send above [maxFileBytes] **waits for Wi-Fi** (sender notified on
  /// [HopcastFlutter.outgoingPendingPayloads]). `false` (iPhone ↔ Android,
  /// Wi-Fi off, Android API < 29): a send above [maxFileBytes] is refused
  /// with [HopcastSendRefusalReason.tooLargeForBluetooth]. Since 0.6.0.
  final bool canUpgradeToWifi;

  /// Human name announced by the peer when [HopcastNeighbor.displayName] is a
  /// technical id (online / hybrid modes advertise the backend device id);
  /// `null` otherwise. Display `alias ?? displayName`
  /// ([HopcastPeer.label]). Since 0.6.0.
  final String? alias;

  /// A Wi-Fi link is up now.
  bool get hasWifi => links.contains(HopcastPeerLink.wifi);

  /// A Bluetooth link is up now.
  bool get hasBluetooth => links.contains(HopcastPeerLink.bluetooth);

  /// Whether a send of [totalBytes] would fit right now (`true` when there is
  /// no limit). Purely informative: the authoritative answer is
  /// [HopcastFlutter.trySendFiles].
  bool fits(int totalBytes) {
    final cap = maxFileBytes;
    return cap == null || totalBytes <= cap;
  }

  /// Whether a send of [totalBytes] would be refused with
  /// [HopcastSendRefusalReason.tooLargeForBluetooth]: above the cap and no
  /// Wi-Fi possible. Purely informative, like [fits].
  bool wouldBeRefused(int totalBytes) =>
      !fits(totalBytes) && !canUpgradeToWifi;

  factory HopcastPeerInfo.fromMap(Map<dynamic, dynamic> map) {
    final links = <HopcastPeerLink>{};
    for (final l in (map['links'] as List?) ?? const []) {
      final parsed = HopcastPeerLink.parse(l?.toString());
      if (parsed != null) links.add(parsed);
    }
    final caps = ((map['wifiCapabilities'] as List?) ?? const [])
        .map((e) => e.toString())
        .toSet();
    final max = map['maxFileBytes'];
    return HopcastPeerInfo(
      platform: HopcastPeerPlatform.parse(map['platform']?.toString()),
      links: Set.unmodifiable(links),
      wifiCapabilities: Set.unmodifiable(caps),
      maxFileBytes: max is num ? max.toInt() : null,
      isForeground: map['isForeground'] == true,
      canUpgradeToWifi: map['canUpgradeToWifi'] == true,
      alias: (map['alias'] is String && (map['alias'] as String).isNotEmpty)
          ? map['alias'] as String
          : null,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is HopcastPeerInfo &&
      other.platform == platform &&
      other.maxFileBytes == maxFileBytes &&
      other.isForeground == isForeground &&
      other.canUpgradeToWifi == canUpgradeToWifi &&
      other.alias == alias &&
      other.links.length == links.length &&
      other.links.containsAll(links) &&
      other.wifiCapabilities.length == wifiCapabilities.length &&
      other.wifiCapabilities.containsAll(wifiCapabilities);

  @override
  int get hashCode => Object.hash(
        platform,
        maxFileBytes,
        isForeground,
        canUpgradeToWifi,
        alias,
        Object.hashAllUnordered(links),
        Object.hashAllUnordered(wifiCapabilities),
      );

  @override
  String toString() =>
      'HopcastPeerInfo(${platform.name}, links=${links.map((l) => l.name).toList()}, '
      'wifi=$wifiCapabilities, maxFileBytes=$maxFileBytes, '
      'canUpgradeToWifi=$canUpgradeToWifi, foreground=$isForeground'
      '${alias == null ? '' : ', alias=$alias'})';
}

/// A nearby device with its current capabilities, as emitted by
/// [HopcastFlutter.peers].
class HopcastPeer {
  const HopcastPeer({required this.neighbor, this.info});

  /// Same `endpointId` / `displayName` as in [HopcastFlutter.neighbors].
  final HopcastNeighbor neighbor;

  /// Capabilities; `null` with a deprecated migration transport or before
  /// the first Bluetooth HELLO.
  final HopcastPeerInfo? info;

  String get endpointId => neighbor.endpointId;
  String get displayName => neighbor.displayName;

  /// The name to show in a UI: [HopcastPeerInfo.alias] when the peer
  /// announced one (online / hybrid modes), else [displayName].
  String get label => info?.alias ?? neighbor.displayName;

  HopcastPeerPlatform get platform =>
      info?.platform ?? HopcastPeerPlatform.unknown;

  factory HopcastPeer.fromMap(Map<dynamic, dynamic> map) {
    final info = map['info'];
    return HopcastPeer(
      neighbor: HopcastNeighbor.fromMap(map),
      info: info is Map ? HopcastPeerInfo.fromMap(info) : null,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is HopcastPeer && other.neighbor == neighbor && other.info == info;

  @override
  int get hashCode => Object.hash(neighbor, info);

  @override
  String toString() => 'HopcastPeer($displayName, $endpointId, $info)';
}
