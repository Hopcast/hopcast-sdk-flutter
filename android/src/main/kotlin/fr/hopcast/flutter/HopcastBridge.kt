package fr.hopcast.flutter

import android.content.Context
import android.os.Handler
import android.os.Looper
import android.util.Log
import androidx.lifecycle.DefaultLifecycleObserver
import androidx.lifecycle.LifecycleOwner
import androidx.lifecycle.ProcessLifecycleOwner
import fr.hopcast.sdk.HopcastSDK
import fr.hopcast.sdk.enums.IncomingTransferPolicy
import fr.hopcast.sdk.enums.InfraType
import fr.hopcast.sdk.enums.Mode
import fr.hopcast.sdk.enums.OfflineTransport
import fr.hopcast.sdk.enums.TransferEvent
import fr.hopcast.sdk.listeners.DeviceDiscoveryListener
import fr.hopcast.sdk.listeners.OnAppBytesReceivedListener
import fr.hopcast.sdk.listeners.OnlineEventListener
import fr.hopcast.sdk.listeners.PeerLinksListener
import fr.hopcast.sdk.listeners.PendingPayloadListener
import fr.hopcast.sdk.listeners.SdkDisabledListener
import fr.hopcast.sdk.listeners.TransferHandoffListener
import fr.hopcast.sdk.listeners.TransferListener
import fr.hopcast.sdk.model.IntegrationRequirement
import fr.hopcast.sdk.model.Neighbor
import fr.hopcast.sdk.model.OnlineConfig
import fr.hopcast.sdk.model.PeerInfo
import fr.hopcast.sdk.model.PendingPayload
import fr.hopcast.sdk.model.SendFilesResult
import fr.hopcast.sdk.model.TransferHandoff
import io.flutter.plugin.common.EventChannel
import java.io.File

/**
 * Singleton that wraps the Hopcast SDK (binary AAR) and relays its events
 * (neighbours + transfers) to the Flutter EventChannels. Built once per process.
 *
 * Acceptance policy is MANUAL: every incoming transfer surfaces as an `invitation`
 * event and Flutter decides via [acceptTransfer] / [rejectTransfer].
 */
object HopcastBridge {

    private const val TAG = "HopcastBridge"
    private const val TRANSFER_TAG = "hopcast_global"
    private const val DEFAULT_DEVICE_ID = "HopcastDevice"

    @Volatile private var built = false

    private val main = Handler(Looper.getMainLooper())

    private var neighborsSink: EventChannel.EventSink? = null
    private var transfersSink: EventChannel.EventSink? = null
    private var onlineSink: EventChannel.EventSink? = null
    private var handoffsSink: EventChannel.EventSink? = null
    private var peersSink: EventChannel.EventSink? = null
    private var appBytesSink: EventChannel.EventSink? = null
    private var pendingSink: EventChannel.EventSink? = null
    private var outgoingPendingSink: EventChannel.EventSink? = null
    private var sdkDisabledSink: EventChannel.EventSink? = null
    // Kill switch (0.7.2): notification fired before Dart listened, replayed once on listen.
    @Volatile private var pendingSdkDisabled: Map<String, Any?>? = null

    // Effective transport after build (NEARBY keeps the 0.4.x stop/start sharing refresh).
    @Volatile private var effectiveTransport: OfflineTransport? = null
    // Android-only option: keep advertising + discovery when the app goes to the background.
    @Volatile private var keepSharingInBackground = false
    // Last raw neighbour list (self excluded, de-duplicated) — base of the peers snapshot.
    @Volatile private var lastNeighborList: List<Neighbor> = emptyList()
    @Volatile private var lastPeers: List<Map<String, Any?>> = emptyList()

    @Volatile private var builtMode: Mode = Mode.OFFLINE_ONLY
    // Online mode requested by Dart: keeps the radios on across background transitions.
    @Volatile private var onlineEnabled = false

