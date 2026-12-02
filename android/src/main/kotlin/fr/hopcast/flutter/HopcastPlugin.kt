package fr.hopcast.flutter

import android.app.Activity
import android.content.Context
import android.content.pm.PackageManager
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import androidx.lifecycle.LifecycleOwner
import fr.hopcast.sdk.HopcastIdentityException
import fr.hopcast.sdk.enums.Mode
import fr.hopcast.sdk.model.OnlineConfig
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.PluginRegistry
import java.io.File

/**
 * Flutter plugin exposing the Hopcast bridge through one MethodChannel and two
 * EventChannels (discovered neighbours + transfer events). Auto-registered by the
 * Flutter plugin loader — no manual wiring in the host `MainActivity` is required.
 */
class HopcastPlugin : FlutterPlugin, ActivityAware, MethodChannel.MethodCallHandler {

    private companion object {
        const val METHODS = "hopcast/methods"
        const val NEIGHBORS = "hopcast/neighbors"
        const val TRANSFERS = "hopcast/transfers"
        const val ONLINE = "hopcast/online"
        const val HANDOFFS = "hopcast/handoffs"
        const val PEERS = "hopcast/peers"
        const val APP_BYTES = "hopcast/appBytes"
        const val PENDING_PAYLOADS = "hopcast/pendingPayloads"
        const val OUTGOING_PENDING_PAYLOADS = "hopcast/outgoingPendingPayloads"
        const val SDK_DISABLED = "hopcast/sdkDisabled"
        const val PERMISSION_REQUEST_CODE = 4731
        const val DEFAULT_DEVICE_ID = "HopcastDevice"
    }

    private lateinit var appContext: Context
    private lateinit var methodChannel: MethodChannel
    private lateinit var neighborsChannel: EventChannel
    private lateinit var transfersChannel: EventChannel
    private lateinit var onlineChannel: EventChannel
    private lateinit var handoffsChannel: EventChannel
    private lateinit var peersChannel: EventChannel
    private lateinit var appBytesChannel: EventChannel
    private lateinit var pendingPayloadsChannel: EventChannel
    private lateinit var outgoingPendingPayloadsChannel: EventChannel
    private lateinit var sdkDisabledChannel: EventChannel

    private var activity: Activity? = null
    private var activityBinding: ActivityPluginBinding? = null
    private var pendingPermissionResult: MethodChannel.Result? = null

    private val permissionListener =
        PluginRegistry.RequestPermissionsResultListener { requestCode, _, grantResults ->
            if (requestCode != PERMISSION_REQUEST_CODE) return@RequestPermissionsResultListener false
            val granted = grantResults.isNotEmpty() && grantResults.all { it == PackageManager.PERMISSION_GRANTED }
            pendingPermissionResult?.success(granted)
            pendingPermissionResult = null
            true
        }

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        appContext = binding.applicationContext
        methodChannel = MethodChannel(binding.binaryMessenger, METHODS).also { it.setMethodCallHandler(this) }

