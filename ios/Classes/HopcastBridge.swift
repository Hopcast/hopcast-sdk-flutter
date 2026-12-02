import Foundation
import Flutter
import UIKit
// The public binary SDK module is "HopcastKit" (0.6.0+; the plugin vendored a privately
// built "HopcastSDKKit" up to 0.4.x). Its public type is `enum HopcastSDK`.
import HopcastKit

/// Singleton wrapping the Hopcast SDK (XCFramework binary) and relaying its
/// events (neighbours + transfers) to the Flutter EventChannels. Built once per process.
/// Mirrors EXACTLY the `HopcastBridge.kt` (Android) contract: same method names, same
/// event maps.
///
/// On iOS, the legacy `sendFiles` connects to the recipients first (automatic, bounded
/// wait) and the bridge emits the same `bulkStarted … bulkFinished` bracket as Android.
/// `trySendFiles` (0.6.0) calls the native SDK directly: since native 0.7.2 the SDK connects
/// by itself to discovered-not-linked recipients.
final class HopcastBridge: NSObject {

    static let shared = HopcastBridge()
    private override init() {}

    private static let transferTag = "hopcast_global"
    private static let defaultDeviceId = "HopcastDevice"
    /// Events kept while Dart does not listen yet (background relaunch), per stream.
    private static let maxBuffered = 32

    // Serial queue guarding all mutable state below.
    private let q = DispatchQueue(label: "fr.hopcast.flutter.bridge")

    private var built = false
    private var myDeviceId = defaultDeviceId
    // Configuration the SDK was built with, and whether that build came from
    // HopcastEarlyBuild (not from Dart yet).
    private var builtConfig: HopcastBuildConfig?
    private var builtEarly = false

    private var neighborsSink: FlutterEventSink?
    private var transfersSink: FlutterEventSink?
    private var onlineSink: FlutterEventSink?
    private var handoffsSink: FlutterEventSink?
    private var peersSink: FlutterEventSink?
    private var appBytesSink: FlutterEventSink?
    private var pendingSink: FlutterEventSink?
    private var outgoingPendingSink: FlutterEventSink?
    private var sdkDisabledSink: FlutterEventSink?
    // Main thread only: events received while no Dart listener is attached (replayed once).
    private var bufferedPending: [[String: Any]] = []
    // Kill switch (0.7.2): notification fired before Dart listened, replayed once on listen.
    private var pendingSdkDisabled: [String: Any]?
    private var bufferedInvitations: [[String: Any]] = []

    // Sender-side terminal outcomes reported before the legacy sendFiles registered its
    // tracking entry (e.g. tooLargeForBluetooth, failed synchronously by the SDK).
    private var earlyOutcomes: [String: [String: (status: String, reason: String?)]] = [:]

    // Last raw neighbours (self excluded, de-duplicated) and last peers snapshot (0.6.0).
    private var lastNeighborList: [Neighbor] = []
    private var lastPeers: [[String: Any]] = []

    // Legacy sendFiles: synthetic bulkId -> real SDK transferId (for cancelTransfer).
    private var bulkToReal: [String: String] = [:]

    private var builtMode: Mode = .offlineOnly
    // Online mode requested by Dart. Replayed after a successful provision() (an
    // enableOnlineMode() issued while unprovisioned is a native no-op).
    private var onlineRequested = false

    // Last filtered snapshot, replayed to every new subscriber (SDK only emits on change).
    private var lastNeighbors: [[String: Any]] = []

    // endpointIds currently connected (fed by the ConnectionListener).
    private var establishedEndpoints = Set<String>()

    // In-flight sends, keyed by real transferId: tracked to emit bulkFinished.
    private var outgoing: [String: OutgoingSend] = [:]

    // Sender-side tracking to build the per-recipient outcome.
    private struct OutgoingSend {
        var expectedTotal: Int                          // total expected recipients
        var outcomes: [String: (status: String, reason: String?)] // by displayName
        var watchdog: DispatchWorkItem?
    }

    // MARK: - Lifecycle

    func isBuilt() -> Bool { q.sync { built } }

