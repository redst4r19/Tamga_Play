import 'dart:async';

import 'playback_seek.dart';

class DeferredResume {
  Timer? _timer;
  Duration? _position;
  void Function(Duration)? _onSeek;

  bool get isPending => _position != null;

  void start({
    required Duration position,
    required void Function(Duration) onSeek,
    required void Function() onTimeout,
  }) {
    cancel();
    _position = position;
    _onSeek = onSeek;
    _timer = Timer(const Duration(seconds: 10), () {
      cancel();
      onTimeout();
    });
  }

  void durationAvailable(Duration duration) {
    final position = _position;
    if (position == null) return;
    final target = clampSeekPosition(position, duration);
    if (target == null) return;
    final onSeek = _onSeek;
    cancel();
    onSeek?.call(target);
  }

  void cancel() {
    _timer?.cancel();
    _timer = null;
    _position = null;
    _onSeek = null;
  }
}
