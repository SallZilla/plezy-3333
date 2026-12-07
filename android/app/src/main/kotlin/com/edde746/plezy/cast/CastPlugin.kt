package com.edde746.plezy.cast

import android.content.Context
import android.net.Uri
import android.util.Log
import androidx.mediarouter.media.MediaRouteSelector
import androidx.mediarouter.media.MediaRouter
import com.google.android.gms.cast.CastMediaControlIntent
import com.google.android.gms.cast.MediaInfo
import com.google.android.gms.cast.MediaLoadRequestData
import com.google.android.gms.cast.MediaMetadata
import com.google.android.gms.cast.MediaSeekOptions
import com.google.android.gms.cast.MediaStatus
import com.google.android.gms.cast.framework.CastContext
import com.google.android.gms.cast.framework.CastSession
import com.google.android.gms.cast.framework.SessionManagerListener
import com.google.android.gms.cast.framework.media.RemoteMediaClient
import com.google.android.gms.common.ConnectionResult
import com.google.android.gms.common.GoogleApiAvailability
import com.google.android.gms.common.images.WebImage
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.Executors

/**
 * Google Cast sender bridge.
 *
 * Method channel `com.plezy/cast`:
 *   initialize()                       -> Boolean (false when Play services / Cast are unavailable)
 *   startDiscovery() / stopDiscovery() -> null
 *   connect(deviceId)                  -> null (progress arrives as events)
 *   disconnect()                       -> null
 *   load(url, contentType, title, subtitle, imageUrl, positionMs, autoplay) -> Boolean
 *   play() / pause() / stop()          -> null
 *   seek(positionMs)                   -> null
 *
 * Event channel `com.plezy/cast/events` emits maps with a `type` key:
 *   devices: {devices: [{id, name}]}
 *   state:   {connected, connecting, deviceName, playerState, idleReason,
 *             positionMs, durationMs}
 *
 * Discovery and device selection go through androidx.mediarouter directly, so
 * the Flutter UI draws the device picker and no FragmentActivity / MediaRouteButton
 * is required.
 */