    /// Directory where received files land. Aligned with the Dart receiver on iOS
    /// (`getApplicationSupportDirectory()/hopcast_inbox`) — the same path reported in
    /// `fileCompleted.localPath`.
    static func inboxDirectory() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let inbox = base.appendingPathComponent("hopcast_inbox", isDirectory: true)
        try? FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
        return inbox
    }

    /// Dart `build()`. Builds the SDK once (a second call is a no-op until `release`), except
    /// when the SDK was built early (``HopcastEarlyBuild``) with a different configuration:
    /// it is then rebuilt with the Dart one. Persists the configuration for the next early
    /// build, unless the integration is incomplete. Main thread.
    func buildFromDart(_ config: HopcastBuildConfig) {
        let (wasBuilt, early, current) = q.sync { (built, builtEarly, builtConfig) }
        if wasBuilt, early, current != config {
            NSLog("HopcastBridge: configuration changed since the early build, rebuilding")
            release(forget: false)
        }
        build(config)
        q.sync { builtEarly = false }
        HopcastEarlyBuild.persist(HopcastSDK.integrationError == nil ? (q.sync { builtConfig } ?? config) : nil)
    }

    /// Early build from the persisted configuration (background relaunch). Main thread.
    func buildEarly(_ config: HopcastBuildConfig, startSharing: Bool) {
        guard !isBuilt() else { return }
        build(config)
        q.sync { builtEarly = true }
        NSLog("HopcastBridge: early build on launch (state=\(UIApplication.shared.applicationState.rawValue))")
        if startSharing, HopcastSDK.integrationError == nil, HopcastSDK.isProvisioned {
            self.startSharing()
        }
    }

    /// Builds the SDK once. `serviceId` scopes discovery and `_<serviceId>._tcp` MUST be listed
    /// in the host Info.plist NSBonjourServices (checked by the SDK: integrationError).
    private func build(_ config: HopcastBuildConfig) {
        q.sync {
            if built { return }
            myDeviceId = config.deviceId
            let mode = config.sdkMode

            // Before build(): the expired-JWT probe at SDK start may reveal the kill switch.
            HopcastSDK.setSdkDisabledListener(self)
            let builder = HopcastSDK.builder(deviceId: config.deviceId, cacheDirectory: HopcastBridge.inboxDirectory())
                .setMode(mode)
            if mode != .offlineOnly {
                builder.setOnlineConfig(config.sdkOnlineConfig)
            }
            // nil = the automatic mode (the only documented one). A value is the deprecated
            // migration escape hatch (e.g. .both to reach 0.4.1 iPhones).
            if let transport = HopcastBridge.transport(fromWire: config.offlineTransport) {
                HopcastBridge.applyMigrationTransport(transport, to: builder)
            }
            if let cap = config.bluetoothMaxFileBytes { builder.setBluetoothMaxFileBytes(cap) }
            if let upgrade = config.backgroundWifiUpgrade { builder.setBackgroundWifiUpgrade(upgrade) }
            _ = builder
                .setServiceId(config.serviceId)
                // Silent connection (like AUTO_ACCEPT on the connection side on Android).
                .setAutoAcceptConnections(true)
                // MANUAL: every incoming transfer surfaces via onTransferInvitation; Flutter
                // decides accept/reject. iOS equivalent of IncomingTransferPolicy.MANUAL.
                .setAutoAcceptTransfers(false)
                .build()

            HopcastSDK.setDeviceDiscoveryListener(self)
            HopcastSDK.setConnectionListener(self, tag: HopcastBridge.transferTag)
            HopcastSDK.setTransferListener(self, tag: HopcastBridge.transferTag)
            // No-op natively in offlineOnly (no online subsystem).
            HopcastSDK.setOnlineEventListener(self, tag: HopcastBridge.transferTag)
            HopcastSDK.setTransferHandoffListener(self, tag: HopcastBridge.transferTag)
            HopcastSDK.setPeerLinksListener(self, tag: HopcastBridge.transferTag)
            HopcastSDK.setPendingPayloadListener(self, tag: HopcastBridge.transferTag)
            HopcastSDK.setOnAppBytesReceivedListener(self, tag: HopcastBridge.transferTag)
            builtMode = mode
            builtConfig = config
            built = true
            if let error = HopcastSDK.integrationError {
                // No silent fallback: the engine does not exist until the Info.plist is fixed.
                NSLog("HopcastBridge: SDK NOT started, integration incomplete: \(error)")
            } else {
                NSLog("HopcastBridge: SDK built deviceId='\(config.deviceId)' serviceId='\(config.serviceId)' transport=\(HopcastBridge.wire(HopcastSDK.offlineTransport) ?? "nil")")
            }
        }
    }

    /// `{message, missing: [{kind, name, description}]}` or nil when the integration is complete.
    func integrationErrorMap() -> [String: Any]? {
        guard isBuilt(), let error = HopcastSDK.integrationError else { return nil }
        return ["message": error.description, "missing": error.missing.map(HopcastBridge.requirementMap)]
    }

    static func requirementMap(_ r: IntegrationRequirement) -> [String: Any] {
        switch r {
        case .infoPlistKey(let key):
            return ["kind": "infoPlistKey", "name": key, "description": r.description]
        case .backgroundMode(let mode):
            return ["kind": "backgroundMode", "name": mode, "description": r.description]
        case .bonjourService(let service):
            return ["kind": "bonjourService", "name": service, "description": r.description]
        @unknown default:
            return ["kind": "unknown", "description": r.description]
        }
    }

    /// The deprecated `setOfflineTransport` (migration escape hatch only). Its deprecation
    /// warning in this file is expected.
    private static func applyMigrationTransport(_ t: OfflineTransport, to b: HopcastSDK.Builder) {
        NSLog("HopcastBridge: deprecated offlineTransport (migration escape hatch) in use")
        b.setOfflineTransport(t)
    }

    func getRequiredPermissions() -> [String] { HopcastSDK.requiredPermissions }

    // Sharing intent, as requested by Dart. Replayed after a successful provision():
    // a startSharing() issued while the SDK was unprovisioned was a native no-op (gating).
    private var sharingRequested = false

    /// One-time device enrollment (see `HopcastSDK.provision`). Must run after `build`.
    /// The reporting/backend host is owned by the SDK (a fixed default) — the host app
    /// does not choose it, so enrollment, token refreshes and exchange reports always
    /// target the same server across launches, provisioned or not.
    func provision(
        sdkKey: String,
        userId: String,
        completion: @escaping (Swift.Result<Void, Error>) -> Void
    ) {
        guard isBuilt() else {
            completion(.failure(NSError(
                domain: "fr.hopcast.flutter", code: 1,
                userInfo: [NSLocalizedDescriptionKey: "SDK not built — call build() first"])))
            return
        }
        HopcastSDK.provision(sdkKey: sdkKey, userId: userId) { [weak self] result in
            if case .success = result, let self = self {
                let (sharing, online) = self.q.sync { (self.sharingRequested, self.onlineRequested) }
                if sharing { self.startSharing() }
                if online { HopcastSDK.enableOnlineMode() }
            }
            completion(result)
        }
    }

    /// Backend-assigned device id ("unknown" until provisioned).
    func deviceUuid() -> String { HopcastSDK.deviceUuid }

    func modeName() -> String {
        switch q.sync(execute: { built ? builtMode : .offlineOnly }) {
        case .offlineOnly: return "offlineOnly"
        case .onlineOnly: return "onlineOnly"
        case .hybrid: return "hybrid"
        @unknown default: return "offlineOnly"
        }
    }

    // MARK: - Online mode

    func enableOnlineMode() {
        guard isBuilt() else { return }
        q.sync { onlineRequested = true }
        HopcastSDK.enableOnlineMode()
    }

    func disableOnlineMode() {
        q.sync { onlineRequested = false }
        guard isBuilt() else { return }
        HopcastSDK.disableOnlineMode()
    }

    func reportDownloadedFile(infraType: String, contentIds: [String]) {
        guard isBuilt() else { return }
        guard let infra = InfraType(rawValue: infraType) else {
            NSLog("HopcastBridge: reportDownloadedFile — unknown infraType '\(infraType)'")
            return
        }
        HopcastSDK.reportDownloadedFile(infraType: infra, contentIds: contentIds)
    }

    func reportRemovedFile(contentIds: [String]) {
        guard isBuilt() else { return }
        HopcastSDK.reportRemovedFile(contentIds: contentIds)
    }

    func declareNeed(contentId: String, ttlSeconds: Int) -> String? {
        guard isBuilt() else { return nil }
        return HopcastSDK.declareNeed(contentId: contentId, ttlSeconds: ttlSeconds)
    }

    func cancelNeed(needId: String) {
        guard isBuilt() else { return }
        HopcastSDK.cancelNeed(needId: needId)
    }

    func handleFcmMessage(_ data: [String: String]) {
        guard isBuilt() else { return }
        HopcastSDK.handleFcmMessage(data)
    }

    func handleFcmToken(_ token: String) {
        guard isBuilt() else { return }
        HopcastSDK.handleFcmToken(token)
    }

    /// True once a device identity is persisted in the Keychain.
    func isProvisioned() -> Bool { HopcastSDK.isProvisioned }

    /// Kill switch (0.7.2): true once the SDK key was revoked (persisted in the Keychain).
    func isDisabled() -> Bool { HopcastSDK.isDisabled }

    /// Drops the persisted identity (Keychain) — the SDK is inert again until the next
    /// successful provision(). Needed on iOS before re-enrolling under a different
    /// sdkKey/userId, since provision() short-circuits while an identity exists.
    func clearIdentity() { HopcastSDK.clearIdentity() }

    func startSharing() {
        guard isBuilt() else { return }
        q.sync { sharingRequested = true }
        HopcastEarlyBuild.persistSharing(true)
        // Do NOT stopSharing() first: re-issuing startSharing() alone is safe (idempotent
        // natively) and refreshes a stalled discovery without tearing anything down.
        HopcastSDK.startSharing()
        NSLog("HopcastBridge: startSharing")
    }

    func stopSharing() {
        guard isBuilt() else { return }
        q.sync { sharingRequested = false }
        HopcastEarlyBuild.persistSharing(false)
        HopcastSDK.stopSharing()
    }

    /// iOS exposes no reliable public API for the Wi-Fi state. Best-effort: true
    /// (the Dart layer already tolerates this). A transfer falls back to Bluetooth on
    /// its own when Wi-Fi is absent.
    func isWifiEnabled() -> Bool { true }

    func acceptTransfer(_ transferId: String) {
        guard isBuilt() else { return }
        HopcastSDK.acceptTransfer(transferId: transferId)
    }

    func rejectTransfer(_ transferId: String) {
        guard isBuilt() else { return }
        HopcastSDK.rejectTransfer(transferId: transferId)
    }

    /// Dart `release()`: also forgets the configuration kept for the early build.
    func release() {
        release(forget: true)
    }

    private func release(forget: Bool) {
        if forget { HopcastEarlyBuild.persist(nil) }
        q.sync {
            if built {
                HopcastSDK.removePeerLinksListener(tag: HopcastBridge.transferTag)
                HopcastSDK.removePendingPayloadListener(tag: HopcastBridge.transferTag)
                HopcastSDK.removeOnAppBytesReceivedListener(tag: HopcastBridge.transferTag)
                HopcastSDK.removeOnlineEventListener(tag: HopcastBridge.transferTag)
                HopcastSDK.removeTransferHandoffListener(tag: HopcastBridge.transferTag)
                HopcastSDK.removeTransferListener(tag: HopcastBridge.transferTag)
                HopcastSDK.removeConnectionListener(tag: HopcastBridge.transferTag)
                HopcastSDK.setDeviceDiscoveryListener(nil)
                HopcastSDK.release()
            }
            built = false
            builtEarly = false
            builtConfig = nil
            earlyOutcomes.removeAll()
            sharingRequested = false
            onlineRequested = false
            builtMode = .offlineOnly
            establishedEndpoints.removeAll()
            outgoing.removeAll()
            bulkToReal.removeAll()
            lastNeighborList = []
            lastPeers = []
        }
    }

    // MARK: - 0.6.0: transport, capabilities, typed send, cancel, app bytes

    /// Dart wire value -> iOS transport; nil = keep the SDK default (incl. Android-only values).
    static func transport(fromWire wire: String?) -> OfflineTransport? {
        switch wire {
        // The automatic mode: nothing to set.
        case "bluetoothAndWifi": return nil
        case "bluetooth": return .bluetooth
        case "iosNetwork": return .network
        case "iosMultipeer": return .multipeer
        case "iosNetworkAndMultipeer": return .both
        case nil: return nil
        default:
            NSLog("HopcastBridge: offlineTransport '\(wire ?? "")' is not an iOS transport: SDK default kept")
            return nil
        }
    }

    static func wire(_ transport: OfflineTransport?) -> String? {
        guard let transport = transport else { return nil }
        switch transport {
        case .networkAndBluetooth: return "bluetoothAndWifi"
        case .bluetooth: return "bluetooth"
        case .network: return "iosNetwork"
        case .multipeer: return "iosMultipeer"
        case .both: return "iosNetworkAndMultipeer"
        @unknown default: return nil
        }
    }

    func offlineTransportWire() -> String? {
        guard isBuilt() else { return nil }
        return HopcastBridge.wire(HopcastSDK.offlineTransport)
    }

    func peerInfo(endpointId: String) -> [String: Any]? {
        guard isBuilt(), let info = HopcastSDK.peerInfo(endpointId: endpointId) else { return nil }
        return HopcastBridge.infoMap(info)
    }

    func connectedPeers() -> [[String: String]] {
        guard isBuilt() else { return [] }
        return HopcastSDK.connectedPeers.map { ["endpointId": $0.endpointId, "displayName": $0.displayName] }
    }

    func inviteNeighbors(_ endpointIds: [String]) {
        guard isBuilt(), !endpointIds.isEmpty else { return }
        HopcastSDK.inviteNeighbors(endpointIds: endpointIds)
    }

    func sendBytes(endpointIds: [String], bytes: Data) -> Bool {
        guard isBuilt() else { return false }
        return HopcastSDK.sendBytes(endpointIds: endpointIds, bytes: bytes)
    }

    /// Accepts the real SDK id or a legacy synthetic bulkId (sendFiles).
    func cancelTransfer(_ transferId: String) {
        guard isBuilt() else { return }
        let real = q.sync { bulkToReal[transferId] } ?? transferId
        HopcastSDK.cancelTransfer(transferId: real)
    }

    /// Endpoints linked right now: ConnectionListener state + the SDK snapshot (0.6.0).
    /// Must be called on the main thread (SDK snapshot).
    private func connectedNowOnMain() -> Set<String> {
        let tracked = q.sync { establishedEndpoints }
        return tracked.union(HopcastSDK.connectedPeers.map(\.endpointId))
    }

    /// Typed send (0.6.0). Calls `completion` on the main thread with `{transferId}` or
    /// `{refusal}`. Since native 0.7.2 the SDK connects by itself to recipients that are
    /// discovered but not linked yet (it waits ≤ 25 s, then reports `transferFailed` with
    /// `connectionTimeout`): no invite/poll here, the native typed result is returned as is
    /// (`noConnectedRecipient` only when no recipient is connected or known).
    func trySendFiles(endpointIds: [String], filePaths: [String], metadata: Data?,
                      completion: @escaping ([String: Any]) -> Void) {
        guard isBuilt() else { completion(["refusal": "notReady"]); return }
        let urls = filePaths.map { URL(fileURLWithPath: $0) }
        let run = {
            switch HopcastSDK.trySendFiles(endpointIds: endpointIds, files: urls, metadata: metadata) {
            case .started(let transferId): completion(["transferId": transferId])
            case .refused(let reason): completion(["refusal": reason.rawValue])
            @unknown default: completion(["refusal": "unknown"])
            }
        }
        if Thread.isMainThread { run() } else { DispatchQueue.main.async(execute: run) }
    }

    static func infoMap(_ info: PeerInfo) -> [String: Any] {
        var m: [String: Any] = [
            "platform": info.platform.rawValue,
            "links": info.links.map(\.rawValue).sorted(),
            "wifiCapabilities": info.wifiCapabilities.sorted(),
            "isForeground": info.isForeground,
            "canUpgradeToWifi": info.canUpgradeToWifi,
        ]
        if let max = info.maxFileBytes { m["maxFileBytes"] = NSNumber(value: max) }
        if let alias = info.alias, !alias.isEmpty { m["alias"] = alias }
        return m
    }

    /// Recomputes the peers snapshot (neighbours + current PeerInfo). Main thread only.
    fileprivate func emitPeers() {
        let neighbors = q.sync { lastNeighborList }
        let built = isBuilt()
        let snapshot: [[String: Any]] = neighbors.map { n in
            var m: [String: Any] = ["endpointId": n.endpointId, "displayName": n.displayName]
            if built, let info = HopcastSDK.peerInfo(endpointId: n.endpointId) {
                m["info"] = HopcastBridge.infoMap(info)
            }
            return m
        }
        q.sync { lastPeers = snapshot }
        peersSink?(snapshot)
    }

    // MARK: - Send (connect to recipients → sendFiles → per-peer outcomes)

    /// Returns a synthetic bulkId immediately (the real send is asynchronous: connections
    /// must be established first). Returns nil ONLY on invalid inputs (no readable file /
    /// no recipient) — same semantics as Android.
    func sendFiles(endpointIds: [String], filePaths: [String], metadata: Data?) -> String? {
        guard isBuilt() else { return nil }

        let fm = FileManager.default
        let urls: [URL] = filePaths.compactMap { path in
            guard fm.isReadableFile(atPath: path) else { return nil }
            let attrs = try? fm.attributesOfItem(atPath: path)
            let size = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
            return size > 0 ? URL(fileURLWithPath: path) : nil
        }
        guard !endpointIds.isEmpty, !urls.isEmpty else { return nil }

        let bulkId = UUID().uuidString

        // Target names (for the outcome) resolved from the last neighbour snapshot.
        let nameByEndpoint: [String: String] = q.sync {
            var m = [String: String]()
            for n in lastNeighbors {
                if let e = n["endpointId"] as? String, let d = n["displayName"] as? String { m[e] = d }
            }
            return m
        }
        let targetNames = Set(endpointIds.map { nameByEndpoint[$0] ?? $0 })

        // Emit bulkStarted right away (same bracket as Android).
        emitTransfer([
            "type": "bulkStarted",
            "isReceiver": false,
            "transferId": bulkId,
            "totalPeers": targetNames.count,
            "totalFiles": urls.count,
        ])

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self = self else { return }
            HopcastSDK.inviteNeighbors(endpointIds: endpointIds)

            // Wait for establishment (≤ 25 s).
            var connectedIds: [String] = []
            for _ in 0..<125 {
                let established: Set<String> = DispatchQueue.main.sync { self.connectedNowOnMain() }
                connectedIds = endpointIds.filter { established.contains($0) }
                let connectedNames = Set(connectedIds.map { nameByEndpoint[$0] ?? $0 })
                if connectedNames.count >= targetNames.count { break }
                Thread.sleep(forTimeInterval: 0.2)
            }

            // One endpoint per device (avoid double-send if a device has both a stale and a
            // fresh endpoint connected).
            var seenNames = Set<String>()
            let targets = connectedIds.filter { id in
                let nm = nameByEndpoint[id] ?? id
                return seenNames.insert(nm).inserted
            }
            let connectedNames = Set(targets.map { nameByEndpoint[$0] ?? $0 })
            let unconnected = targetNames.subtracting(connectedNames)

            if targets.isEmpty {
                // Nobody answered: global failure + all-failed outcome.
                self.emitTransfer([
                    "type": "transferFailed", "isReceiver": false, "transferId": bulkId,
                    "reason": "PEERDISCONNECTED",
                    "peerName": targetNames.first ?? "",
                ])
                let outcomes = targetNames.map { ["peerName": $0, "status": "FAILED", "reason": "PEERDISCONNECTED"] }
                self.emitTransfer([
                    "type": "bulkFinished", "isReceiver": false, "transferId": bulkId,
                    "outcomes": outcomes,
                ])
                return
            }

            // The SDK must be called on the main thread like every other entry point.
            let sent: String? = DispatchQueue.main.sync {
                HopcastSDK.sendFiles(endpointIds: targets, files: urls, metadata: metadata)
            }
            guard let realId = sent else {
                let outcomes = targetNames.map { ["peerName": $0, "status": "FAILED", "reason": "SOURCEUNREADABLE"] }
                self.emitTransfer([
                    "type": "bulkFinished", "isReceiver": false, "transferId": bulkId,
                    "outcomes": outcomes,
                ])
                return
            }

            // Track per-peer outcomes to emit bulkFinished once every peer reaches a
            // terminal state. Unconnected peers are pre-marked as failed.
            self.q.sync {
                self.bulkToReal[bulkId] = realId
                var seeded = [String: (status: String, reason: String?)]()
                for nm in unconnected { seeded[nm] = ("FAILED", "PEERDISCONNECTED") }
                // Outcomes the SDK reported before this entry existed (e.g. legacy sendFiles
                // too large for Bluetooth: id + immediate failure per recipient).
                for (nm, v) in self.earlyOutcomes.removeValue(forKey: realId) ?? [:] where seeded[nm] == nil {
                    seeded[nm] = v
                }
                // The watchdog is scheduled ON q: its body already runs on the queue, so it
                // calls the "Locked" variant directly (no re-entrant q.sync).
                let watchdog = DispatchWorkItem { [weak self] in self?.finishOutgoingLocked(realId) }
                self.outgoing[realId] = OutgoingSend(
                    expectedTotal: targetNames.count, outcomes: seeded, watchdog: watchdog)
                // Safety net: force the outcome after 90 s if terminal states are missing.
                self.q.asyncAfter(deadline: .now() + 90, execute: watchdog)
                self.maybeFinishOutgoingLocked(realId)
            }
        }

        return bulkId
    }

    // Marks a peer as terminal (SUCCESS/FAILED) sender-side and closes if complete.
    private func recordOutcome(transferId: String, peerName: String, status: String, reason: String?) {
        q.sync {
            guard var send = outgoing[transferId] else {
                // Not tracked (yet): keep it for a legacy sendFiles still registering this id.
                if earlyOutcomes.count < 64, earlyOutcomes[transferId]?[peerName] == nil {
                    earlyOutcomes[transferId, default: [:]][peerName] = (status, reason)
                }
                return
            }
            if send.outcomes[peerName] == nil {   // first terminal state wins
                send.outcomes[peerName] = (status, reason)
                outgoing[transferId] = send
            }
            maybeFinishOutgoingLocked(transferId)
        }
    }

    // Call INSIDE q. Emits bulkFinished once every recipient has an outcome.
    private func maybeFinishOutgoingLocked(_ transferId: String) {
        guard let send = outgoing[transferId] else { return }
        if send.outcomes.count >= send.expectedTotal {
            finishOutgoingLocked(transferId)
        }
    }

    // Call INSIDE q.
    private func finishOutgoingLocked(_ transferId: String) {
        guard let send = outgoing.removeValue(forKey: transferId) else { return }
        send.watchdog?.cancel()
        let outcomes = send.outcomes.map { (name, v) -> [String: Any?] in
            ["peerName": name, "status": v.status, "reason": v.reason]
        }
        emitTransfer([
            "type": "bulkFinished", "isReceiver": false, "transferId": transferId,
            "outcomes": outcomes,
        ])
    }

    // MARK: - Sinks (called by HopcastPlugin)
    //
    // The sinks are ONLY touched on the main thread (Flutter StreamHandlers run there, and
    // FlutterEventSink must be invoked there). Shared state (lastNeighbors, established,
    // outgoing) stays guarded by `q`. No q.sync is nested inside an emitter → no re-entrance
    // on the serial queue.

    func setNeighborsSink(_ sink: FlutterEventSink?) {
        let snapshot = q.sync { lastNeighbors }
        DispatchQueue.main.async {
            self.neighborsSink = sink
            if sink != nil, !snapshot.isEmpty { sink?(snapshot) }  // replay last snapshot
        }
    }

    func setTransfersSink(_ sink: FlutterEventSink?) {
        DispatchQueue.main.async {
            self.transfersSink = sink
            guard let sink = sink, !self.bufferedInvitations.isEmpty else { return }
            let replay = self.bufferedInvitations
            self.bufferedInvitations.removeAll()
            replay.forEach { sink($0) }
        }
    }

    func setPeersSink(_ sink: FlutterEventSink?) {
        let snapshot = q.sync { lastPeers }
        DispatchQueue.main.async {
            self.peersSink = sink
            if sink != nil, !snapshot.isEmpty { sink?(snapshot) }  // replay last snapshot
        }
    }

    func setAppBytesSink(_ sink: FlutterEventSink?) {
        DispatchQueue.main.async { self.appBytesSink = sink }
    }

    func setPendingPayloadsSink(_ sink: FlutterEventSink?) {
        DispatchQueue.main.async {
            self.pendingSink = sink
            guard let sink = sink, !self.bufferedPending.isEmpty else { return }
            let replay = self.bufferedPending
            self.bufferedPending.removeAll()
            replay.forEach { sink($0) }
        }
    }

    func setOutgoingPendingPayloadsSink(_ sink: FlutterEventSink?) {
        DispatchQueue.main.async { self.outgoingPendingSink = sink }
    }

    func setSdkDisabledSink(_ sink: FlutterEventSink?) {
        DispatchQueue.main.async {
            self.sdkDisabledSink = sink
            guard let sink = sink, let pending = self.pendingSdkDisabled else { return }
            self.pendingSdkDisabled = nil
            sink(pending)
        }
    }

    func setOnlineSink(_ sink: FlutterEventSink?) {
        DispatchQueue.main.async { self.onlineSink = sink }
    }

    func setHandoffsSink(_ sink: FlutterEventSink?) {
        DispatchQueue.main.async { self.handoffsSink = sink }
    }

    fileprivate func emitOnline(_ map: [String: Any?]) {
        let cleaned = map.compactMapValues { $0 }
        DispatchQueue.main.async { self.onlineSink?(cleaned) }
    }

    fileprivate func emitHandoff(_ map: [String: Any?]) {
        let cleaned = map.compactMapValues { $0 }
        DispatchQueue.main.async { self.handoffsSink?(cleaned) }
    }

    private func emitTransfer(_ map: [String: Any?]) {
        let cleaned = map.compactMapValues { $0 }
        DispatchQueue.main.async {
            if let sink = self.transfersSink {
                sink(cleaned)
            } else if cleaned["type"] as? String == "invitation",
                      self.bufferedInvitations.count < HopcastBridge.maxBuffered {
                // No Dart listener yet (e.g. background relaunch): keep the invitation so the
                // app can still accept it once Dart listens.
                self.bufferedInvitations.append(cleaned)
            }
        }
    }

    /// Legacy `reason` spelling (0.4.x: upper-cased case name, e.g. "PEERDISCONNECTED").
    private func reasonName(_ r: TransferErrorReason) -> String {
        reasonCode(r).uppercased()
    }

    /// Cross-platform wire form (Swift case name), explicit: the binary framework is built
    /// without reflection metadata, so String(describing:) is not reliable.
    fileprivate func reasonCode(_ r: TransferErrorReason) -> String {
        switch r {
        case .peerDisconnected: return "peerDisconnected"
        case .invitationRejected: return "invitationRejected"
        case .sourceUnreadable: return "sourceUnreadable"
        case .storageFailure: return "storageFailure"
        case .payloadFailure: return "payloadFailure"
        case .cancelled: return "cancelled"
        case .backendError: return "backendError"
        case .controlChannelError: return "controlChannelError"
        case .connectionTimeout: return "connectionTimeout"
        case .tooLargeForBluetooth: return "tooLargeForBluetooth"
        case .unknown: return "unknown"
        @unknown default: return "unknown"
        }
    }

    fileprivate static func stateName(_ s: TransferState) -> String {
        switch s {
        case .idle: return "idle"
        case .invited: return "invited"
        case .accepted: return "accepted"
        case .inProgress: return "inProgress"
        case .finished: return "finished"
        case .cancelled: return "cancelled"
        case .failed: return "failed"
        @unknown default: return "unknown"
        }
    }
}

