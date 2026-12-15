Duration? clampSeekPosition(Duration target, Duration duration) {
  if (duration <= Duration.zero) return null;
  if (target < Duration.zero) return Duration.zero;
  if (target > duration) return duration;
  return target;
}
