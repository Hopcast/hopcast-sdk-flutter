import Flutter
import UIKit
import HopcastKit

/// Flutter plugin (iOS) exposing the Hopcast bridge through one MethodChannel and two
/// EventChannels (discovered neighbours + transfer events). Mirrors EXACTLY the
/// `HopcastPlugin.kt` (Android) contract: same channel and method names.
///
///   MethodChannel  "hopcast/methods"
///   EventChannel   "hopcast/neighbors"   -> [ {endpointId, displayName} ]
///   EventChannel   "hopcast/transfers"   -> typed maps ("type": invitation, transferProgress…)
///   (+ peers, appBytes, pendingPayloads, outgoingPendingPayloads, online, handoffs, sdkDisabled)
///
/// Auto-registered by the Flutter plugin loader (the pubspec declares
/// `ios: pluginClass: HopcastPlugin`) — nothing to add in the host `AppDelegate`.
///
/// Early build (0.6.0-rc2): iOS may relaunch the app in the background for a Bluetooth event
/// (CoreBluetooth state restoration); the SDK must then exist before `didFinishLaunching`
/// returns, long before Dart runs. `HopcastEarlyBuild` (see `HopcastEarlyLoad.m`) rebuilds the
/// SDK from the configuration of the last successful Dart `build()` at that point, by itself.
public class HopcastPlugin: NSObject, FlutterPlugin {

    private static let methods = "hopcast/methods"
    private static let neighbors = "hopcast/neighbors"
    private static let transfers = "hopcast/transfers"
    private static let online = "hopcast/online"
    private static let handoffs = "hopcast/handoffs"
    private static let peers = "hopcast/peers"
    private static let appBytes = "hopcast/appBytes"
    private static let pendingPayloads = "hopcast/pendingPayloads"
    private static let outgoingPendingPayloads = "hopcast/outgoingPendingPayloads"
    private static let sdkDisabled = "hopcast/sdkDisabled"

    public static func register(with registrar: FlutterPluginRegistrar) {
        // Classic templates register plugins inside didFinishLaunching: build early from here
        // too (idempotent; the didFinishLaunching notification covers the scene / implicit
        // engine templates, where registration may happen later or not at all in background).
        HopcastEarlyBuild.runIfNeeded()
        let messenger = registrar.messenger()

        let instance = HopcastPlugin()
        let methodChannel = FlutterMethodChannel(name: methods, binaryMessenger: messenger)
        registrar.addMethodCallDelegate(instance, channel: methodChannel)

        let neighborsChannel = FlutterEventChannel(name: neighbors, binaryMessenger: messenger)
        neighborsChannel.setStreamHandler(NeighborsStreamHandler())

        let transfersChannel = FlutterEventChannel(name: transfers, binaryMessenger: messenger)
        transfersChannel.setStreamHandler(TransfersStreamHandler())

        let onlineChannel = FlutterEventChannel(name: online, binaryMessenger: messenger)
        onlineChannel.setStreamHandler(OnlineStreamHandler())

        let handoffsChannel = FlutterEventChannel(name: handoffs, binaryMessenger: messenger)
        handoffsChannel.setStreamHandler(HandoffsStreamHandler())

        // 0.6.0
        FlutterEventChannel(name: peers, binaryMessenger: messenger)
            .setStreamHandler(SinkStreamHandler { HopcastBridge.shared.setPeersSink($0) })
        FlutterEventChannel(name: appBytes, binaryMessenger: messenger)
            .setStreamHandler(SinkStreamHandler { HopcastBridge.shared.setAppBytesSink($0) })
        FlutterEventChannel(name: pendingPayloads, binaryMessenger: messenger)
            .setStreamHandler(SinkStreamHandler { HopcastBridge.shared.setPendingPayloadsSink($0) })
        // 0.6.0-rc2
        FlutterEventChannel(name: outgoingPendingPayloads, binaryMessenger: messenger)
            .setStreamHandler(SinkStreamHandler { HopcastBridge.shared.setOutgoingPendingPayloadsSink($0) })
        // 0.7.2 — kill switch
        FlutterEventChannel(name: sdkDisabled, binaryMessenger: messenger)
            .setStreamHandler(SinkStreamHandler { HopcastBridge.shared.setSdkDisabledSink($0) })
    }

    public func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
        let bridge = HopcastBridge.shared
        let args = call.arguments as? [String: Any]

