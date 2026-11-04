/// Kind of a missing integration requirement (mirror of the native
/// `IntegrationRequirement` cases).
enum HopcastIntegrationRequirementKind {
  /// iOS: an `Info.plist` key is missing or empty
  /// ([HopcastIntegrationRequirement.name] = the key, e.g.
  /// `NSBluetoothAlwaysUsageDescription`, `NSLocalNetworkUsageDescription`).
  infoPlistKey,

  /// iOS: `UIBackgroundModes` lacks a mode
  /// ([HopcastIntegrationRequirement.name] = `bluetooth-central` or
  /// `bluetooth-peripheral`).
  backgroundMode,

  /// iOS: `NSBonjourServices` lacks the service
  /// ([HopcastIntegrationRequirement.name] = `_<serviceId>._tcp`).
  bonjourService,

  /// Android: the merged manifest no longer requests a permission the SDK
  /// declares ([HopcastIntegrationRequirement.name] = the full permission
  /// name, e.g. `android.permission.BLUETOOTH_SCAN`). Usually removed with
  /// `tools:node="remove"`.
  manifestPermission,

  /// Android: no service of the app declares
  /// `android:foregroundServiceType="connectedDevice"`
  /// ([HopcastIntegrationRequirement.name] = the suggested service,
  /// `fr.hopcast.sdk.service.HopcastService`;
  /// [HopcastIntegrationRequirement.type] = `connectedDevice`).
  foregroundService,

  /// Android: the device runs an API level below
  /// [HopcastIntegrationRequirement.requiredApiLevel] (26).
  minApiLevel,

  /// A requirement this version of the package does not know.
  unknown;

  static HopcastIntegrationRequirementKind parse(String? raw) {
    for (final k in values) {
      if (k.name == raw) return k;
    }
    return HopcastIntegrationRequirementKind.unknown;
  }
}

/// One integration requirement the host app does not meet. The SDK never
/// degrades silently: while one is missing, the device-to-device engine does
/// not start (see [HopcastIntegrationException]).
class HopcastIntegrationRequirement {
  const HopcastIntegrationRequirement({
    required this.kind,
    this.name,
    this.type,
    this.requiredApiLevel,
    this.actualApiLevel,
    this.description = '',
  });

  final HopcastIntegrationRequirementKind kind;

  /// The `Info.plist` key, background mode, Bonjour service, manifest
  /// permission or foreground service class, depending on [kind].
  final String? name;

  /// [HopcastIntegrationRequirementKind.foregroundService] only: the
  /// foreground service type (`connectedDevice`).
  final String? type;

  /// [HopcastIntegrationRequirementKind.minApiLevel] only.
  final int? requiredApiLevel;

  /// [HopcastIntegrationRequirementKind.minApiLevel] only: the device's API
  /// level.
  final int? actualApiLevel;

  /// Human-readable text from the native SDK (English).
  final String description;

  factory HopcastIntegrationRequirement.fromMap(Map<dynamic, dynamic> map) {
    int? asInt(dynamic v) => v is num ? v.toInt() : null;
    return HopcastIntegrationRequirement(
      kind: HopcastIntegrationRequirementKind.parse(map['kind']?.toString()),
      name: map['name']?.toString(),
      type: map['type']?.toString(),
      requiredApiLevel: asInt(map['required']),
      actualApiLevel: asInt(map['actual']),
      description: (map['description'] ?? '').toString(),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is HopcastIntegrationRequirement &&
      other.kind == kind &&
      other.name == name &&
      other.type == type &&
      other.requiredApiLevel == requiredApiLevel &&
      other.actualApiLevel == actualApiLevel;

  @override
  int get hashCode =>
      Object.hash(kind, name, type, requiredApiLevel, actualApiLevel);

  @override
  String toString() {
    switch (kind) {
      case HopcastIntegrationRequirementKind.infoPlistKey:
        return 'Info.plist: $name';
      case HopcastIntegrationRequirementKind.backgroundMode:
        return 'Info.plist: UIBackgroundModes must contain $name';
      case HopcastIntegrationRequirementKind.bonjourService:
        return 'Info.plist: NSBonjourServices must contain $name';
      case HopcastIntegrationRequirementKind.manifestPermission:
        return 'AndroidManifest: permission $name';
      case HopcastIntegrationRequirementKind.foregroundService:
        return 'AndroidManifest: a <service> with '
            'android:foregroundServiceType="$type" (e.g. $name)';
      case HopcastIntegrationRequirementKind.minApiLevel:
        return 'Android API level $requiredApiLevel (device runs $actualApiLevel)';
      case HopcastIntegrationRequirementKind.unknown:
        return description.isEmpty ? 'unknown requirement' : description;
    }
  }
}

/// The host app does not meet the SDK's integration requirements: [missing]
/// names every item. Mirror of the native `HopcastIntegrationError` (iOS) /
/// `HopcastIntegrationException` (Android).
///
/// Reported by [HopcastFlutter.integrationError] after
/// [HopcastFlutter.build], thrown by [HopcastFlutter.buildOrThrow]. While it
/// is set the device-to-device engine does not exist: `startSharing`,
/// `enableOnlineMode` do nothing, `trySendFiles` returns
/// `refused(notReady)`. Provisioning keeps working. It is a build /
/// configuration problem (fix `Info.plist` or `AndroidManifest.xml` and
/// relaunch), never a user choice: runtime permissions the user has not
/// granted are reported by [HopcastFlutter.missingPermissions] instead.
class HopcastIntegrationException implements Exception {
  const HopcastIntegrationException(this.missing, {this.message});

  /// Every missing requirement, never empty.
  final List<HopcastIntegrationRequirement> missing;

  /// The native message, when provided.
  final String? message;

  /// Parses the platform-channel map `{missing: [...], message}`.
  factory HopcastIntegrationException.fromMap(Map<dynamic, dynamic> map) {
    return HopcastIntegrationException(
      List.unmodifiable(((map['missing'] as List?) ?? const [])
          .whereType<Map>()
          .map(HopcastIntegrationRequirement.fromMap)),
      message: map['message']?.toString(),
    );
  }

  @override
  String toString() =>
      'HopcastIntegrationException: Hopcast SDK integration incomplete — '
      'missing: ${missing.join('; ')}';
}