    @Volatile private var myDeviceId: String = ""
    // Last filtered snapshot, replayed to every new subscriber (the SDK only emits on change).
    @Volatile private var lastNeighbors: List<Map<String, String>> = emptyList()

    private val discoveryListener = object : DeviceDiscoveryListener {
        override fun onNeighborsChanged(neighbors: List<Neighbor>) {
            Log.i(TAG, "onNeighborsChanged: count=${neighbors.size}")
            // Exclude self and de-duplicate by endpointId.
            val filtered = neighbors
                .filter { it.displayName != myDeviceId }
                .distinctBy { it.endpointId }
            val payload = filtered.map { mapOf("endpointId" to it.endpointId, "displayName" to it.displayName) }
            lastNeighbors = payload
            lastNeighborList = filtered
            main.post { neighborsSink?.success(payload) }
            emitPeers()
        }
    }

    // Capabilities changed (links, maxFileBytes, foreground): new peers snapshot.
    private val peerLinksListener = PeerLinksListener { _ -> emitPeers() }

    private val pendingPayloadListener = object : PendingPayloadListener {
        // Receiver: a large payload waits for Wi-Fi (Bluetooth wake).
        override fun onPendingPayload(pending: PendingPayload) {
            val map = pendingToMap(pending)
            main.post { pendingSink?.success(map) }
        }

        // Sender (0.6.0-rc2): this send waits for Wi-Fi with that recipient.
        override fun onOutgoingPendingPayload(
            transferId: String,
            recipient: Neighbor,
            expiresAtMs: Long,
            upgrade: PendingPayload.Upgrade,
        ) {
            val map = mapOf<String, Any?>(
                "transferId" to transferId,
                "recipient" to mapOf("endpointId" to recipient.endpointId, "displayName" to recipient.displayName),
                "expiresAtMs" to expiresAtMs,
                "upgrade" to camel(upgrade.name),
            )
            main.post { outgoingPendingSink?.success(map) }
        }
    }

    // Kill switch (0.7.2): the native SDK shut itself down (revoked SDK key). Called once,
    // on the main thread.
    private val sdkDisabledListener = SdkDisabledListener { reason ->
        Log.w(TAG, "SDK disabled: $reason")
        val map = mapOf<String, Any?>("reason" to camel(reason.name))
        val sink = sdkDisabledSink
        if (sink != null) main.post { sink.success(map) } else pendingSdkDisabled = map
    }

    private val appBytesListener = OnAppBytesReceivedListener { peer, bytes ->
        val map = mapOf<String, Any?>(
            "endpointId" to peer.endpointId,
            "displayName" to peer.displayName,
            "bytes" to bytes,
        )
        main.post { appBytesSink?.success(map) }
    }

    private val transferListener = object : TransferListener {
        override fun onTransferInvitation(invitation: fr.hopcast.sdk.model.TransferInvitation) {
            // MANUAL policy: surface the invitation to Flutter, which decides accept/reject.
            Log.i(TAG, "onTransferInvitation from='${invitation.sender.displayName}' id=${invitation.transferId} files=${invitation.files.size}")
            val meta = invitation.customMetadata?.let { String(it, Charsets.UTF_8) } ?: ""
            val map = mapOf<String, Any?>(
                "type" to "invitation",
                "isReceiver" to true,
                "transferId" to invitation.transferId,
                "senderName" to invitation.sender.displayName,
                "peerName" to invitation.sender.displayName,
                "endpointId" to invitation.sender.endpointId,
                "fileCount" to invitation.files.size,
                "totalBytes" to invitation.totalBytes,
                "meta" to meta,
            )
            emitTransfer(map)
        }

        override fun onTransferStateChanged(
            transferId: String,
            isReceiver: Boolean,
            state: fr.hopcast.sdk.enums.TransferState,
            peer: Neighbor,
        ) {
            // Per-recipient state (0.6.0): terminal outcomes of trySendFiles sends
            // (finished / cancelled / failed) are only visible here.
            emitTransfer(mapOf(
                "type" to "stateChanged",
                "transferId" to transferId,
                "isReceiver" to isReceiver,
                "state" to camel(state.name.removePrefix("TRANSFER_")),
                "peerName" to peer.displayName,
                "endpointId" to peer.endpointId,
            ))
        }

        override fun onTransferEvent(event: TransferEvent) {
            emitTransfer(toMap(event))
        }
    }

