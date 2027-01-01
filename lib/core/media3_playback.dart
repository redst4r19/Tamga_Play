import 'package:flutter/services.dart';
import 'package:video_player/video_player.dart';

import 'media3_diagnostics.dart';
import 'util/playback_seek.dart';

class Media3PlaybackBridge {
  static const _methods = MethodChannel('com.tamga.play/media3_playback');

  Future<Duration?> seekableDuration(int playerId) async {
    final value = await _methods.invokeMethod<Object?>(
      'getSeekableDuration',
      {'playerId': playerId},
    );
    if (value == null) return null;
    if (value is! int || value <= 0) {
      throw const FormatException('Invalid Media3 seekable duration');
    }
    return Duration(milliseconds: value);
  }

  Future<Media3VideoDiagnostics?> videoDiagnostics(int playerId) async {
    final value = await _methods.invokeMethod<Map<Object?, Object?>>(
      'getVideoDiagnostics',
      {'playerId': playerId},
    );
    return value == null ? null : Media3VideoDiagnostics.fromMap(value);
  }

  Future<void> setDisplayAspectMode(int playerId, String mode) async {
    try {
      await _methods.invokeMethod<Object?>(
        'setDisplayAspectMode',
        {'playerId': playerId, 'mode': mode},
      );
    } on MissingPluginException {
      // Non-Android / widget test environment.
    } on PlatformException {
      // Player already disposed.
    }
  }
}

void applyMedia3SeekableDuration(
  VideoPlayerController controller,
  Duration duration,
) {
  controller.value = controller.value.copyWith(duration: duration);
}

Future<Duration?> seekMedia3Relative({
  required VideoPlayerController controller,
  required Duration? Function() pendingTarget,
  required Duration delta,
  required bool Function() isCurrent,
  required void Function(Duration) onTarget,
  required Future<Duration?> Function() refreshDuration,
  void Function(Duration? previous)? onFailed,
}) async {
  final duration = await refreshDuration();
  if (!isCurrent() || duration == null) return null;
  final nativePosition = await controller.position;
  if (!isCurrent()) return null;
  final current = (nativePosition != null && nativePosition > Duration.zero)
      ? nativePosition
      : controller.value.position;
  final target = nextSeekTarget(
    current: current,
    pending: pendingTarget(),
    delta: delta,
    duration: duration,
  );
  if (target == null) return null;
  final previous = pendingTarget();
  onTarget(target);
  try {
    await controller.seekTo(target);
  } catch (_) {
    onFailed?.call(previous);
    rethrow;
  }
  return target;
}

class SeekableDurationProbeRegistry<K extends Object> {
  final _active = <K, Future<Duration?>>{};

  bool hasActive(K key) => _active.containsKey(key);

  Future<Duration?> run(K key, Future<Duration?> Function() probe) {
    final active = _active[key];
    if (active != null) return active;

    final future = probe();
    late final Future<Duration?> tracked;
    tracked = future.whenComplete(() {
      if (identical(_active[key], tracked)) _active.remove(key);
    });
    _active[key] = tracked;
    return tracked;
  }
}
