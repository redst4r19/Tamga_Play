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

/// Keeps a saved resume position from being overwritten while it has not been
/// applied. Released by a successful resume, a deliberate user seek, or real
/// progress past the saved position.
class ResumeProgressGuard {
  Duration? _saved;

  bool get isActive => _saved != null;

  void arm(Duration saved) => _saved = saved;

  void release() => _saved = null;

  /// Releases only when [seek] completes and reports it was applied.
  Future<bool> releaseAfter(Future<bool> Function() seek) async {
    final applied = await seek();
    if (applied) release();
    return applied;
  }

  bool allowsSave(Duration position) {
    final saved = _saved;
    if (saved == null) return true;
    if (position >= saved) {
      _saved = null;
      return true;
    }
    return false;
  }
}
