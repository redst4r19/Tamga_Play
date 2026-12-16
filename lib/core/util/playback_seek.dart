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