    private val onlineListener = object : OnlineEventListener {
        override fun onFilesToBeDownloaded(fileIds: List<String>) =
            emitOnline(mapOf("type" to "filesToBeDownloaded", "fileIds" to fileIds))

        override fun onCloudReady(deviceUuid: String) =
            emitOnline(mapOf("type" to "cloudReady", "deviceUuid" to deviceUuid))

        override fun onCloudDisconnected() = emitOnline(mapOf("type" to "cloudDisconnected"))

        override fun onCloudError(reason: String) =
            emitOnline(mapOf("type" to "cloudError", "reason" to reason))
    }

    // Tagged listener: orchestrated transfers only (instructionId != null), like iOS.
    private val handoffListener = TransferHandoffListener { handoff ->
        val instructionId = handoff.instructionId ?: return@TransferHandoffListener
        emitHandoff(handoffToMap(handoff, instructionId))
    }

    /**
     * Builds the SDK once. [serviceId] scopes discovery: only devices sharing the same
     * value see each other. `null`/blank keeps the SDK default (the host package name).
     */
    fun build(
        deviceId: String,
        serviceId: String?,
        mode: Mode,
        onlineConfig: OnlineConfig?,
        autoDisconnectAfterTransfer: Boolean,
        offlineTransport: String?,
        bluetoothMaxFileBytes: Int?,
        keepInBackground: Boolean,
        context: Context,
        lifecycleOwner: LifecycleOwner?,
        cacheDir: File,
    ) {
        if (built) return
        synchronized(this) {
            if (built) return
            cacheDir.mkdirs()
            val name = deviceId.ifBlank { DEFAULT_DEVICE_ID }
            myDeviceId = name
            // Before build(): the expired-JWT probe at SDK start may reveal the kill switch.
            HopcastSDK.setSdkDisabledListener(sdkDisabledListener)
            HopcastSDK.Builder(
                name,
                context.applicationContext,
                // null = the bridge drives startSharing()/stopSharing() itself from the
                // process lifecycle (see installForegroundAdvertising) so discovery runs
                // continuously while the app is foreground.
                null,
                cacheDir,
            )
                .apply {
                    // Discovery namespace, configurable per app. Blank => SDK default (package name).
                    if (!serviceId.isNullOrBlank()) setServiceId(serviceId)
                }
                .setAutoAcceptConnections(true)
                // MANUAL: every incoming transfer surfaces via onTransferInvitation; Flutter
                // decides acceptTransfer / rejectTransfer (allowed / blocked / prompt policy).
                .setIncomingTransferPolicy(IncomingTransferPolicy.MANUAL)
                .setTransferWatchdog(30_000L)
                // true (default): release the connection as soon as a transfer finishes so
                // the next transfer (possibly to a different device) keeps full Wi-Fi speed;
                // the peer stays discoverable and is re-invited on the next send.
                // false: keep the link across sends (SDK 0.5.2+: bulk path included), so
                // consecutive sends to the same peer skip the connection + Wi-Fi upgrade.
                .setAutoDisconnectAfterTransfer(autoDisconnectAfterTransfer)
                .setMode(mode)
                .apply {
                    if (mode != Mode.OFFLINE_ONLY) setOnlineConfig(onlineConfig ?: OnlineConfig())
                    // null = the automatic mode (the only documented one). A value is the
                    // deprecated migration escape hatch (e.g. NEARBY to reach 0.5.2 phones).
                    transportFromWire(offlineTransport)?.let { applyMigrationTransport(this, it) }
                    bluetoothMaxFileBytes?.let { setBluetoothMaxFileBytes(it) }
                }
                .build()

            val integration = HopcastSDK.integrationError
            if (integration != null) {
                // No silent fallback: the engine does not exist until the integration is fixed.
                Log.e(TAG, "SDK NOT started, integration incomplete: ${integration.message}")
            } else {
                Log.i(TAG, "SDK built deviceId='$name' serviceId='${serviceId ?: "<default>"}' mode=$mode transport=${HopcastSDK.offlineTransport}")
            }
            builtMode = mode
            keepSharingInBackground = keepInBackground
            effectiveTransport = HopcastSDK.offlineTransport
            HopcastSDK.setDeviceDiscoveryListener(discoveryListener)
            HopcastSDK.setPeerLinksListener(peerLinksListener, TRANSFER_TAG)
            HopcastSDK.setPendingPayloadListener(pendingPayloadListener, TRANSFER_TAG)
            HopcastSDK.setOnAppBytesReceivedListener(appBytesListener, TRANSFER_TAG)
            HopcastSDK.setTransferListener(transferListener, TRANSFER_TAG)
            // No-op natively in OFFLINE_ONLY (no online subsystem).
            HopcastSDK.setOnlineEventListener(onlineListener, TRANSFER_TAG)
            HopcastSDK.setTransferHandoffListener(handoffListener, TRANSFER_TAG)
            built = true
            installForegroundAdvertising()
        }
    }

