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

bool needsSeekableDurationProbe({
  required Duration? seekableDuration,
  required bool resumePending,
}) =>
    seekableDuration == null || resumePending;
