import 'dart:async';

Duration? clampSeekPosition(Duration target, Duration duration) {
  if (duration <= Duration.zero) return null;
  if (target < Duration.zero) return Duration.zero;
  if (target > duration) return duration;
  return target;
}

Duration? nextSeekTarget({
  required Duration current,
  required Duration? pending,
  required Duration delta,
  required Duration duration,
}) =>
    clampSeekPosition((pending ?? current) + delta, duration);

class SerialSeekQueue {
  Future<void> _tail = Future<void>.value();

  Future<T> run<T>(Future<T> Function() operation) {
    final previous = _tail;
    final release = Completer<void>();
    _tail = release.future;
    return _run(previous, release, operation);
  }

  Future<T> _run<T>(
    Future<void> previous,
    Completer<void> release,
    Future<T> Function() operation,
  ) async {
    try {
      await previous;
      return await operation();
    } finally {
      release.complete();
    }
  }
}

Future<T> runUserSeek<T>({
  required SerialSeekQueue queue,
  required void Function() cancelDeferredResume,
  required Future<T> Function() operation,
}) {
  cancelDeferredResume();
  return queue.run(operation);
}

/// Identifies one opened media item so queued seeks never reach a later item.
class PlaybackEpoch {
  int _value = 0;

  int get value => _value;

  int bump() => ++_value;

  bool isCurrent(int epoch) => epoch == _value;
}

/// True when a delayed native response still belongs to the media that
/// requested it: same controller instance and no newer open since.
bool ownsMedia3Response({
  required Object? current,
  required Object requested,
  required PlaybackEpoch epoch,
  required int requestedEpoch,
}) =>
    identical(current, requested) && epoch.isCurrent(requestedEpoch);

/// Remote-control timeline adjustment: left/right move a target only, OK
/// applies it as one seek, Back cancels without seeking.
class TimelineScrub {
  Duration? _start;
  Duration? _target;
  Duration _duration = Duration.zero;

  bool get isActive => _target != null;

  Duration? get target => _target;

  bool begin({required Duration position, required Duration duration}) {
    final clamped = clampSeekPosition(position, duration);
    if (clamped == null) return false;
    _start = clamped;
    _target = clamped;
    _duration = duration;
    return true;
  }

  /// Held repeats grow the step so long jumps stay cheap and no seek is made.
  Duration adjust(int direction, {int repeatCount = 0}) {
    final seconds = repeatCount >= 10 ? 60 : (repeatCount >= 3 ? 30 : 10);
    final next = clampSeekPosition(
      (_target ?? Duration.zero) + Duration(seconds: seconds * direction),
      _duration,
    );
    return _target = next ?? _target ?? Duration.zero;
  }

  /// Returns the position to seek to, or null when nothing changed.
  Duration? commit() {
    final target = _target;
    final changed = target != null && target != _start;
    cancel();
    return changed ? target : null;
  }

  void cancel() {
    _start = null;
    _target = null;
  }
}