    private var lifecycleObserver: DefaultLifecycleObserver? = null

    /**
     * Continuous advertising + discovery while the app is foreground. We observe the
     * process lifecycle: on every foreground transition we (re)start sharing, and stop it
     * in the background to release the radios (Bluetooth / Wi-Fi). DefaultLifecycleObserver
     * fires onStart immediately if the process is already foreground at registration time
     * (the normal case, build() being called from a visible activity). Idempotent: called
     * once from build().
     */
    private fun installForegroundAdvertising() {
        if (lifecycleObserver != null) return
        val observer = object : DefaultLifecycleObserver {
            // ONLINE_ONLY has no offline subsystem: the radios are driven by enableOnlineMode().
            override fun onStart(owner: LifecycleOwner) {
                if (builtMode != Mode.ONLINE_ONLY) startSharing()
            }
            // Keep the radios on in the background while online mode is enabled: the
            // receiving side of an orchestrated transfer must stay reachable.
            // keepSharingInBackground (0.6.0): the app runs a connectedDevice foreground
            // service and wants Bluetooth links / discovery in the background.
            override fun onStop(owner: LifecycleOwner) {
                if (builtMode != Mode.ONLINE_ONLY && !onlineEnabled && !keepSharingInBackground) stopSharing()
            }
        }
        lifecycleObserver = observer
        main.post { ProcessLifecycleOwner.get().lifecycle.addObserver(observer) }
    }

    fun isBuilt(): Boolean = built

    /**
     * One-time device enrollment (see [HopcastSDK.provision]). Must run after [build].
     * On success, if the app is foreground (sharing requested), sharing is (re)started:
     * the lifecycle observer's earlier startSharing() was a native no-op while the SDK
     * was still unprovisioned (gating), so it must be replayed now.
     */
    fun provision(
        sdkKey: String,
        userId: String,
        callback: (Result<Unit>) -> Unit,
    ) {
        if (!built) {
            callback(Result.failure(IllegalStateException("SDK not built — call build() first")))
            return
        }
        // The SDK owns its endpoint (production .io) — the host app never supplies a URL.
        HopcastSDK.provision(sdkKey, userId) { result ->
            if (result.isSuccess && sharing) startSharing()
            if (result.isSuccess && onlineEnabled) HopcastSDK.enableOnlineMode()
            callback(result)
        }
    }

    /** Drops the persisted identity — the SDK is inert again until the next provision(). */
    fun clearIdentity() {
        if (built) HopcastSDK.clearIdentity()
    }

    fun deviceUuid(): String = if (built) HopcastSDK.deviceUuid else "unknown"

