/// Why the native SDK shut itself down — mirror of the native
/// `SdkDisabledReason` (iOS `.sdkKeyRevoked`, Android `SDK_KEY_REVOKED`).
/// Since 0.7.2.
enum HopcastSdkDisabledReason {
  /// The backend answered `403 {"error":"sdk key revoked"}` on the token
  /// refresh: the tenant revoked the SDK key this build embeds. Only a build
  /// shipping a **new** key brings the SDK back
  /// ([HopcastFlutter.provision] with that key).
  sdkKeyRevoked,

  /// A reason this plugin version does not know yet.
  unknown;

  /// Wire name used on the `hopcast/sdkDisabled` channel.
  String get wire => name;

  static HopcastSdkDisabledReason parse(Object? raw) {
    for (final v in HopcastSdkDisabledReason.values) {
      if (v.name == raw) return v;
    }
    return HopcastSdkDisabledReason.unknown;
  }

  /// Decodes a `hopcast/sdkDisabled` event (`{"reason": "sdkKeyRevoked"}`).
  static HopcastSdkDisabledReason fromEvent(Object? event) =>
      parse(event is Map ? event['reason'] : null);
}