// MARK: - DeviceDiscoveryListener

extension HopcastBridge: DeviceDiscoveryListener {
    func onNeighborsChanged(_ neighbors: [Neighbor]) {
        // Exclude self (by displayName) and de-duplicate by endpointId — identical to Android.
        let me = q.sync { myDeviceId }
        var seen = Set<String>()
        let payload: [[String: Any]] = neighbors.compactMap { n in
            guard n.displayName != me else { return nil }
            guard seen.insert(n.endpointId).inserted else { return nil }
            return ["endpointId": n.endpointId, "displayName": n.displayName]
        }
        let keptIds = Set(payload.compactMap { $0["endpointId"] as? String })
        var seenList = Set<String>()
        let kept = neighbors.filter { keptIds.contains($0.endpointId) && seenList.insert($0.endpointId).inserted }
        q.sync { lastNeighbors = payload; lastNeighborList = kept }
        DispatchQueue.main.async {
            self.neighborsSink?(payload)
            self.emitPeers()
        }
    }
}

// MARK: - SdkDisabledListener (0.7.2, kill switch)

extension HopcastBridge: SdkDisabledListener {
    /// Called once, on the main thread, when the SDK shut itself down (revoked SDK key).
    func onSdkDisabled(reason: SdkDisabledReason) {
        NSLog("HopcastBridge: SDK disabled (\(reason.rawValue))")
        let m: [String: Any] = ["reason": reason.rawValue]
        DispatchQueue.main.async {
            if let sink = self.sdkDisabledSink {
                sink(m)
            } else {
                self.pendingSdkDisabled = m
            }
        }
    }
}