    fun modeName(): String = when (if (built) builtMode else Mode.OFFLINE_ONLY) {
        Mode.OFFLINE_ONLY -> "offlineOnly"
        Mode.ONLINE_ONLY -> "onlineOnly"
        Mode.HYBRID -> "hybrid"
    }

    // --- Online mode ---

    fun enableOnlineMode() {
        if (!built) return
        onlineEnabled = true
        HopcastSDK.enableOnlineMode()
    }

    fun disableOnlineMode() {
        onlineEnabled = false
        if (built) HopcastSDK.disableOnlineMode()
    }

    fun reportDownloadedFile(infraWire: String, contentIds: List<String>) {
        if (!built) return
        val infra = InfraType.values().firstOrNull { it.wire == infraWire } ?: run {
            Log.w(TAG, "reportDownloadedFile: unknown infraType '$infraWire'")
            return
        }
        HopcastSDK.reportDownloadedFile(infra, contentIds)
    }

    fun reportRemovedFile(contentIds: List<String>) {
        if (built) HopcastSDK.reportRemovedFile(contentIds)
    }

    fun declareNeed(contentId: String, ttlSeconds: Int): String? =
        if (built) HopcastSDK.declareNeed(contentId, ttlSeconds) else null

    fun cancelNeed(needId: String) {
        if (built) HopcastSDK.cancelNeed(needId)
    }

    fun handleFcmMessage(data: Map<String, String>) {
        if (built) HopcastSDK.handleFcmMessage(data)
    }

    fun handleFcmToken(token: String) {
        if (built) HopcastSDK.handleFcmToken(token)
    }

    /** True once a device identity is persisted (requires [build] on Android). */
    fun isProvisioned(): Boolean = built && HopcastSDK.isProvisioned

    /** Kill switch (0.7.2): true once the SDK key was revoked (requires [build] on Android). */
    fun isDisabled(): Boolean = built && HopcastSDK.isDisabled

    fun getRequiredPermissions(): List<String> = HopcastSDK.getRequiredPermissions()

    /** Runtime permissions the user has not granted yet (empty = all granted). */
    fun getMissingPermissions(): List<String> = HopcastSDK.getMissingPermissions()

    /** `{message, missing: [...]}` or `null` when the integration is complete / not built. */
    fun integrationErrorMap(): Map<String, Any?>? {
        if (!built) return null
        val e = HopcastSDK.integrationError ?: return null
        return mapOf("message" to e.message, "missing" to e.missing.map { requirementToMap(it) })
    }

    private fun requirementToMap(r: IntegrationRequirement): Map<String, Any?> = when (r) {
        is IntegrationRequirement.ManifestPermission ->
            mapOf("kind" to "manifestPermission", "name" to r.permission, "description" to r.toString())
        is IntegrationRequirement.ForegroundService ->
            mapOf("kind" to "foregroundService", "name" to r.service, "type" to r.type, "description" to r.toString())
        is IntegrationRequirement.MinApiLevel ->
            mapOf("kind" to "minApiLevel", "required" to r.required, "actual" to r.actual, "description" to r.toString())
    }

    /** The deprecated `setOfflineTransport` (migration escape hatch only). */
    @Suppress("DEPRECATION")
    private fun applyMigrationTransport(builder: HopcastSDK.Builder, transport: OfflineTransport) {
        Log.w(TAG, "deprecated offlineTransport $transport (migration escape hatch) in use")
        builder.setOfflineTransport(transport)
    }

    @Volatile private var sharing = false

    fun startSharing() {
        Log.i(TAG, "startSharing called (built=$built, sharing=$sharing)")
        if (!built) return
        sharing = true
        // Bluetooth transports: links are long-lived and discovery does not stall the way
        // Nearby does — a stop would drop every link. startSharing is idempotent.
        if (effectiveTransport != null && effectiveTransport != OfflineTransport.NEARBY) {
            HopcastSDK.startSharing(null)
            return
        }
        // NEARBY: always restart a fresh session (stop -> start): this recovers a discovery
        // session that stalled (neighbour list stuck at 0 after churn).
        try {
            HopcastSDK.stopSharing()
        } catch (_: Exception) {}
        main.postDelayed({
            if (built) {
                HopcastSDK.startSharing(null)
                Log.i(TAG, "startSharing (re)started after purge")
            }
        }, 500L)
    }