        switch call.method {
        case "build":
            // serviceId MUST match the NSBonjourServices entry (_<serviceId>._tcp) in the host
            // Info.plist. "autoDisconnectAfterTransfer" and "keepSharingInBackground" are
            // Android-only and deliberately ignored: iOS links stay open until
            // stopSharing/release, and background Bluetooth comes from the Info.plist
            // background modes.
            let config = HopcastBuildConfig(dartArgs: args ?? [:])
            bridge.buildFromDart(config)
            var answer: [String: Any] = [:]
            if let error = bridge.integrationErrorMap() { answer["integrationError"] = error }
            result(answer)

        case "integrationError":
            result(bridge.integrationErrorMap())

        case "getMissingPermissions":
            // iOS has no runtime permission to request: the system prompts for Bluetooth and
            // Local Network on first use. Missing Info.plist keys are integration errors.
            result([String]())

        case "provision":
            guard let sdkKey = args?["sdkKey"] as? String, !sdkKey.isEmpty,
                  let userId = args?["userId"] as? String, !userId.isEmpty else {
                result(FlutterError(code: "BAD_ARGS", message: "provision requires sdkKey and userId", details: nil))
                return
            }
            guard bridge.isBuilt() else {
                result(FlutterError(code: "NOT_BUILT", message: "Call build() before provision()", details: nil))
                return
            }
            bridge.provision(sdkKey: sdkKey, userId: userId) { r in
                DispatchQueue.main.async {
                    switch r {
                    case .success:
                        result(true)
                    case .failure(let error):
                        result(FlutterError(code: "PROVISION_FAILED", message: error.localizedDescription,
                                            details: HopcastPlugin.identityErrorDetails(error)))
                    }
                }
            }

        case "isProvisioned":
            result(bridge.isProvisioned())

        case "isDisabled":
            result(bridge.isDisabled())

        case "clearIdentity":
            bridge.clearIdentity()
            result(nil)

        case "deviceUuid":
            result(bridge.deviceUuid())

        case "getMode":
            result(bridge.modeName())

        case "enableOnlineMode":
            bridge.enableOnlineMode()
            result(nil)

        case "disableOnlineMode":
            bridge.disableOnlineMode()
            result(nil)

        case "reportDownloadedFile":
            bridge.reportDownloadedFile(
                infraType: (args?["infraType"] as? String) ?? "",
                contentIds: (args?["contentIds"] as? [String]) ?? [])
            result(nil)

        case "reportRemovedFile":
            bridge.reportRemovedFile(contentIds: (args?["contentIds"] as? [String]) ?? [])
            result(nil)

        case "declareNeed":
            guard let contentId = args?["contentId"] as? String, !contentId.isEmpty,
                  let ttl = args?["ttlSeconds"] as? Int else {
                result(FlutterError(code: "BAD_ARGS", message: "declareNeed requires contentId and ttlSeconds", details: nil))
                return
            }
            result(bridge.declareNeed(contentId: contentId, ttlSeconds: ttl))

        case "cancelNeed":
            if let id = args?["needId"] as? String { bridge.cancelNeed(needId: id) }
            result(nil)

        case "handleFcmMessage":
            let raw = (args?["data"] as? [String: Any]) ?? [:]
            bridge.handleFcmMessage(raw.mapValues { "\($0)" })
            result(nil)

        case "handleFcmToken":
            if let token = args?["token"] as? String { bridge.handleFcmToken(token) }
            result(nil)

        case "getRequiredPermissions":
            result(bridge.getRequiredPermissions())

        case "requestPermissions":
            // iOS has no API to explicitly request the Bluetooth / "Local Network" permissions:
            // the system prompts on first use (startSharing). Best-effort: true.
            result(true)

        case "startSharing":
            bridge.startSharing()
            result(nil)

        case "stopSharing":
            bridge.stopSharing()
            result(nil)

        case "isWifiEnabled":
            result(bridge.isWifiEnabled())

        case "sendFiles":
            let endpointIds = (args?["endpointIds"] as? [String]) ?? []
            let filePaths = (args?["filePaths"] as? [String]) ?? []
            let metadata = (args?["metadata"] as? String).flatMap { $0.data(using: .utf8) }
            result(bridge.sendFiles(endpointIds: endpointIds, filePaths: filePaths, metadata: metadata))

        case "acceptTransfer":
            if let id = args?["transferId"] as? String { bridge.acceptTransfer(id) }
            result(nil)

        case "rejectTransfer":
            if let id = args?["transferId"] as? String { bridge.rejectTransfer(id) }
            result(nil)

        case "trySendFiles":
            let metadata = (args?["metadata"] as? String).flatMap { $0.data(using: .utf8) }
            // "disconnectAfterTransfer" is Android-only and deliberately ignored.
            bridge.trySendFiles(
                endpointIds: (args?["endpointIds"] as? [String]) ?? [],
                filePaths: (args?["filePaths"] as? [String]) ?? [],
                metadata: metadata
            ) { r in result(r) }

        case "cancelTransfer":
            if let id = args?["transferId"] as? String { bridge.cancelTransfer(id) }
            result(nil)

        case "sendBytes":
            let bytes = (args?["bytes"] as? FlutterStandardTypedData)?.data ?? Data()
            result(bridge.sendBytes(endpointIds: (args?["endpointIds"] as? [String]) ?? [], bytes: bytes))

        case "inviteNeighbors":
            bridge.inviteNeighbors((args?["endpointIds"] as? [String]) ?? [])
            result(nil)

        case "peerInfo":
            result((args?["endpointId"] as? String).flatMap { bridge.peerInfo(endpointId: $0) })

        case "connectedPeers":
            result(bridge.connectedPeers())

        case "getOfflineTransport":
            result(bridge.offlineTransportWire())

        case "release":
            bridge.release()
            result(nil)

        default:
            result(FlutterMethodNotImplemented)
        }
    }
}

