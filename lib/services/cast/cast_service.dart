import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../../utils/app_logger.dart';

/// A Cast receiver found on the local network.
@immutable
class CastDevice {
  final String id;
  final String name;

  const CastDevice({required this.id, required this.name});
}

/// Receiver playback state, as reported by the Cast SDK.
enum CastPlayerState { idle, loading, buffering, playing, paused }

/// Google Cast sender (Android only for now), backed by the native
/// `CastPlugin` over the `com.plezy/cast` channels.
///
/// The Flutter UI draws the device picker and the remote controls; this class
/// only mirrors native state and forwards commands.
class CastService extends ChangeNotifier {
  CastService._();

  static final CastService instance = CastService._();

  static const MethodChannel _method = MethodChannel('com.plezy/cast');
  static const EventChannel _events = EventChannel('com.plezy/cast/events');

  /// Cast is wired up on Android only; every other platform reports false.
  static bool get isSupportedPlatform => !kIsWeb && Platform.isAndroid;

  StreamSubscription<dynamic>? _subscription;
  Future<bool>? _initFuture;
  bool _available = false;

  List<CastDevice> _devices = const [];
  bool _connected = false;
  bool _connecting = false;
  String? _deviceName;
  CastPlayerState _playerState = CastPlayerState.idle;
  String? _idleReason;
  Duration _position = Duration.zero;
  Duration _duration = Duration.zero;

  /// False until [ensureInitialized] succeeds, and always false where Cast
  /// can't run (no Google Play services, non-Android).
  bool get isAvailable => _available;
  List<CastDevice> get devices => _devices;
  bool get isConnected => _connected;
  bool get isConnecting => _connecting;
  String? get deviceName => _deviceName;
  CastPlayerState get playerState => _playerState;

  /// Why the receiver went idle (`finished`, `canceled`, `interrupted`,
  /// `error`), or null while it is not idle.
  String? get idleReason => _idleReason;
  Duration get position => _position;
  Duration get duration => _duration;

  bool get hasMedia => _connected && _playerState != CastPlayerState.idle;

  Future<bool> ensureInitialized() {
    if (!isSupportedPlatform) return Future.value(false);
    return _initFuture ??= _initialize();
  }

  Future<bool> _initialize() async {
    try {
      _subscription = _events.receiveBroadcastStream().listen(_onEvent, onError: (Object e) {
        appLogger.w('Cast event stream error', error: e);
      });
      _available = await _method.invokeMethod<bool>('initialize') ?? false;
    } catch (e) {
      appLogger.w('Cast initialization failed', error: e);
      _available = false;
    }
    if (!_available) {
      await _subscription?.cancel();
      _subscription = null;
      // Allow a later retry (e.g. after Play services is updated).
      _initFuture = null;
    }
    notifyListeners();
    return _available;
  }

  void _onEvent(dynamic event) {
    if (event is! Map) return;
    switch (event['type']) {
      case 'devices':
        final raw = (event['devices'] as List?) ?? const [];
        _devices = [
          for (final d in raw)
            if (d is Map) CastDevice(id: '${d['id']}', name: '${d['name']}'),
        ]..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
      case 'state':
        _connected = event['connected'] == true;
        _connecting = event['connecting'] == true;
        _deviceName = event['deviceName'] as String?;
        _idleReason = event['idleReason'] as String?;
        _playerState = switch (event['playerState']) {
          'playing' => CastPlayerState.playing,
          'paused' => CastPlayerState.paused,
          'buffering' => CastPlayerState.buffering,
          'loading' => CastPlayerState.loading,
          _ => CastPlayerState.idle,
        };
        _position = Duration(milliseconds: (event['positionMs'] as num?)?.toInt() ?? 0);
        _duration = Duration(milliseconds: (event['durationMs'] as num?)?.toInt() ?? 0);
      default:
        return;
    }
    notifyListeners();
  }

  Future<void> startDiscovery() async {
    if (!await ensureInitialized()) return;
    await _method.invokeMethod<void>('startDiscovery');
  }

  Future<void> stopDiscovery() async {
    if (!_available) return;
    await _method.invokeMethod<void>('stopDiscovery');
  }

  Future<void> connect(CastDevice device) async {
    if (!await ensureInitialized()) return;
    await _method.invokeMethod<void>('connect', {'deviceId': device.id});
  }

  Future<void> disconnect() async {
    if (!_available) return;
    await _method.invokeMethod<void>('disconnect');
  }

  /// Starts [url] on the connected receiver. Returns false when there is no
  /// session to load into.
  Future<bool> load({
    required String url,
    String? contentType,
    String? title,
    String? subtitle,
    String? imageUrl,
    Duration position = Duration.zero,
    bool autoplay = true,
  }) async {
    if (!_connected) return false;
    final ok = await _method.invokeMethod<bool>('load', {
      'url': url,
      'contentType': contentType ?? guessContentType(url),
      'title': title,
      'subtitle': subtitle,
      'imageUrl': imageUrl,
      'positionMs': position.inMilliseconds,
      'autoplay': autoplay,
    });
    return ok ?? false;
  }

  Future<void> play() => _method.invokeMethod<void>('play');
  Future<void> pause() => _method.invokeMethod<void>('pause');
  Future<void> stop() => _method.invokeMethod<void>('stop');
  Future<void> seek(Duration position) => _method.invokeMethod<void>('seek', {'positionMs': position.inMilliseconds});

  /// The Default Media Receiver needs a MIME type up front. Plex part URLs and
  /// Jellyfin `stream.{container}` URLs both carry the container extension.
  @visibleForTesting
  static String guessContentType(String url) {
    final path = (Uri.tryParse(url)?.path ?? url).toLowerCase();
    if (path.endsWith('.m3u8')) return 'application/x-mpegURL';
    if (path.endsWith('.mpd')) return 'application/dash+xml';
    if (path.endsWith('.mkv')) return 'video/x-matroska';
    if (path.endsWith('.webm')) return 'video/webm';
    if (path.endsWith('.mp3')) return 'audio/mpeg';
    if (path.endsWith('.flac')) return 'audio/flac';
    if (path.endsWith('.m4a') || path.endsWith('.aac')) return 'audio/mp4';
    return 'video/mp4';
  }
}