    fun stopSharing() {
        sharing = false
        if (built) HopcastSDK.stopSharing()
    }

    fun isWifiEnabled(): Boolean = if (built) HopcastSDK.isWifiEnabled() else false

    fun sendFiles(endpointIds: List<String>, filePaths: List<String>, metadata: ByteArray?): String? {
        if (!built) return null
        val files = filePaths.map { File(it) }.filter { it.exists() && it.canRead() && it.length() > 0 }
        if (endpointIds.isEmpty() || files.isEmpty()) return null
        return HopcastSDK.sendFiles(endpointIds, files, metadata)
    }

    /**
     * Typed send (0.6.0). Returns `{transferId}` or `{refusal}` (camelCase reason). No file
     * filtering here: the SDK itself refuses with SOURCE_UNREADABLE.
     */
    fun trySendFiles(
        endpointIds: List<String>,
        filePaths: List<String>,
        metadata: ByteArray?,
        disconnectAfterTransfer: Boolean?,
    ): Map<String, Any?> {
        if (!built) return mapOf("refusal" to "notReady")
        val result = HopcastSDK.trySendFiles(endpointIds, filePaths.map { File(it) }, metadata, disconnectAfterTransfer)
        return when (result) {
            is SendFilesResult.Started -> mapOf("transferId" to result.transferId)
            is SendFilesResult.Refused -> mapOf("refusal" to camel(result.reason.name))
        }
    }

    fun cancelTransfer(transferId: String) {
        if (built) HopcastSDK.cancelTransfer(transferId)
    }

    fun sendBytes(endpointIds: List<String>, bytes: ByteArray): Boolean =
        built && HopcastSDK.sendBytes(endpointIds, bytes)

    fun peerInfo(endpointId: String): Map<String, Any?>? =
        if (built) HopcastSDK.peerInfo(endpointId)?.let { infoToMap(it) } else null

    fun connectedPeers(): List<Map<String, String>> =
        if (built) HopcastSDK.connectedPeers.map { mapOf("endpointId" to it.endpointId, "displayName" to it.displayName) }
        else emptyList()

    fun inviteNeighbors(endpointIds: List<String>) {
        if (built && endpointIds.isNotEmpty()) HopcastSDK.inviteNeighbors(endpointIds)
    }

    fun offlineTransportWire(): String? = if (built) transportToWire(HopcastSDK.offlineTransport) else null

    fun acceptTransfer(transferId: String) {
        if (built) HopcastSDK.acceptTransfer(transferId)
    }

    fun rejectTransfer(transferId: String) {
        if (built) HopcastSDK.rejectTransfer(transferId)
    }

    fun release() {
        lifecycleObserver?.let { obs ->
            main.post { ProcessLifecycleOwner.get().lifecycle.removeObserver(obs) }
        }
        lifecycleObserver = null
        if (built) {
            HopcastSDK.removePeerLinksListener(TRANSFER_TAG)
            HopcastSDK.removePendingPayloadListener(TRANSFER_TAG)
            HopcastSDK.removeOnAppBytesReceivedListener(TRANSFER_TAG)
            HopcastSDK.removeTransferListener(TRANSFER_TAG)
            HopcastSDK.removeOnlineEventListener(TRANSFER_TAG)
            HopcastSDK.removeTransferHandoffListener(TRANSFER_TAG)
            HopcastSDK.setDeviceDiscoveryListener(null)
            HopcastSDK.release()
        }
        built = false
        sharing = false
        onlineEnabled = false
        builtMode = Mode.OFFLINE_ONLY
        effectiveTransport = null
        keepSharingInBackground = false
        lastNeighborList = emptyList()
        lastPeers = emptyList()
    }