// MARK: - PeerLinksListener / PendingPayloadListener / OnAppBytesReceivedListener (0.6.0)

extension HopcastBridge: PeerLinksListener {
    func onPeerLinksChanged(_ peer: PeerInfo) {
        DispatchQueue.main.async { self.emitPeers() }
    }
}

extension HopcastBridge: PendingPayloadListener {
    func onPendingPayload(_ pending: PendingPayload) {
        let upgrade = HopcastBridge.upgradeName(pending.upgrade)
        var m: [String: Any] = [
            "transferId": pending.transferId,
            "sender": ["endpointId": pending.sender.endpointId, "displayName": pending.sender.displayName],
            "totalBytes": NSNumber(value: pending.totalBytes),
            "fileCount": pending.fileCount,
            "preferredWifi": pending.preferredWifi,
            "expiresAtMs": NSNumber(value: Int64(pending.expiresAt.timeIntervalSince1970 * 1000)),
            "upgrade": upgrade,
        ]
        if let mime = pending.mimeType { m["mimeType"] = mime }
        if let meta = pending.customMetadata { m["customMetadata"] = FlutterStandardTypedData(bytes: meta) }
        DispatchQueue.main.async {
            if let sink = self.pendingSink {
                sink(m)
            } else if self.bufferedPending.count < HopcastBridge.maxBuffered {
                // Background relaunch by Bluetooth: Dart may not listen yet. Replayed later.
                self.bufferedPending.append(m)
            }
        }
    }

