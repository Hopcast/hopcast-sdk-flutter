import Foundation
import HopcastKit

/// Arguments of the Dart `build()`, kept as plist-compatible primitives so that the last
/// successful configuration can be persisted and replayed by ``HopcastEarlyBuild``.
struct HopcastBuildConfig: Equatable {
    static let defaultDeviceId = "HopcastDevice"
    static let defaultServiceId = "hopcast"

    var deviceId: String
    var serviceId: String
    /// "offlineOnly" | "onlineOnly" | "hybrid"
    var mode: String
    var brokerUrl: String?
    var isSecondaryFcm: Bool
    var runAsService: Bool
    /// Deprecated migration escape hatch (Dart wire value), nil = automatic mode.
    var offlineTransport: String?
    var bluetoothMaxFileBytes: Int?
    var backgroundWifiUpgrade: Bool?

    init(dartArgs args: [String: Any]) {
        let id = (args["deviceId"] as? String) ?? ""
        let service = (args["serviceId"] as? String) ?? ""
        deviceId = id.isEmpty ? Self.defaultDeviceId : id
        serviceId = service.isEmpty ? Self.defaultServiceId : service
        switch args["mode"] as? String {
        case "onlineOnly": mode = "onlineOnly"
        case "hybrid": mode = "hybrid"
        default: mode = "offlineOnly"
        }
        let online = args["onlineConfig"] as? [String: Any]
        brokerUrl = (online?["brokerUrl"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        isSecondaryFcm = (online?["isSecondaryFcm"] as? Bool) ?? true
        runAsService = (online?["runAsService"] as? Bool) ?? false
        offlineTransport = args["offlineTransport"] as? String
        bluetoothMaxFileBytes = (args["bluetoothMaxFileBytes"] as? NSNumber)?.intValue
        backgroundWifiUpgrade = (args["backgroundWifiUpgrade"] as? NSNumber)?.boolValue
    }

    /// Restores a persisted configuration; nil if it is not a valid one.
    init?(plist: [String: Any]) {
        guard plist["v"] as? Int == 1, let id = plist["deviceId"] as? String,
              let service = plist["serviceId"] as? String else { return nil }
        var args: [String: Any] = ["deviceId": id, "serviceId": service, "mode": plist["mode"] ?? "offlineOnly"]
        var online: [String: Any] = [
            "isSecondaryFcm": plist["isSecondaryFcm"] as? Bool ?? true,
            "runAsService": plist["runAsService"] as? Bool ?? false,
        ]
        if let b = plist["brokerUrl"] { online["brokerUrl"] = b }
        args["onlineConfig"] = online
        if let t = plist["offlineTransport"] { args["offlineTransport"] = t }
        if let c = plist["bluetoothMaxFileBytes"] { args["bluetoothMaxFileBytes"] = c }
        if let u = plist["backgroundWifiUpgrade"] { args["backgroundWifiUpgrade"] = u }
        self.init(dartArgs: args)
    }

    var plist: [String: Any] {
        var m: [String: Any] = [
            "v": 1, "deviceId": deviceId, "serviceId": serviceId, "mode": mode,
            "isSecondaryFcm": isSecondaryFcm, "runAsService": runAsService,
        ]
        if let b = brokerUrl { m["brokerUrl"] = b }
        if let t = offlineTransport { m["offlineTransport"] = t }
        if let c = bluetoothMaxFileBytes { m["bluetoothMaxFileBytes"] = c }
        if let u = backgroundWifiUpgrade { m["backgroundWifiUpgrade"] = u }
        return m
    }

    var sdkMode: Mode {
        switch mode {
        case "onlineOnly": return .onlineOnly
        case "hybrid": return .hybrid
        default: return .offlineOnly
        }
    }

    var sdkOnlineConfig: OnlineConfig {
        OnlineConfig(brokerUrl: brokerUrl.flatMap { URL(string: $0) } ?? OnlineConfig.defaultBrokerUrl,
                     isSecondaryFcm: isSecondaryFcm, runAsService: runAsService)
    }
}

/// Early native build for Bluetooth background relaunches (0.6.0-rc2).
///
/// iOS relaunches a terminated app in the background for a Bluetooth event (CoreBluetooth state
/// restoration). HopcastKit must then be built during launch, before Dart runs (with the scene /
/// implicit-engine templates Dart may not run at all in such a launch). This class rebuilds the
/// SDK from the configuration of the **last successful Dart `build()`** (persisted in
/// `UserDefaults`, forgotten by `release()`), registers the bridge listeners and, if sharing was
/// on and the device is provisioned, restarts it. Events that arrive before Dart listens
/// (pending payloads, invitations) are kept by the bridge and replayed to the first listener.
///
/// Triggered automatically, once per process, from `UIApplicationDidFinishLaunchingNotification`
/// (see `HopcastEarlyLoad.m`) and from plugin registration. A host app may also call
/// `HopcastEarlyBuild.runIfNeeded()` itself at the top of
/// `application(_:didFinishLaunchingWithOptions:)`. Opt out with the `Info.plist` key
/// `HopcastEarlyBuild` = `NO`.
@objc(HopcastEarlyBuild)
public final class HopcastEarlyBuild: NSObject {
    static let configKey = "fr.hopcast.flutter.lastBuildConfig"
    static let sharingKey = "fr.hopcast.flutter.sharingRequested"

    private static var done = false

    /// Builds the SDK from the last persisted configuration, if any. Idempotent; main thread.
    @objc public static func runIfNeeded() {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { runIfNeeded() }
            return
        }
        guard !done else { return }
        done = true
        if let flag = Bundle.main.object(forInfoDictionaryKey: "HopcastEarlyBuild") as? Bool, !flag { return }
        guard let raw = UserDefaults.standard.dictionary(forKey: configKey),
              let config = HopcastBuildConfig(plist: raw) else { return }
        HopcastBridge.shared.buildEarly(config, startSharing: UserDefaults.standard.bool(forKey: sharingKey))
    }

    static func persist(_ config: HopcastBuildConfig?) {
        if let config = config {
            UserDefaults.standard.set(config.plist, forKey: configKey)
        } else {
            UserDefaults.standard.removeObject(forKey: configKey)
            UserDefaults.standard.removeObject(forKey: sharingKey)
        }
    }

    static func persistSharing(_ on: Bool) {
        UserDefaults.standard.set(on, forKey: sharingKey)
    }
}
