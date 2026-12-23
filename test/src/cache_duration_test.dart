import 'package:cached_resource/cached_resource.dart';
import 'package:test/test.dart';

void main() {
  const storeTime = 1000000000;
  final entry = CacheEntry<int>(1, storeTime: storeTime);

  bool isStale(CacheDuration<String, int> duration, Duration passed) =>
      duration.isCacheStale(
        'key',
        entry,
        TimestampProvider.from(() => storeTime + passed.inMilliseconds),
      );

  group('Fixed CacheDuration', () {
    test('uses the same units as timestamp (milliseconds)', () {
      const duration = CacheDuration<String, int>(minutes: 1);
      expect(isStale(duration, const Duration(seconds: 59)), isFalse);
      expect(isStale(duration, const Duration(seconds: 61)), isTrue);
    });

    test('sums days, hours, minutes and seconds', () {
      const duration = CacheDuration<String, int>(
        days: 1,
        hours: 2,
        minutes: 3,
        seconds: 4,
      );
      const exact = Duration(days: 1, hours: 2, minutes: 3, seconds: 4);
      expect(isStale(duration, exact - const Duration(seconds: 1)), isFalse);
      expect(isStale(duration, exact + const Duration(seconds: 1)), isTrue);
    });

    test('is stale if store time was reset', () {
      const duration = CacheDuration<String, int>(days: 1);
      expect(
        duration.isCacheStale(
          'key',
          CacheEntry<int>(1, storeTime: 0),
          const TimestampProvider(),
        ),
        isTrue,
      );
    });
  });

  test('neverStale is never stale', () {
    const duration = CacheDuration<String, int>.neverStale();
    expect(isStale(duration, const Duration(days: 10000)), isFalse);
  });

  test('CacheDuration.of resolves duration by key', () {
    final duration = CacheDuration<String, int>.of(
      (key, _) => key == 'key'
          ? const CacheDuration(minutes: 1)
          : const CacheDuration.neverStale(),
    );
    expect(isStale(duration, const Duration(minutes: 2)), isTrue);
  });
}