    func onOutgoingPendingPayload(transferId: String, recipient: Neighbor, expiresAt: Date,
                                  upgrade: PendingPayload.Upgrade) {
        let m: [String: Any] = [
            "transferId": transferId,
            "recipient": ["endpointId": recipient.endpointId, "displayName": recipient.displayName],
            "expiresAtMs": NSNumber(value: Int64(expiresAt.timeIntervalSince1970 * 1000)),
            "upgrade": HopcastBridge.upgradeName(upgrade),
        ]
        DispatchQueue.main.async { self.outgoingPendingSink?(m) }
    }

    static func upgradeName(_ u: PendingPayload.Upgrade) -> String {
        switch u {
        case .inProgress: return "inProgress"
        case .deferredUntilForeground: return "deferredUntilForeground"
        case .unavailable: return "unavailable"
        @unknown default: return "unknown"
        }
    }
}

extension HopcastBridge: AppBytesListener {
    func onAppBytesReceived(from peer: Neighbor, bytes: Data) {
        let m: [String: Any] = [
            "endpointId": peer.endpointId,
            "displayName": peer.displayName,
            "bytes": FlutterStandardTypedData(bytes: bytes),
        ]
        DispatchQueue.main.async { self.appBytesSink?(m) }
    }
}

// MARK: - ConnectionListener (tracks established connections for sending)

