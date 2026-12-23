import 'package:cached_resource/cached_resource.dart';
import 'package:test/test.dart';

import '../util/test_utils.dart';

enum _Setting {
  sound,
  vibration;

  // ignore: unused_element
  String get resourceKey => name;
}

/// Resource without [fetch] callback is fully local:
/// values are set only by [putValue] and [updateCachedValue].
void main() {
  const key = 'key';

  test('empty resource emits success without data', () async {
    final resource = CachedResource<String, int>.inMemory('test');
    final recorder = Recorder(resource.asStream(key));
    await pump();
    expect(recorder.log, ['loading(null)', 'success(null)']);
    expect(describe(await resource.get(key)), 'success(null)');
    await recorder.cancel();
  });

  test('value can be created by updateCachedValue', () async {
    final resource = CachedResource<String, int>.inMemory('test');
    await resource.updateCachedValue(key, (value) => (value ?? 0) + 1);
    expect(describe(await resource.get(key)), 'success(1)');
    await resource.updateCachedValue(key, (value) => (value ?? 0) + 1);
    expect(describe(await resource.get(key)), 'success(2)');
    expect(await resource.getCachedValue(key), 2);
  });

  test('value can be created by putValue', () async {
    final resource = CachedResource<String, int>.inMemory('test');
    await resource.putValue(key, 5);
    expect(describe(await resource.get(key)), 'success(5)');
  });

  test('listeners receive each change', () async {
    final resource = CachedResource<String, bool>.inMemory('test');
    final recorder = Recorder(resource.asStream(key));
    await pump();

    Future<void> toggle() =>
        resource.updateCachedValue(key, (value) => !(value ?? true));
    await toggle();
    await toggle();
    await resource.putValue(key, false);
    await pump();
    expect(recorder.successes, [null, false, true, false]);
    await recorder.cancel();
  });

  test('new listener receives the last value', () async {
    final resource = CachedResource<String, int>.inMemory('test');
    await resource.putValue(key, 5);
    final recorder = Recorder(resource.asStream(key));
    await pump();
    expect(recorder.log, ['loading(5)', 'success(5)']);
    await recorder.cancel();
  });

  test('value never gets stale regardless of the way it was stored', () async {
    // All values in the storage are 10 days old
    final storage = MemoryResourceStorage<String, int>(
      storageName: 'test',
      timestampProvider: TimestampProvider.from(
        () =>
            DateTime.now().millisecondsSinceEpoch -
            const Duration(days: 10).inMilliseconds,
      ),
    );
    for (final duration in <CacheDuration<String, int>?>[
      null,
      const CacheDuration(minutes: 1),
      CacheDuration.resolve((_, _, _) => true),
    ]) {
      await storage.clear();
      final resource = CachedResource<String, int>(
        storage: storage,
        cacheDuration: duration,
      );
      // stored with zero store time
      await resource.updateCachedValue('updated', (_) => 1);
      // stored with (old) time of the storage
      await resource.putValue('put', 2);

      expect(describe(await resource.get('updated')), 'success(1)');
      expect(describe(await resource.get('put')), 'success(2)');
      expect(
        describe(await resource.get('put', forceReload: true)),
        'success(2)',
      );
    }
  });

  test('value is available after restart', () async {
    final storage = MemoryResourceStorage<String, int>(storageName: 'test');
    final beforeRestart = CachedResource<String, int>(storage: storage);
    await beforeRestart.updateCachedValue(key, (_) => 7);

    final afterRestart = CachedResource<String, int>(storage: storage);
    final recorder = Recorder(afterRestart.asStream(key));
    await pump();
    expect(recorder.log, ['loading(null)', 'success(7)']);
    await recorder.cancel();
  });

  test('invalidate keeps value and emits it again', () async {
    final resource = CachedResource<String, int>.inMemory('test');
    await resource.putValue(key, 5);
    final recorder = Recorder(resource.asStream(key));
    await pump();

    await resource.invalidate(key).timeout(testTimeout);
    await pump();
    expect(recorder.log, [
      'loading(5)',
      'success(5)',
      'loading(5)',
      'success(5)',
    ]);
    expect(describe(await resource.get(key)), 'success(5)');

    // And without listeners
    await recorder.cancel();
    await resource.invalidate(key).timeout(testTimeout);
    expect(describe(await resource.get(key)), 'success(5)');
  });

  test('value can be removed by updateCachedValue', () async {
    final resource = CachedResource<String, int>.inMemory('test');
    await resource.putValue(key, 5);
    final recorder = Recorder(resource.asStream(key));
    await pump();

    await resource.updateCachedValue(key, (_) => null, notifyOnNull: true);
    await pump();
    expect(recorder.successes, [5, null]);
    expect(await resource.getCachedValue(key), isNull);
    expect(describe(await resource.get(key)), 'success(null)');
    await recorder.cancel();
  });

  test('remove deletes only one value', () async {
    final resource = CachedResource<String, int>.inMemory('test');
    await resource.putValue('a', 1);
    await resource.putValue('b', 2);
    final recorder = Recorder(resource.asStream('a'));
    await pump();

    await resource.remove('a');
    await pump();
    expect(recorder.isDone, isTrue);
    expect(describe(await resource.get('a')), 'success(null)');
    expect(describe(await resource.get('b')), 'success(2)');
  });

  test('clearAll deletes all values', () async {
    final resource = CachedResource<String, int>.inMemory('test');
    await resource.putValue('a', 1);
    await resource.putValue('b', 2);
    await resource.clearAll();
    expect(describe(await resource.get('a')), 'success(null)');
    expect(describe(await resource.get('b')), 'success(null)');

    // And it is possible to set new values
    await resource.putValue('a', 3);
    expect(describe(await resource.get('a')), 'success(3)');
  });

  test('complex keys are independent', () async {
    final resource = CachedResource<_Setting, bool>.inMemory('test');
    final sound = Recorder(resource.asStream(_Setting.sound));
    final vibration = Recorder(resource.asStream(_Setting.vibration));
    await pump();

    await resource.putValue(_Setting.sound, true);
    await resource.updateCachedValue(_Setting.vibration, (_) => false);
    await resource.putValue(_Setting.sound, false);
    await pump();
    expect(sound.successes, [null, true, false]);
    expect(vibration.successes, [null, false]);
    await sound.cancel();
    await vibration.cancel();
  });
}
