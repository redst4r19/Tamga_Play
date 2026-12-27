package io.flutter.plugins.videoplayer;

import static org.junit.Assert.assertEquals;
import static org.junit.Assert.assertNull;

import org.junit.Test;

public class ThroughputMeterTest {
  @Test
  public void unknownUntilEnoughTimeAndData() {
    ThroughputMeter meter = new ThroughputMeter(0, 10_000, 3_000);
    assertNull(meter.bytesPerSecond(5_000));
    meter.record(1_000, 1_000_000);
    assertNull(meter.bytesPerSecond(2_000));
    assertEquals(333_333.0, meter.bytesPerSecond(3_000), 1.0);
  }

  @Test
  public void oldSamplesLeaveTheWindowAndNoDataIsUnknown() {
    ThroughputMeter meter = new ThroughputMeter(0, 10_000, 3_000);
    meter.record(1_000, 1_000_000);
    meter.record(12_000, 500_000);
    assertEquals(50_000.0, meter.bytesPerSecond(12_000), 1.0);
    assertNull(meter.bytesPerSecond(30_000));
  }

  @Test
  public void ignoresNonPositiveBytes() {
    ThroughputMeter meter = new ThroughputMeter(0, 10_000, 3_000);
    meter.record(4_000, 0);
    assertNull(meter.bytesPerSecond(5_000));
  }

  @Test
  public void continuousTransferReflectsOnlyTheLastWindow() {
    ThroughputMeter meter = new ThroughputMeter(0, 10_000, 3_000);
    for (long t = 100; t <= 30_000; t += 100) {
      meter.record(t, t <= 20_000 ? 200_000 : 50_000);
    }
    assertEquals(500_000.0, meter.bytesPerSecond(30_000), 1.0);
  }

  @Test
  public void burstyTransferFallsOffAfterTheWindow() {
    ThroughputMeter meter = new ThroughputMeter(0, 10_000, 3_000);
    meter.record(4_000, 8_000_000);
    assertEquals(800_000.0, meter.bytesPerSecond(10_000), 1.0);
    assertEquals(400_000.0, meter.bytesPerSecond(14_000), 1.0);
    assertNull(meter.bytesPerSecond(15_000));
  }
}