extension HopcastBridge: ConnectionListener {
    func onIncomingConnectionRequest(neighbor: Neighbor) {
        // setAutoAcceptConnections(true): nothing to do (accepted by the SDK).
    }

    func onConnectionStateChanged(state: ConnectionState, neighbor: Neighbor) {
        q.sync {
            switch state {
            case .established: establishedEndpoints.insert(neighbor.endpointId)
            case .disconnected, .rejected: establishedEndpoints.remove(neighbor.endpointId)
            default: break
            }
        }
    }
}

// MARK: - TransferListener

extension HopcastBridge: TransferListener {
    func onTransferInvitation(_ invitation: TransferInvitation) {
        // MANUAL policy: surface the invitation to Flutter, which decides accept/reject.
        let meta = invitation.customMetadata.flatMap { String(data: $0, encoding: .utf8) } ?? ""
        emitTransfer([
            "type": "invitation",
            "isReceiver": true,
            "transferId": invitation.transferId,
            "senderName": invitation.sender.displayName,
            "peerName": invitation.sender.displayName,
            "endpointId": invitation.sender.endpointId,
            "fileCount": invitation.files.count,
            "totalBytes": invitation.totalBytes,
            "meta": meta,
        ])
    }

    func onTransferStateChanged(transferId: String, isReceiver: Bool, state: TransferState, peer: Neighbor) {
        // Per-recipient state (0.6.0): terminal outcomes of trySendFiles sends.
        emitTransfer([
            "type": "stateChanged", "transferId": transferId, "isReceiver": isReceiver,
            "state": HopcastBridge.stateName(state),
            "peerName": peer.displayName, "endpointId": peer.endpointId,
        ])
        guard !isReceiver else { return }
        // Sender side: feed the per-peer outcome for bulkFinished.
        switch state {
        case .finished:
            recordOutcome(transferId: transferId, peerName: peer.displayName, status: "SUCCESS", reason: nil)
        case .cancelled:
            recordOutcome(transferId: transferId, peerName: peer.displayName, status: "FAILED", reason: "CANCELLED")
        case .failed:
            // The SDK reports `.failed` just before `transferFailed(reason)`: record the generic
            // outcome one main-queue hop later so that the precise reason wins.
            DispatchQueue.main.async {
                self.recordOutcome(transferId: transferId, peerName: peer.displayName,
                                   status: "FAILED", reason: "PAYLOADFAILURE")
            }
        default:
            break
        }
    }

