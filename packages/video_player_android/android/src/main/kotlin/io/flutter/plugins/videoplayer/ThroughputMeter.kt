package io.flutter.plugins.videoplayer

/**
 * Measures real media bytes loaded by this player over a sliding window. Returns null until enough
 * playback time has elapsed, so no generic bandwidth estimate is ever presented as a stream rate.
 */
class ThroughputMeter(
    private val startMs: Long,
    private val windowMs: Long = 10_000,
    private val minElapsedMs: Long = 3_000
) {
  private val samples = ArrayDeque<Pair<Long, Long>>()

  @Synchronized
  fun record(nowMs: Long, bytes: Long) {
    if (bytes <= 0) return
    samples.addLast(nowMs to bytes)
    trim(nowMs)
  }

  /** Average bytes per second over the last window, or null when it cannot be measured yet. */
  @Synchronized
  fun bytesPerSecond(nowMs: Long): Double? {
    trim(nowMs)
    val elapsed = minOf(windowMs, nowMs - startMs)
    if (elapsed < minElapsedMs || samples.isEmpty()) return null
    val total = samples.sumOf { it.second }
    return total * 1000.0 / elapsed
  }

  private fun trim(nowMs: Long) {
    while (samples.isNotEmpty() && nowMs - samples.first().first > windowMs) samples.removeFirst()
  }
}