extension HopcastPlugin {
    /// Typed cause for the Dart HopcastIdentityException (`details.kind` / `statusCode`).
    static func identityErrorDetails(_ error: Error) -> [String: Any] {
        if let e = error as? HopcastIdentityError {
            switch e {
            case .notProvisioned: return ["kind": "notProvisioned"]
            case .invalidResponse: return ["kind": "invalidResponse"]
            case .server(let statusCode): return ["kind": "server", "statusCode": statusCode]
            case .sdkDisabled: return ["kind": "sdkDisabled"]
            @unknown default: return ["kind": "unknown"]
            }
        }
        if (error as NSError).domain == "fr.hopcast.flutter" { return ["kind": "notBuilt"] }
        if error is URLError || (error as NSError).domain == NSURLErrorDomain { return ["kind": "transport"] }
        return ["kind": "unknown"]
    }
}

/// Relays the "online" stream to the bridge.
private class OnlineStreamHandler: NSObject, FlutterStreamHandler {
    func onListen(withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink) -> FlutterError? {
        HopcastBridge.shared.setOnlineSink(events)
        return nil
    }
    func onCancel(withArguments arguments: Any?) -> FlutterError? {
        HopcastBridge.shared.setOnlineSink(nil)
        return nil
    }
}

/// Relays the "handoffs" stream to the bridge.
private class HandoffsStreamHandler: NSObject, FlutterStreamHandler {
    func onListen(withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink) -> FlutterError? {
        HopcastBridge.shared.setHandoffsSink(events)
        return nil
    }
    func onCancel(withArguments arguments: Any?) -> FlutterError? {
        HopcastBridge.shared.setHandoffsSink(nil)
        return nil
    }
}

/// Relays the "neighbours" stream to the bridge.
private class NeighborsStreamHandler: NSObject, FlutterStreamHandler {
    func onListen(withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink) -> FlutterError? {
        HopcastBridge.shared.setNeighborsSink(events)
        return nil
    }
    func onCancel(withArguments arguments: Any?) -> FlutterError? {
        HopcastBridge.shared.setNeighborsSink(nil)
        return nil
    }
}

/// Relays the "transfers" stream to the bridge.
private class TransfersStreamHandler: NSObject, FlutterStreamHandler {
    func onListen(withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink) -> FlutterError? {
        HopcastBridge.shared.setTransfersSink(events)
        return nil
    }
    func onCancel(withArguments arguments: Any?) -> FlutterError? {
        HopcastBridge.shared.setTransfersSink(nil)
        return nil
    }
}

/// Generic stream handler that hands the sink to the bridge (0.6.0 channels).
private class SinkStreamHandler: NSObject, FlutterStreamHandler {
    private let attach: (FlutterEventSink?) -> Void
    init(_ attach: @escaping (FlutterEventSink?) -> Void) { self.attach = attach }
    func onListen(withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink) -> FlutterError? {
        attach(events)
        return nil
    }
    func onCancel(withArguments arguments: Any?) -> FlutterError? {
        attach(nil)
        return nil
    }
}