    func onTransferEvent(_ event: TransferEvent) {
        emitTransfer(enrich(toMap(event), event))

        // Also feed the outcome on failures (precise reason) sender-side.
        if case let .transferFailed(transferId, isReceiver, reason, peer) = event, !isReceiver {
            recordOutcome(transferId: transferId, peerName: peer.displayName,
                          status: "FAILED", reason: reasonName(reason))
        }
    }

    /// 0.6.0 additions on top of the 0.4.x map: the peer's endpointId and the
    /// cross-platform `reasonCode` (Swift case name).
    private func enrich(_ base: [String: Any?], _ event: TransferEvent) -> [String: Any?] {
        var m = base
        switch event {
        case let .transferProgress(_, _, _, _, peer), let .fileProgress(_, _, _, _, _, peer),
             let .fileCompleted(_, _, _, _, _, _, peer):
            m["endpointId"] = peer.endpointId
        case let .fileFailed(_, _, _, reason, peer), let .transferFailed(_, _, reason, peer):
            m["endpointId"] = peer.endpointId
            m["reasonCode"] = reasonCode(reason)
        @unknown default:
            break
        }
        return m
    }

    // EXACT mirror of HopcastBridge.kt#toMap (same keys, same types).
    private func toMap(_ event: TransferEvent) -> [String: Any?] {
        switch event {
        case let .transferProgress(transferId, isReceiver, bytes, total, peer):
            return [
                "type": "transferProgress", "transferId": transferId, "isReceiver": isReceiver,
                "bytesTransferred": bytes, "totalBytes": total, "peerName": peer.displayName,
            ]
        case let .fileProgress(transferId, isReceiver, file, bytes, total, peer):
            return [
                "type": "fileProgress", "transferId": transferId, "isReceiver": isReceiver,
                "fileName": file.name, "bytesTransferred": bytes, "totalBytes": total,
                "peerName": peer.displayName,
            ]
        case let .fileCompleted(transferId, isReceiver, file, localPath, fileIndex, fileTotal, peer):
            return [
                "type": "fileCompleted", "transferId": transferId, "isReceiver": isReceiver,
                "fileName": file.name, "localPath": localPath,
                "fileIndex": fileIndex, "fileTotal": fileTotal, "peerName": peer.displayName,
            ]
        case let .fileFailed(transferId, isReceiver, file, reason, peer):
            return [
                "type": "fileFailed", "transferId": transferId, "isReceiver": isReceiver,
                "fileName": file.name, "reason": reasonName(reason), "peerName": peer.displayName,
            ]
        case let .transferFailed(transferId, isReceiver, reason, peer):
            return [
                "type": "transferFailed", "transferId": transferId, "isReceiver": isReceiver,
                "reason": reasonName(reason), "peerName": peer.displayName,
            ]
        @unknown default:
            return ["type": "unknown", "transferId": event.transferId, "isReceiver": event.isReceiver]
        }
    }
}

// MARK: - OnlineEventListener

extension HopcastBridge: OnlineEventListener {
    func onFilesToBeDownloaded(fileIds: [String]) {
        emitOnline(["type": "filesToBeDownloaded", "fileIds": fileIds])
    }

    func onCloudReady(deviceUuid: String) {
        emitOnline(["type": "cloudReady", "deviceUuid": deviceUuid])
    }

    func onCloudDisconnected() {
        emitOnline(["type": "cloudDisconnected"])
    }

    func onCloudError(reason: String) {
        emitOnline(["type": "cloudError", "reason": reason])
    }
}

// MARK: - TransferHandoffListener (orchestrated transfers only)

extension HopcastBridge: TransferHandoffListener {
    func onTransferHandoff(_ handoff: TransferHandoff) {
        // Same map as HopcastBridge.kt#handoffToMap.
        let files: [[String: Any]]? = handoff.files?.map {
            ["fileId": $0.fileId, "bytes": $0.bytes, "direction": $0.direction.rawValue]
        }
        emitHandoff([
            "instructionId": handoff.instructionId,
            "status": handoff.status.rawValue,
            "reason": handoff.reason,
            "bytesTotal": handoff.bytesTotal,
            "files": files,
        ])
    }
}
