import 'dart:async';

import 'package:flutter/material.dart';

import '../../media/media_item.dart';
import '../../media/media_server_client.dart';
import '../../utils/app_logger.dart';
import '../../utils/snackbar_helper.dart';
import '../../widgets/cast_sheets.dart';
import 'cast_service.dart';

/// Casts a library item to a Google Cast receiver.
///
/// Streams the same self-contained, token-in-query URL that external players
/// get ([MediaServerClient.resolveExternalPlayback]), so the Chromecast can
/// fetch it directly from the server without custom headers. This is a direct
/// play: no transcode is negotiated, so the receiver must support the file's
/// codecs, and the server address must be reachable from the receiver.
class CastLauncher {
  CastLauncher._();

  /// [startPosition] overrides the saved resume point (the in-player button
  /// passes the live position). [onLoaded] runs once the receiver has accepted
  /// the media, e.g. so the caller can pause local playback.
  static Future<void> castItem(
    BuildContext context, {
    required MediaItem item,
    required MediaServerClient client,
    Duration? startPosition,
    VoidCallback? onLoaded,
  }) async {
    final cast = CastService.instance;

    if (!await cast.ensureInitialized()) {
      if (context.mounted) {
        showErrorSnackBar(context, 'Google Cast is not available on this device (Google Play services required).');
      }
      return;
    }
    if (!context.mounted) return;

    if (!cast.isConnected) {
      final device = await showCastDevicePicker(context);
      if (device == null || !context.mounted) return;
      await cast.connect(device);
      final connected = await _waitForConnection(cast);
      if (!connected) {
        if (context.mounted) showErrorSnackBar(context, 'Could not connect to ${device.name}.');
        return;
      }
    }

    try {
      final resume =
          startPosition ?? ((item.viewOffsetMs ?? 0) > 0 ? Duration(milliseconds: item.viewOffsetMs!) : null);
      final target = await client.resolveExternalPlayback(item, position: resume);
      if (target == null || target.url.isEmpty) {
        if (context.mounted) showErrorSnackBar(context, 'No playable stream found for this item.');
        return;
      }

      // Stacked items: the receiver gets one file, on that file's clock.
      final partTimeline = target.partTimeline;
      final start = partTimeline == null
          ? resume
          : resume != null && partTimeline.covers(resume)
          ? resume - partTimeline.current.start
          : null;

      final thumb = item.thumbPath;
      final loaded = await cast.load(
        url: target.url,
        title: item.displayTitle,
        subtitle: item.displaySubtitle,
        imageUrl: thumb == null ? null : client.thumbnailUrl(thumb, width: 600),
        position: start ?? Duration.zero,
      );
      if (!loaded) {
        if (context.mounted) showErrorSnackBar(context, 'Cast session is not ready.');
        return;
      }
      onLoaded?.call();
      if (context.mounted) {
        await showCastRemote(context, title: item.displayTitle, subtitle: item.displaySubtitle);
      }
    } catch (e, st) {
      appLogger.e('Cast failed', error: e, stackTrace: st);
      if (context.mounted) showErrorSnackBar(context, 'Cast failed: $e');
    }
  }

  /// Toolbar entry (home screen): opens the remote when a session is active,
  /// otherwise lets the user pick and connect to a device.
  static Future<void> openFromToolbar(BuildContext context) async {
    final cast = CastService.instance;
    if (!await cast.ensureInitialized()) {
      if (context.mounted) {
        showErrorSnackBar(context, 'Google Cast is not available on this device (Google Play services required).');
      }
      return;
    }
    if (!context.mounted) return;
    if (cast.isConnected) {
      await showCastRemote(context);
      return;
    }
    final device = await showCastDevicePicker(context);
    if (device == null || !context.mounted) return;
    await cast.connect(device);
    final connected = await _waitForConnection(cast);
    if (!context.mounted) return;
    if (connected) {
      showAppSnackBar(context, 'Connected to ${device.name}. Open a movie or episode menu and choose Cast to device.');
    } else {
      showErrorSnackBar(context, 'Could not connect to ${device.name}.');
    }
  }

  /// Resolves true once a session is up, false on failure or after [timeout].
  static Future<bool> _waitForConnection(CastService cast, {Duration timeout = const Duration(seconds: 20)}) {
    if (cast.isConnected) return Future.value(true);
    final completer = Completer<bool>();
    late VoidCallback listener;
    Timer? timer;
    void finish(bool ok) {
      if (completer.isCompleted) return;
      cast.removeListener(listener);
      timer?.cancel();
      completer.complete(ok);
    }

    listener = () {
      if (cast.isConnected) {
        finish(true);
      } else if (!cast.isConnecting) {
        finish(false);
      }
    };
    cast.addListener(listener);
    timer = Timer(timeout, () => finish(false));
    return completer.future;
  }
}
