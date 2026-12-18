import 'package:clipious/music/services/music_discovery_pacing.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const quick = Duration(seconds: 2);
  const slow = Duration(seconds: 9);
  const timeout = Duration(seconds: 15);
  late DateTime now;
  late MusicDiscoveryPacing pacing;
  int width({int slowReads = 0}) =>
      pacing.concurrency(serial: false, slowInFlight: slowReads);

  void finish(Duration duration, {bool success = true, bool timedOut = false}) {
    now = now.add(duration);
    pacing.record(duration, success: success, timedOut: timedOut);
  }

  void stall() => finish(timeout, success: false, timedOut: true);

  setUp(() {
    now = DateTime.utc(2026);
    pacing = MusicDiscoveryPacing(now: () => now);
  });

  test('starts with two workers and expands only after sustained success', () {
    for (var i = 0; i < 4; i++) {
      expect(width(), 2);
      finish(quick);
    }
    expect(width(), 3);
    finish(quick);
    expect(width(slowReads: 2), 3);
    expect(pacing.concurrency(serial: true, slowInFlight: 1), 1);
    now = now.add(const Duration(minutes: 2));
    expect(width(), 2);
  });

  test('a soft stall lends at most one spare slot and respects serial routes',
      () {
    expect(width(slowReads: 1), 3);
    expect(width(slowReads: 2), 3);
    expect(pacing.concurrency(serial: true, slowInFlight: 1), 1);
    expect(width(), 2);
    finish(MusicDiscoveryPacing.softDeadline);
    expect(width(slowReads: 1), 1);
    expect(pacing.retryAfter, Duration.zero);
    finish(quick);
    expect(width(), 1);
    finish(quick);
    expect(width(), 2);
    finish(quick);
    finish(quick);
    expect(width(), 3);
  });

  test('a proven route stays parallel through slow successful replies', () {
    for (var i = 0; i < 4; i++) {
      finish(quick);
    }
    expect(width(), 3);
    finish(slow);
    finish(slow);
    expect(width(), 2);
    expect(pacing.concurrency(serial: true), 1);
    stall();
    expect(width(), 1);
    finish(slow);
    expect(width(), 1);
    expect(pacing.retryAfter, Duration.zero);
  });

  test('slow valid responses and isolated errors do not trigger a pause', () {
    stall();
    expect(width(), 1);
    finish(slow);
    stall();
    expect(width(), 1);
    finish(quick, success: false);
    finish(quick, success: false);
    expect(width(), 1);
    expect(pacing.retryAfter, Duration.zero);
  });

  test('paired timeouts pause this route, then admit one recovery probe', () {
    stall();
    pacing.record(timeout, success: false, timedOut: true);
    expect(width(), 0);
    expect(pacing.concurrency(serial: true), 0);
    expect(pacing.retryAfter, const Duration(seconds: 10));
    expect(MusicDiscoveryPacing(now: () => now).concurrency(serial: false), 2);
    now = now.add(const Duration(seconds: 3));
    pacing.record(slow, success: true);
    expect(pacing.retryAfter, const Duration(seconds: 7));
    pacing.record(timeout, success: false, timedOut: true);
    expect(pacing.retryAfter, const Duration(seconds: 10));
    now = now.add(pacing.retryAfter);
    expect(width(slowReads: 1), 1);
    pacing.record(slow, success: true);
    expect(width(), 1);
    stall();
    expect(width(), 0);
    now = now.add(pacing.retryAfter);
    finish(quick);
    expect(width(), 2);
    expect(pacing.retryAfter, Duration.zero);
  });

  test('old timeouts and backwards clock changes cannot strand a route', () {
    stall();
    now = now.add(const Duration(minutes: 2));
    stall();
    expect(width(), 1);
    stall();
    expect(width(), 0);
    now = now.subtract(const Duration(hours: 1));
    expect(pacing.retryAfter, Duration.zero);
    expect(width(), 2);
  });
}