class CastPlugin :
  FlutterPlugin,
  MethodChannel.MethodCallHandler,
  EventChannel.StreamHandler {
  companion object {
    private const val TAG = "CastPlugin"
    private const val METHOD_CHANNEL = "com.plezy/cast"
    private const val EVENT_CHANNEL = "com.plezy/cast/events"
    private const val PROGRESS_INTERVAL_MS = 1000L
  }

  private var appContext: Context? = null
  private var methodChannel: MethodChannel? = null
  private var eventChannel: EventChannel? = null
  private var events: EventChannel.EventSink? = null

  private var castContext: CastContext? = null
  private var router: MediaRouter? = null
  private val selector: MediaRouteSelector =
    MediaRouteSelector
      .Builder()
      .addControlCategory(
        CastMediaControlIntent.categoryForCast(CastMediaControlIntent.DEFAULT_MEDIA_RECEIVER_APPLICATION_ID),
      ).build()

  private var discovering = false
  private var connecting = false
  private var remoteClient: RemoteMediaClient? = null

  private val routerCallback =
    object : MediaRouter.Callback() {
      override fun onRouteAdded(router: MediaRouter, route: MediaRouter.RouteInfo) = emitDevices()

      override fun onRouteRemoved(router: MediaRouter, route: MediaRouter.RouteInfo) = emitDevices()

      override fun onRouteChanged(router: MediaRouter, route: MediaRouter.RouteInfo) = emitDevices()
    }

  private val remoteCallback =
    object : RemoteMediaClient.Callback() {
      override fun onStatusUpdated() = emitState()

      override fun onMetadataUpdated() = emitState()
    }

  private val progressListener = RemoteMediaClient.ProgressListener { _, _ -> emitState() }

  private val sessionListener =
    object : SessionManagerListener<CastSession> {
      override fun onSessionStarting(session: CastSession) {
        connecting = true
        emitState()
      }

      override fun onSessionStarted(session: CastSession, sessionId: String) {
        connecting = false
        attachClient(session)
        emitState()
      }

      override fun onSessionStartFailed(session: CastSession, error: Int) {
        Log.w(TAG, "Session start failed: $error")
        connecting = false
        emitState()
      }

      override fun onSessionEnding(session: CastSession) {}

      override fun onSessionEnded(session: CastSession, error: Int) {
        connecting = false
        detachClient()
        emitState()
      }

      override fun onSessionResuming(session: CastSession, sessionId: String) {
        connecting = true
        emitState()
      }

      override fun onSessionResumed(session: CastSession, wasSuspended: Boolean) {
        connecting = false
        attachClient(session)
        emitState()
      }

      override fun onSessionResumeFailed(session: CastSession, error: Int) {
        connecting = false
        detachClient()
        emitState()
      }

      override fun onSessionSuspended(session: CastSession, reason: Int) {
        detachClient()
        emitState()
      }
    }

  override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
    appContext = binding.applicationContext
    methodChannel = MethodChannel(binding.binaryMessenger, METHOD_CHANNEL).also { it.setMethodCallHandler(this) }
    eventChannel = EventChannel(binding.binaryMessenger, EVENT_CHANNEL).also { it.setStreamHandler(this) }
  }

  override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
    stopDiscovery()
    detachClient()
    castContext?.sessionManager?.removeSessionManagerListener(sessionListener, CastSession::class.java)
    castContext = null
    router = null
    methodChannel?.setMethodCallHandler(null)
    eventChannel?.setStreamHandler(null)
    methodChannel = null
    eventChannel = null
    events = null
    appContext = null
  }

  override fun onListen(arguments: Any?, sink: EventChannel.EventSink?) {
    events = sink
    emitState()
  }

  override fun onCancel(arguments: Any?) {
    events = null
  }

  override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
    when (call.method) {
      "initialize" -> initialize(result)
      "startDiscovery" -> {
        startDiscovery()
        result.success(null)
      }
      "stopDiscovery" -> {
        stopDiscovery()
        result.success(null)
      }
      "connect" -> connect(call.argument<String>("deviceId"), result)
      "disconnect" -> {
        castContext?.sessionManager?.endCurrentSession(true)
        result.success(null)
      }
      "load" -> load(call, result)
      "play" -> {
        remoteClient?.play()
        result.success(null)
      }
      "pause" -> {
        remoteClient?.pause()
        result.success(null)
      }
      "stop" -> {
        remoteClient?.stop()
        result.success(null)
      }
      "seek" -> {
        val positionMs = (call.argument<Number>("positionMs") ?: 0).toLong()
        remoteClient?.seek(MediaSeekOptions.Builder().setPosition(positionMs).build())
        result.success(null)
      }
      else -> result.notImplemented()
    }
  }

  private fun initialize(result: MethodChannel.Result) {
    val context = appContext
    if (context == null) {
      result.success(false)
      return
    }
    if (castContext != null) {
      result.success(true)
      return
    }
    val playServices = GoogleApiAvailability.getInstance().isGooglePlayServicesAvailable(context)
    if (playServices != ConnectionResult.SUCCESS) {
      Log.i(TAG, "Google Play services unavailable ($playServices); Cast disabled")
      result.success(false)
      return
    }
    try {
      CastContext
        .getSharedInstance(context, Executors.newSingleThreadExecutor())
        .addOnSuccessListener { ctx ->
          // Listener runs on the main thread, as MediaRouter requires.
          if (appContext == null) {
            result.success(false)
            return@addOnSuccessListener
          }
          castContext = ctx
          router = MediaRouter.getInstance(context)
          ctx.sessionManager.addSessionManagerListener(sessionListener, CastSession::class.java)
          ctx.sessionManager.currentCastSession?.let { attachClient(it) }
          result.success(true)
        }.addOnFailureListener { e ->
          Log.w(TAG, "CastContext init failed", e)
          result.success(false)
        }
    } catch (e: Exception) {
      Log.w(TAG, "CastContext init threw", e)
      result.success(false)
    }
  }

  private fun startDiscovery() {
    val r = router ?: return
    if (discovering) return
    discovering = true
    r.addCallback(
      selector,
      routerCallback,
      MediaRouter.CALLBACK_FLAG_REQUEST_DISCOVERY or MediaRouter.CALLBACK_FLAG_PERFORM_ACTIVE_SCAN,
    )
    emitDevices()
  }

  private fun stopDiscovery() {
    val r = router ?: return
    if (!discovering) return
    discovering = false
    r.removeCallback(routerCallback)
  }

  private fun castRoutes(): List<MediaRouter.RouteInfo> {
    val r = router ?: return emptyList()
    return r.routes.filter { !it.isDefault && it.matchesSelector(selector) }
  }

  private fun connect(deviceId: String?, result: MethodChannel.Result) {
    val r = router
    val route = castRoutes().firstOrNull { it.id == deviceId }
    if (r == null || route == null) {
      result.error("no_device", "Cast device not found", null)
      return
    }
    // The Cast SDK listens to MediaRouter and starts a session for the selected route.
    connecting = true
    emitState()
    r.selectRoute(route)
    result.success(null)
  }

  private fun load(call: MethodCall, result: MethodChannel.Result) {
    val client = remoteClient
    val url = call.argument<String>("url")
    if (client == null || url.isNullOrEmpty()) {
      result.success(false)
      return
    }
    val metadata = MediaMetadata(MediaMetadata.MEDIA_TYPE_MOVIE)
    call.argument<String>("title")?.let { metadata.putString(MediaMetadata.KEY_TITLE, it) }
    call.argument<String>("subtitle")?.let { metadata.putString(MediaMetadata.KEY_SUBTITLE, it) }
    call.argument<String>("imageUrl")?.takeIf { it.isNotEmpty() }?.let {
      metadata.addImage(WebImage(Uri.parse(it)))
    }
    val contentType = call.argument<String>("contentType")?.takeIf { it.isNotEmpty() } ?: "video/mp4"
    val info =
      MediaInfo
        .Builder(url)
        .setStreamType(MediaInfo.STREAM_TYPE_BUFFERED)
        .setContentType(contentType)
        .setMetadata(metadata)
        .build()
    val request =
      MediaLoadRequestData
        .Builder()
        .setMediaInfo(info)
        .setAutoplay(call.argument<Boolean>("autoplay") ?: true)
        .setCurrentTime((call.argument<Number>("positionMs") ?: 0).toLong())
        .build()
    client.load(request)
    result.success(true)
  }

  private fun attachClient(session: CastSession) {
    val client = session.remoteMediaClient ?: return
    if (remoteClient === client) return
    detachClient()
    remoteClient = client
    client.registerCallback(remoteCallback)
    client.addProgressListener(progressListener, PROGRESS_INTERVAL_MS)
  }

  private fun detachClient() {
    remoteClient?.let {
      it.unregisterCallback(remoteCallback)
      it.removeProgressListener(progressListener)
    }
    remoteClient = null
  }

  private fun emitDevices() {
    val sink = events ?: return
    val devices = castRoutes().map { mapOf("id" to it.id, "name" to it.name) }
    sink.success(mapOf("type" to "devices", "devices" to devices))
  }

  private fun emitState() {
    val sink = events ?: return
    val session = castContext?.sessionManager?.currentCastSession
    val connected = session?.isConnected == true
    val client = if (connected) remoteClient else null
    val status = client?.mediaStatus
    val playerState =
      when (status?.playerState) {
        MediaStatus.PLAYER_STATE_PLAYING -> "playing"
        MediaStatus.PLAYER_STATE_PAUSED -> "paused"
        MediaStatus.PLAYER_STATE_BUFFERING -> "buffering"
        MediaStatus.PLAYER_STATE_LOADING -> "loading"
        else -> "idle"
      }
    val idleReason =
      when (status?.idleReason) {
        MediaStatus.IDLE_REASON_FINISHED -> "finished"
        MediaStatus.IDLE_REASON_CANCELED -> "canceled"
        MediaStatus.IDLE_REASON_INTERRUPTED -> "interrupted"
        MediaStatus.IDLE_REASON_ERROR -> "error"
        else -> null
      }
    sink.success(
      mapOf(
        "type" to "state",
        "connected" to connected,
        "connecting" to connecting,
        "deviceName" to session?.castDevice?.friendlyName,
        "playerState" to playerState,
        "idleReason" to idleReason,
        "positionMs" to (client?.approximateStreamPosition ?: 0L),
        "durationMs" to (client?.streamDuration?.takeIf { it > 0 } ?: 0L),
      ),
    )
  }
}