    // --- EventSink wiring (called by HopcastPlugin) ---

    fun setNeighborsSink(sink: EventChannel.EventSink?) {
        neighborsSink = sink
        // Replay the last known snapshot immediately to the new subscriber.
        if (sink != null && lastNeighbors.isNotEmpty()) {
            val snapshot = lastNeighbors
            main.post { sink.success(snapshot) }
        }
    }

    fun setTransfersSink(sink: EventChannel.EventSink?) {
        transfersSink = sink
    }

    fun setPeersSink(sink: EventChannel.EventSink?) {
        peersSink = sink
        if (sink != null && lastPeers.isNotEmpty()) {
            val snapshot = lastPeers
            main.post { sink.success(snapshot) }
        }
    }

    fun setAppBytesSink(sink: EventChannel.EventSink?) {
        appBytesSink = sink
    }

    fun setPendingPayloadsSink(sink: EventChannel.EventSink?) {
        pendingSink = sink
    }

    fun setOutgoingPendingPayloadsSink(sink: EventChannel.EventSink?) {
        outgoingPendingSink = sink
    }

    fun setSdkDisabledSink(sink: EventChannel.EventSink?) {
        sdkDisabledSink = sink
        val pending = pendingSdkDisabled
        if (sink != null && pending != null) {
            pendingSdkDisabled = null
            main.post { sink.success(pending) }
        }
    }

    /** Recomputes the peers snapshot (neighbours + current PeerInfo) and emits it. */
    private fun emitPeers() {
        main.post {
            val snapshot = lastNeighborList.map { n ->
                mapOf<String, Any?>(
                    "endpointId" to n.endpointId,
                    "displayName" to n.displayName,
                    "info" to (if (built) HopcastSDK.peerInfo(n.endpointId)?.let { infoToMap(it) } else null),
                )
            }
            lastPeers = snapshot
            peersSink?.success(snapshot)
        }
    }

    private fun infoToMap(info: PeerInfo): Map<String, Any?> = mapOf(
        "platform" to info.platform.name.lowercase(),
        "links" to info.links.map { it.name.lowercase() },
        "wifiCapabilities" to info.wifiCapabilities.toList(),
        "maxFileBytes" to info.maxFileBytes,
        "isForeground" to info.isForeground,
        "canUpgradeToWifi" to info.canUpgradeToWifi,
        "alias" to info.alias,
    )

    private fun pendingToMap(p: PendingPayload): Map<String, Any?> = mapOf(
        "transferId" to p.transferId,
        "sender" to mapOf("endpointId" to p.sender.endpointId, "displayName" to p.sender.displayName),
        "totalBytes" to p.totalBytes,
        "fileCount" to p.fileCount,
        "mimeType" to p.mimeType,
        "customMetadata" to p.customMetadata,
        "preferredWifi" to p.preferredWifi,
        "expiresAtMs" to p.expiresAtMs,
        "upgrade" to camel(p.upgrade.name),
    )

    /**
     * Dart wire value -> Android migration transport; `null` = the automatic mode
     * (`bluetoothAndWifi`, the SDK default) or an iOS-only value.
     */
    private fun transportFromWire(wire: String?): OfflineTransport? = when (wire) {
        "bluetoothAndWifi" -> null
        "bluetooth" -> OfflineTransport.BLE
        "androidBleWifiAware" -> OfflineTransport.BLE_WIFI_AWARE
        "androidNearby" -> OfflineTransport.NEARBY
        null -> null
        else -> {
            Log.i(TAG, "offlineTransport '$wire' is not an Android transport: SDK default kept")
            null
        }
    }

    private fun transportToWire(t: OfflineTransport): String = when (t) {
        OfflineTransport.BLE_WIFI_DIRECT -> "bluetoothAndWifi"
        OfflineTransport.BLE -> "bluetooth"
        OfflineTransport.BLE_WIFI_AWARE -> "androidBleWifiAware"
        OfflineTransport.NEARBY -> "androidNearby"
    }