        neighborsChannel = EventChannel(binding.binaryMessenger, NEIGHBORS)
        neighborsChannel.setStreamHandler(object : EventChannel.StreamHandler {
            override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                HopcastBridge.setNeighborsSink(events)
            }

            override fun onCancel(arguments: Any?) {
                HopcastBridge.setNeighborsSink(null)
            }
        })

        transfersChannel = EventChannel(binding.binaryMessenger, TRANSFERS)
        transfersChannel.setStreamHandler(object : EventChannel.StreamHandler {
            override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                HopcastBridge.setTransfersSink(events)
            }

            override fun onCancel(arguments: Any?) {
                HopcastBridge.setTransfersSink(null)
            }
        })

        onlineChannel = EventChannel(binding.binaryMessenger, ONLINE)
        onlineChannel.setStreamHandler(object : EventChannel.StreamHandler {
            override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                HopcastBridge.setOnlineSink(events)
            }

            override fun onCancel(arguments: Any?) {
                HopcastBridge.setOnlineSink(null)
            }
        })

        handoffsChannel = EventChannel(binding.binaryMessenger, HANDOFFS)
        handoffsChannel.setStreamHandler(object : EventChannel.StreamHandler {
            override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                HopcastBridge.setHandoffsSink(events)
            }

            override fun onCancel(arguments: Any?) {
                HopcastBridge.setHandoffsSink(null)
            }
        })

        // 0.6.0
        peersChannel = sinkChannel(binding, PEERS, HopcastBridge::setPeersSink)
        appBytesChannel = sinkChannel(binding, APP_BYTES, HopcastBridge::setAppBytesSink)
        pendingPayloadsChannel = sinkChannel(binding, PENDING_PAYLOADS, HopcastBridge::setPendingPayloadsSink)
        // 0.6.0-rc2
        outgoingPendingPayloadsChannel =
            sinkChannel(binding, OUTGOING_PENDING_PAYLOADS, HopcastBridge::setOutgoingPendingPayloadsSink)
        // 0.7.2 — kill switch
        sdkDisabledChannel = sinkChannel(binding, SDK_DISABLED, HopcastBridge::setSdkDisabledSink)
    }

    /** EventChannel whose sink is handed to [attach] on listen and cleared on cancel. */
    private fun sinkChannel(
        binding: FlutterPlugin.FlutterPluginBinding,
        name: String,
        attach: (EventChannel.EventSink?) -> Unit,
    ): EventChannel = EventChannel(binding.binaryMessenger, name).also {
        it.setStreamHandler(object : EventChannel.StreamHandler {
            override fun onListen(arguments: Any?, events: EventChannel.EventSink?) = attach(events)
            override fun onCancel(arguments: Any?) = attach(null)
        })
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        methodChannel.setMethodCallHandler(null)
        neighborsChannel.setStreamHandler(null)
        transfersChannel.setStreamHandler(null)
        onlineChannel.setStreamHandler(null)
        handoffsChannel.setStreamHandler(null)
        peersChannel.setStreamHandler(null)
        appBytesChannel.setStreamHandler(null)
        pendingPayloadsChannel.setStreamHandler(null)
        outgoingPendingPayloadsChannel.setStreamHandler(null)
        sdkDisabledChannel.setStreamHandler(null)
    }

    override fun onAttachedToActivity(binding: ActivityPluginBinding) {
        activityBinding = binding
        activity = binding.activity
        binding.addRequestPermissionsResultListener(permissionListener)
    }

    override fun onReattachedToActivityForConfigChanges(binding: ActivityPluginBinding) =
        onAttachedToActivity(binding)

    override fun onDetachedFromActivityForConfigChanges() = onDetachedFromActivity()

    override fun onDetachedFromActivity() {
        activityBinding?.removeRequestPermissionsResultListener(permissionListener)
        activityBinding = null
        activity = null
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "build" -> {
                val act = activity
                if (act == null) {
                    result.error("NO_ACTIVITY", "No activity available to build the SDK", null)
                    return
                }
                val deviceId = call.argument<String>("deviceId") ?: DEFAULT_DEVICE_ID
                // serviceId is optional: null / blank keeps the SDK default (the host
                // app's package name). Two devices only discover each other when they
                // share the same serviceId.
                val serviceId = call.argument<String>("serviceId")
                val mode = when (call.argument<String>("mode")) {
                    "onlineOnly" -> Mode.ONLINE_ONLY
                    "hybrid" -> Mode.HYBRID
                    else -> Mode.OFFLINE_ONLY
                }
                val onlineConfig = call.argument<Map<String, Any?>>("onlineConfig")?.let { m ->
                    val broker = (m["brokerUrl"] as? String)?.takeIf { it.isNotBlank() }
                    OnlineConfig(
                        brokerUrl = broker ?: OnlineConfig.DEFAULT_BROKER_URL,
                        isSecondaryFcm = m["isSecondaryFcm"] as? Boolean ?: true,
                        runAsService = m["runAsService"] as? Boolean ?: false,
                    )
                }
                // Default true: unchanged behaviour (link dropped after every send; deprecated
                // NEARBY migration transport only).
                val autoDisconnect = call.argument<Boolean>("autoDisconnectAfterTransfer") ?: true
                HopcastBridge.build(
                    deviceId,
                    serviceId,
                    mode,
                    onlineConfig,
                    autoDisconnect,
                    call.argument<String>("offlineTransport"),
                    call.argument<Int>("bluetoothMaxFileBytes"),
                    // "backgroundWifiUpgrade" is iOS-only and deliberately ignored here.
                    call.argument<Boolean>("keepSharingInBackground") ?: false,
                    appContext,
                    act as? LifecycleOwner,
                    File(appContext.filesDir, "hopcast_inbox"),
                )
                // {integrationError: {...}} when a requirement is missing (engine not started).
                val answer = HashMap<String, Any?>()
                HopcastBridge.integrationErrorMap()?.let { answer["integrationError"] = it }
                result.success(answer)
            }
            "integrationError" -> result.success(HopcastBridge.integrationErrorMap())
            "getMissingPermissions" -> result.success(
                if (HopcastBridge.isBuilt()) HopcastBridge.getMissingPermissions() else missingFromRequired(appContext),
            )
            "provision" -> {
                val sdkKey = call.argument<String>("sdkKey")
                val userId = call.argument<String>("userId")
                if (sdkKey.isNullOrBlank() || userId.isNullOrBlank()) {
                    result.error("BAD_ARGS", "provision requires sdkKey and userId", null)
                    return
                }
                if (!HopcastBridge.isBuilt()) {
                    result.error("NOT_BUILT", "Call build() before provision()", null)
                    return
                }
                HopcastBridge.provision(sdkKey, userId) { r ->
                    // Delivered on the main thread by the SDK.
                    r.fold(
                        onSuccess = { result.success(true) },
                        onFailure = { e -> result.error("PROVISION_FAILED", e.message, identityErrorDetails(e)) },
                    )
                }
            }
            "isProvisioned" -> result.success(HopcastBridge.isProvisioned())
            "isDisabled" -> result.success(HopcastBridge.isDisabled())
            "clearIdentity" -> { HopcastBridge.clearIdentity(); result.success(null) }
            "deviceUuid" -> result.success(HopcastBridge.deviceUuid())
            "getMode" -> result.success(HopcastBridge.modeName())
            "enableOnlineMode" -> { HopcastBridge.enableOnlineMode(); result.success(null) }
            "disableOnlineMode" -> { HopcastBridge.disableOnlineMode(); result.success(null) }
            "reportDownloadedFile" -> {
                val infra = call.argument<String>("infraType") ?: ""
                val ids = call.argument<List<String>>("contentIds") ?: emptyList()
                HopcastBridge.reportDownloadedFile(infra, ids)
                result.success(null)
            }
            "reportRemovedFile" -> {
                HopcastBridge.reportRemovedFile(call.argument<List<String>>("contentIds") ?: emptyList())
                result.success(null)
            }
            "declareNeed" -> {
                val contentId = call.argument<String>("contentId")
                val ttl = call.argument<Int>("ttlSeconds")
                if (contentId.isNullOrBlank() || ttl == null) {
                    result.error("BAD_ARGS", "declareNeed requires contentId and ttlSeconds", null)
                    return
                }
                result.success(HopcastBridge.declareNeed(contentId, ttl))
            }
            "cancelNeed" -> {
                call.argument<String>("needId")?.let { HopcastBridge.cancelNeed(it) }
                result.success(null)
            }
            "handleFcmMessage" -> {
                val data = call.argument<Map<String, Any?>>("data")
                    ?.mapValues { it.value?.toString() ?: "" } ?: emptyMap()
                HopcastBridge.handleFcmMessage(data)
                result.success(null)
            }
            "handleFcmToken" -> {
                call.argument<String>("token")?.let { HopcastBridge.handleFcmToken(it) }
                result.success(null)
            }
            "getRequiredPermissions" -> result.success(HopcastBridge.getRequiredPermissions())
            "requestPermissions" -> requestPermissions(result)
            "startSharing" -> { HopcastBridge.startSharing(); result.success(null) }
            "stopSharing" -> { HopcastBridge.stopSharing(); result.success(null) }
            "isWifiEnabled" -> result.success(HopcastBridge.isWifiEnabled())
            "sendFiles" -> {
                val endpointIds = call.argument<List<String>>("endpointIds") ?: emptyList()
                val filePaths = call.argument<List<String>>("filePaths") ?: emptyList()
                val metadata = call.argument<String>("metadata")?.toByteArray(Charsets.UTF_8)
                result.success(HopcastBridge.sendFiles(endpointIds, filePaths, metadata))
            }
            "trySendFiles" -> {
                val endpointIds = call.argument<List<String>>("endpointIds") ?: emptyList()
                val filePaths = call.argument<List<String>>("filePaths") ?: emptyList()
                val metadata = call.argument<String>("metadata")?.toByteArray(Charsets.UTF_8)
                val disconnect = call.argument<Boolean>("disconnectAfterTransfer")
                result.success(HopcastBridge.trySendFiles(endpointIds, filePaths, metadata, disconnect))
            }
            "cancelTransfer" -> {
                call.argument<String>("transferId")?.let { HopcastBridge.cancelTransfer(it) }
                result.success(null)
            }
            "sendBytes" -> {
                val endpointIds = call.argument<List<String>>("endpointIds") ?: emptyList()
                val bytes = call.argument<ByteArray>("bytes") ?: ByteArray(0)
                result.success(HopcastBridge.sendBytes(endpointIds, bytes))
            }
            "peerInfo" -> {
                val id = call.argument<String>("endpointId")
                result.success(id?.let { HopcastBridge.peerInfo(it) })
            }
            "connectedPeers" -> result.success(HopcastBridge.connectedPeers())
            "inviteNeighbors" -> {
                HopcastBridge.inviteNeighbors(call.argument<List<String>>("endpointIds") ?: emptyList())
                result.success(null)
            }
            "getOfflineTransport" -> result.success(HopcastBridge.offlineTransportWire())
            "acceptTransfer" -> {
                val id = call.argument<String>("transferId")
                if (id != null) HopcastBridge.acceptTransfer(id)
                result.success(null)
            }
            "rejectTransfer" -> {
                val id = call.argument<String>("transferId")
                if (id != null) HopcastBridge.rejectTransfer(id)
                result.success(null)
            }
            "release" -> { HopcastBridge.release(); result.success(null) }
            else -> result.notImplemented()
        }
    }

    /** Typed cause for the Dart HopcastIdentityException (`details.kind` / `statusCode`). */
    private fun identityErrorDetails(e: Throwable): Map<String, Any?> = when (e) {
        is HopcastIdentityException.Server -> mapOf("kind" to "server", "statusCode" to e.statusCode)
        is HopcastIdentityException.InvalidResponse -> mapOf("kind" to "invalidResponse")
        is HopcastIdentityException.NotProvisioned -> mapOf("kind" to "notProvisioned")
        is HopcastIdentityException.SdkDisabled -> mapOf("kind" to "sdkDisabled")
        is java.io.IOException -> mapOf("kind" to "transport")
        is IllegalStateException -> mapOf("kind" to "notBuilt")
        else -> mapOf("kind" to "unknown")
    }

    /** Before build(): required runtime permissions not granted yet. */
    private fun missingFromRequired(context: Context): List<String> =
        HopcastBridge.getRequiredPermissions().filter {
            ContextCompat.checkSelfPermission(context, it) != PackageManager.PERMISSION_GRANTED
        }

    private fun requestPermissions(result: MethodChannel.Result) {
        val act = activity
        if (act == null) {
            result.error("NO_ACTIVITY", "No activity available to request permissions", null)
            return
        }
        val missing = if (HopcastBridge.isBuilt()) HopcastBridge.getMissingPermissions() else missingFromRequired(act)
        if (missing.isEmpty()) {
            result.success(true)
            return
        }
        if (pendingPermissionResult != null) {
            result.error("PENDING", "A permission request is already in progress", null)
            return
        }
        pendingPermissionResult = result
        ActivityCompat.requestPermissions(act, missing.toTypedArray(), PERMISSION_REQUEST_CODE)
    }
}
