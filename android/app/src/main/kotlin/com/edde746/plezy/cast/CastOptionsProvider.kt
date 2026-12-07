package com.edde746.plezy.cast

import android.content.Context
import com.google.android.gms.cast.CastMediaControlIntent
import com.google.android.gms.cast.framework.CastOptions
import com.google.android.gms.cast.framework.OptionsProvider
import com.google.android.gms.cast.framework.SessionProvider
import com.google.android.gms.cast.framework.media.CastMediaOptions

/**
 * Cast SDK configuration, referenced from AndroidManifest.xml.
 *
 * Uses Google's Default Media Receiver, so no Cast developer registration is
 * needed. The SDK's own media notification and MediaSession are disabled:
 * Plezy is the remote UI, and a second MediaSession would fight
 * os_media_controls.
 */
class CastOptionsProvider : OptionsProvider {
  override fun getCastOptions(context: Context): CastOptions {
    val mediaOptions =
      CastMediaOptions
        .Builder()
        .setMediaSessionEnabled(false)
        .setNotificationOptions(null)
        .build()
    return CastOptions
      .Builder()
      .setReceiverApplicationId(CastMediaControlIntent.DEFAULT_MEDIA_RECEIVER_APPLICATION_ID)
      .setCastMediaOptions(mediaOptions)
      .build()
  }

  override fun getAdditionalSessionProviders(context: Context): List<SessionProvider>? = null
}