    /** `PEER_DISCONNECTED` -> `peerDisconnected` (the cross-platform wire form). */
    private fun camel(upperSnake: String): String {
        val parts = upperSnake.lowercase().split('_').filter { it.isNotEmpty() }
        if (parts.isEmpty()) return ""
        return parts.first() + parts.drop(1).joinToString("") { it.replaceFirstChar(Char::uppercaseChar) }
    }

    private fun emitTransfer(map: Map<String, Any?>) {
        main.post { transfersSink?.success(map) }
    }

    fun setOnlineSink(sink: EventChannel.EventSink?) {
        onlineSink = sink
    }

    fun setHandoffsSink(sink: EventChannel.EventSink?) {
        handoffsSink = sink
    }

    private fun emitOnline(map: Map<String, Any?>) {
        main.post { onlineSink?.success(map) }
    }

    private fun emitHandoff(map: Map<String, Any?>) {
        main.post { handoffsSink?.success(map) }
    }

    // Common denominator with the iOS TransferHandoff (lowercase status/direction).
    private fun handoffToMap(h: TransferHandoff, instructionId: String): Map<String, Any?> = mapOf(
        "instructionId" to instructionId,
        "status" to h.status.name.lowercase(),
        "reason" to h.reason,
        "bytesTotal" to h.bytesTotal,
        "files" to h.files.map {
            mapOf(
                "fileId" to it.fileId,
                "bytes" to it.bytes,
                "direction" to it.direction.name.lowercase(),
            )
        },
    )

    private fun toMap(event: TransferEvent): Map<String, Any?> {
        val base = mutableMapOf<String, Any?>(
            "transferId" to event.transferId,
            "isReceiver" to event.isReceiver,
        )
        when (event) {
            is TransferEvent.BulkSendStarted -> {
                base["type"] = "bulkStarted"
                base["totalPeers"] = event.totalPeers
                base["totalFiles"] = event.totalFiles
            }
            is TransferEvent.TransferProgress -> {
                base["type"] = "transferProgress"
                base["bytesTransferred"] = event.bytesTransferred
                base["totalBytes"] = event.totalBytes
                base["peerName"] = event.peer.displayName
                base["endpointId"] = event.peer.endpointId
            }
            is TransferEvent.FileProgress -> {
                base["type"] = "fileProgress"
                base["fileName"] = event.file.name
                base["bytesTransferred"] = event.bytesTransferred
                base["totalBytes"] = event.totalBytes
                base["peerName"] = event.peer.displayName
                base["endpointId"] = event.peer.endpointId
            }
            is TransferEvent.FileCompleted -> {
                base["type"] = "fileCompleted"
                base["fileName"] = event.file.name
                base["localPath"] = event.localPath
                base["fileIndex"] = event.fileIndex
                base["fileTotal"] = event.fileTotal
                base["peerName"] = event.peer.displayName
                base["endpointId"] = event.peer.endpointId
            }
            is TransferEvent.FileFailed -> {
                base["type"] = "fileFailed"
                base["fileName"] = event.file.name
                base["reason"] = event.reason.name
                base["reasonCode"] = camel(event.reason.name)
                base["peerName"] = event.peer.displayName
                base["endpointId"] = event.peer.endpointId
            }
            is TransferEvent.TransferFailed -> {
                base["type"] = "transferFailed"
                base["reason"] = event.reason.name
                base["reasonCode"] = camel(event.reason.name)
                base["peerName"] = event.peer.displayName
                base["endpointId"] = event.peer.endpointId
            }
            is TransferEvent.BulkSendFinished -> {
                base["type"] = "bulkFinished"
                base["outcomes"] = event.outcomes.map {
                    mapOf(
                        "peerName" to it.peer.displayName,
                        "status" to it.status.name,
                        "reason" to it.errorReason?.name,
                        "reasonCode" to it.errorReason?.name?.let { n -> camel(n) },
                    )
                }
            }
            else -> {
                base["type"] = "unknown"
            }
        }
        return base
    }
}
