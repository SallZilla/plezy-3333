import 'package:flutter/material.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../services/cast/cast_service.dart';

/// Bottom sheet listing Cast receivers on the network. Pops with the chosen
/// [CastDevice], or null when dismissed. Discovery runs only while it is open.
Future<CastDevice?> showCastDevicePicker(BuildContext context) {
  return showModalBottomSheet<CastDevice>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (_) => const _CastDevicePicker(),
  );
}

class _CastDevicePicker extends StatefulWidget {
  const _CastDevicePicker();

  @override
  State<_CastDevicePicker> createState() => _CastDevicePickerState();
}

class _CastDevicePickerState extends State<_CastDevicePicker> {
  final CastService _cast = CastService.instance;

  @override
  void initState() {
    super.initState();
    _cast.startDiscovery();
  }

  @override
  void dispose() {
    _cast.stopDiscovery();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return SafeArea(
      child: ListenableBuilder(
        listenable: _cast,
        builder: (context, _) {
          final devices = _cast.devices;
          return Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Text('Cast to', style: theme.textTheme.titleLarge),
                ),
                if (devices.isEmpty)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 24),
                    child: Row(
                      children: [
                        const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2)),
                        const SizedBox(width: 16),
                        Expanded(
                          child: Text(
                            'Looking for devices on your Wi-Fi network…',
                            style: theme.textTheme.bodyMedium,
                          ),
                        ),
                      ],
                    ),
                  )
                else
                  Flexible(
                    child: ListView(
                      shrinkWrap: true,
                      children: [
                        for (final device in devices)
                          ListTile(
                            leading: const Icon(Symbols.cast_rounded),
                            title: Text(device.name),
                            onTap: () => Navigator.of(context).pop(device),
                          ),
                      ],
                    ),
                  ),
              ],
            ),
          );
        },
      ),
    );
  }
}

/// Remote-control sheet for the active Cast session.
Future<void> showCastRemote(BuildContext context, {String? title, String? subtitle}) {
  return showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (_) => _CastRemote(title: title, subtitle: subtitle),
  );
}

class _CastRemote extends StatefulWidget {
  final String? title;
  final String? subtitle;

  const _CastRemote({this.title, this.subtitle});

  @override
  State<_CastRemote> createState() => _CastRemoteState();
}

class _CastRemoteState extends State<_CastRemote> {
  final CastService _cast = CastService.instance;
  double? _dragSeconds;

  static String _format(Duration d) {
    String two(int n) => n.toString().padLeft(2, '0');
    final h = d.inHours;
    final m = d.inMinutes.remainder(60);
    final s = d.inSeconds.remainder(60);
    return h > 0 ? '$h:${two(m)}:${two(s)}' : '${two(m)}:${two(s)}';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return SafeArea(
      child: ListenableBuilder(
        listenable: _cast,
        builder: (context, _) {
          // Session ended (or was ended from the TV/another app): close.
          if (!_cast.isConnected && !_cast.isConnecting) {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (mounted && Navigator.of(context).canPop()) Navigator.of(context).pop();
            });
          }
          final duration = _cast.duration;
          final maxSeconds = duration.inSeconds > 0 ? duration.inSeconds.toDouble() : 1.0;
          final posSeconds = (_dragSeconds ?? _cast.position.inSeconds.toDouble()).clamp(0.0, maxSeconds);
          final isPlaying = _cast.playerState == CastPlayerState.playing;
          final isBusy =
              _cast.playerState == CastPlayerState.loading || _cast.playerState == CastPlayerState.buffering;
          final finished = _cast.playerState == CastPlayerState.idle && _cast.idleReason == 'finished';
          final failed = _cast.playerState == CastPlayerState.idle && _cast.idleReason == 'error';

          return Padding(
            padding: const EdgeInsets.fromLTRB(24, 0, 24, 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(Symbols.cast_connected_rounded, size: 18, color: theme.colorScheme.primary),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        _cast.deviceName ?? 'Cast device',
                        style: theme.textTheme.labelLarge?.copyWith(color: theme.colorScheme.primary),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                if (widget.title != null) Text(widget.title!, style: theme.textTheme.titleLarge),
                if (widget.subtitle != null) Text(widget.subtitle!, style: theme.textTheme.bodyMedium),
                if (failed)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Text(
                      'The device could not play this file. It may use a format Chromecast does not support.',
                      style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.error),
                    ),
                  ),
                if (finished)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Text('Playback finished.', style: theme.textTheme.bodySmall),
                  ),
                const SizedBox(height: 8),
                Slider(
                  value: posSeconds,
                  max: maxSeconds,
                  onChanged: duration.inSeconds > 0 ? (v) => setState(() => _dragSeconds = v) : null,
                  onChangeEnd: (v) {
                    _cast.seek(Duration(seconds: v.round()));
                    setState(() => _dragSeconds = null);
                  },
                ),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(_format(Duration(seconds: posSeconds.round())), style: theme.textTheme.bodySmall),
                    Text(_format(duration), style: theme.textTheme.bodySmall),
                  ],
                ),
                const SizedBox(height: 8),
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    IconButton(
                      iconSize: 32,
                      tooltip: 'Back 10 seconds',
                      icon: const Icon(Symbols.replay_10_rounded),
                      onPressed: () => _cast.seek(_cast.position - const Duration(seconds: 10)),
                    ),
                    const SizedBox(width: 8),
                    IconButton.filled(
                      iconSize: 40,
                      tooltip: isPlaying ? 'Pause' : 'Play',
                      icon: isBusy
                          ? const SizedBox(width: 28, height: 28, child: CircularProgressIndicator(strokeWidth: 3))
                          : Icon(isPlaying ? Symbols.pause_rounded : Symbols.play_arrow_rounded, fill: 1),
                      onPressed: isBusy ? null : (isPlaying ? _cast.pause : _cast.play),
                    ),
                    const SizedBox(width: 8),
                    IconButton(
                      iconSize: 32,
                      tooltip: 'Forward 30 seconds',
                      icon: const Icon(Symbols.forward_30_rounded),
                      onPressed: () => _cast.seek(_cast.position + const Duration(seconds: 30)),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    TextButton.icon(
                      onPressed: () async {
                        await _cast.stop();
                      },
                      icon: const Icon(Symbols.stop_rounded),
                      label: const Text('Stop'),
                    ),
                    TextButton.icon(
                      onPressed: () async {
                        await _cast.disconnect();
                      },
                      icon: const Icon(Symbols.cast_rounded),
                      label: const Text('Disconnect'),
                    ),
                  ],
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}
