import 'dart:async';

import 'package:cached_resource/cached_resource.dart';
import 'package:test/test.dart';

import '../util/test_utils.dart';

/// Storage where each value is stored [age] ago.
MemoryResourceStorage<String, int> _storageWithAge(Duration age) =>
    MemoryResourceStorage<String, int>(
      storageName: 'test',
      timestampProvider: TimestampProvider.from(
        () => DateTime.now().millisecondsSinceEpoch - age.inMilliseconds,
      ),
    );

void main() {
  const key = 'key';

  group('stream of resource with fetch', () {
    test('emits loading and then fetched value', () async {
      final resource = CachedResource<String, int>.inMemory(
        'test',
        fetch: (_) async => 1,
      );
      final recorder = Recorder(resource.asStream(key));
      await pump();
      expect(recorder.log, ['loading(null)', 'success(1)']);
      expect(await resource.getCachedValue(key), 1);
      await recorder.cancel();
    });

    test('new subscriber receives cached value without fetch', () async {
      var calls = 0;
      final resource = CachedResource<String, int>.inMemory(
        'test',
        fetch: (_) async => ++calls,
      );
      await resource.get(key);

      final recorder = Recorder(resource.asStream(key));
      await pump();
      // Loading state has the last known value
      expect(recorder.log, ['loading(1)', 'success(1)']);
      expect(calls, 1);
      await recorder.cancel();
    });

    test('loading state has no value if internal cache is disabled', () async {
      final resource = CachedResource<String, int>(
        storage: MemoryResourceStorage(storageName: 'test'),
        fetch: (_) async => 1,
        internalCacheEnabled: false,
      );
      await resource.get(key);

      final recorder = Recorder(resource.asStream(key));
      await pump();
      expect(recorder.log, ['loading(null)', 'loading(1)', 'success(1)']);
      await recorder.cancel();
    });

    test('all subscribers share one fetch and receive each update', () async {
      var calls = 0;
      final fetch = Completer<int>();
      final resource = CachedResource<String, int>.inMemory(
        'test',
        fetch: (_) {
          calls++;
          return fetch.future;
        },
      );
      final first = Recorder(resource.asStream(key));
      final second = Recorder(resource.asStream(key));
      final third = resource.get(key);
      await pump();
      fetch.complete(1);
      expect((await third.timeout(testTimeout)).data, 1);
      await pump();
      expect(calls, 1);

      await resource.putValue(key, 2);
      await pump();
      expect(first.log, ['loading(null)', 'success(1)', 'success(2)']);
      expect(second.log, first.log);
      await first.cancel();
      await second.cancel();
    });

    test('resource can be listened again after cancel', () async {
      var calls = 0;
      final resource = CachedResource<String, int>.inMemory(
        'test',
        fetch: (_) async => ++calls,
      );
      final first = Recorder(resource.asStream(key));
      await pump();
      await first.cancel();

      await resource.putValue(key, 5);
      expect(first.successes, [1], reason: 'subscription was canceled');

      final second = Recorder(resource.asStream(key));
      await pump();
      expect(second.successes, [5]);
      await second.cancel();
    });

    test('resources of different keys are independent', () async {
      final requested = <String>[];
      final resource = CachedResource<String, String>.inMemory(
        'test',
        fetch: (key) async {
          requested.add(key);
          return 'value of $key';
        },
      );
      final a = Recorder(resource.asStream('a'));
      expect((await resource.get('b')).data, 'value of b');
      await pump();
      expect(a.successes, ['value of a']);

      await resource.putValue('b', 'new b');
      await resource.invalidate('b');
      await pump();
      expect(a.successes, ['value of a']);
      expect(requested, ['a', 'b']);
      await a.cancel();
    });

    test('forceReload fetches even if cache is not stale', () async {
      var calls = 0;
      final resource = CachedResource<String, int>.inMemory(
        'test',
        fetch: (_) async => ++calls,
      );
      await resource.get(key);

      final recorder = Recorder(resource.asStream(key, forceReload: true));
      await pump();
      expect(recorder.log, ['loading(1)', 'success(2)']);
      await recorder.cancel();
    });
  });

  group('emitting of not changed value', () {
    late List<int> serverData;
    late CachedResource<String, List<int>> resource;

    setUp(() {
      serverData = [1, 2];
      resource = CachedResource<String, List<int>>.inMemory(
        'test',
        // each time new instance of list
        fetch: (_) async => List.of(serverData),
      );
    });

    test('equal value is not emitted again after silent reload', () async {
      final recorder = Recorder(resource.asStream(key));
      await pump();

      await resource.invalidate(key, emitLoadingOnReload: false);
      await pump();
      expect(recorder.log, ['loading(null)', 'success([1, 2])']);

      serverData = [1, 2, 3];
      await resource.invalidate(key, emitLoadingOnReload: false);
      await pump();
      expect(recorder.log, [
        'loading(null)',
        'success([1, 2])',
        'success([1, 2, 3])',
      ]);
      await recorder.cancel();
    });

    test('equal value is emitted again after loading state', () async {
      final recorder = Recorder(resource.asStream(key));
      await pump();

      await resource.invalidate(key);
      await pump();
      expect(recorder.log, [
        'loading(null)',
        'success([1, 2])',
        'loading([1, 2])',
        'success([1, 2])',
      ]);
      await recorder.cancel();
    });

    test('equal value that was put or updated is not emitted again', () async {
      final recorder = Recorder(resource.asStream(key));
      await pump();

      await resource.putValue(key, [1, 2]);
      await resource.updateCachedValue(key, (value) => List.of(value!));
      await pump();
      expect(recorder.successes, [
        [1, 2],
      ]);

      await resource.putValue(key, [3]);
      await resource.updateCachedValue(key, (value) => [...value!, 4]);
      await pump();
      expect(recorder.successes, [
        [1, 2],
        [3],
        [3, 4],
      ]);
      await recorder.cancel();
    });
  });

  group('cache duration', () {
    test('never stale by default', () async {
      var calls = 0;
      final resource = CachedResource<String, int>(
        storage: _storageWithAge(const Duration(days: 1000)),
        fetch: (_) async => ++calls,
      );
      expect((await resource.get(key)).data, 1);
      expect((await resource.get(key)).data, 1);
      expect(calls, 1);
    });

    test('not stale cache is not fetched again', () async {
      var calls = 0;
      final resource = CachedResource<String, int>(
        storage: _storageWithAge(const Duration(minutes: 2)),
        fetch: (_) async => ++calls,
        cacheDuration: const CacheDuration(minutes: 5),
      );
      expect((await resource.get(key)).data, 1);
      expect((await resource.get(key)).data, 1);
      expect(calls, 1);
    });

    test('stale cache is emitted as loading and fetched again', () async {
      var calls = 0;
      final resource = CachedResource<String, int>(
        storage: _storageWithAge(const Duration(minutes: 2)),
        fetch: (_) async => ++calls,
        cacheDuration: const CacheDuration(minutes: 1),
      );
      expect((await resource.get(key)).data, 1);

      final recorder = Recorder(resource.asStream(key));
      await pump();
      expect(recorder.log, ['loading(1)', 'success(2)']);
      expect(calls, 2);
      await recorder.cancel();
    });

    test('custom resolver receives key and cache entry', () async {
      var calls = 0;
      final checked = <String>[];
      var stale = false;
      final resource = CachedResource<String, int>.inMemory(
        'test',
        fetch: (_) async => ++calls,
        cacheDuration: CacheDuration.resolve((key, cache, _) {
          checked.add('$key=${cache.value}');
          return stale;
        }),
      );
      await resource.get(key);
      expect((await resource.get(key)).data, 1);
      stale = true;
      expect((await resource.get(key)).data, 2);
      expect(checked, ['key=1', 'key=1']);
    });

    test('duration can be resolved by key', () async {
      var calls = 0;
      final resource = CachedResource<String, int>(
        storage: _storageWithAge(const Duration(minutes: 2)),
        fetch: (_) async => ++calls,
        cacheDuration: CacheDuration.of(
          (key, _) => key == 'short'
              ? const CacheDuration(minutes: 1)
              : const CacheDuration.neverStale(),
        ),
      );
      await resource.get('short');
      await resource.get('long');
      expect(calls, 2);
      await resource.get('long');
      expect(calls, 2);
      await resource.get('short');
      expect(calls, 3);
    });
  });

  group('get', () {
    test('never returns loading state by default', () async {
      final fetch = Completer<int>();
      final resource = CachedResource<String, int>.inMemory(
        'test',
        fetch: (_) => fetch.future,
      );
      final result = resource.get(key);
      await pump();
      fetch.complete(1);
      final loaded = await result.timeout(testTimeout);
      expect(loaded.isSuccess, isTrue);
      expect(loaded.data, 1);
    });

    test('returns loading state with data if allowed', () async {
      final fetches = [Future.value(1), Completer<int>().future];
      var calls = 0;
      final resource = CachedResource<String, int>.inMemory(
        'test',
        fetch: (_) => fetches[calls++],
      );
      // Without cached data it waits for result even if loading state allowed
      final first = await resource.get(key, allowLoadingState: true);
      expect(describe(first), 'success(1)');

      final second = await resource
          .get(key, forceReload: true, allowLoadingState: true)
          .timeout(testTimeout);
      expect(describe(second), 'loading(1)');
    });

    test(
      'returns error without data if fetch failed and cache is empty',
      () async {
        final error = StateError('error');
        var fail = true;
        final resource = CachedResource<String, int>.inMemory(
          'test',
          fetch: (_) async => fail ? throw error : 1,
        );
        final failed = await resource.get(key);
        expect(failed.isError, isTrue);
        expect(failed.hasData, isFalse);
        expect(failed.error, same(error));
        expect(failed.errorMessage, isNotNull);
        expect(failed.stackTrace, isNotNull);

        // Next request tries to fetch again
        fail = false;
        expect(describe(await resource.get(key)), 'success(1)');
      },
    );

    test('returns error with stale data if fetch failed', () async {
      var fail = false;
      final resource = CachedResource<String, int>(
        storage: _storageWithAge(const Duration(minutes: 2)),
        fetch: (_) async => fail ? throw StateError('error') : 1,
        cacheDuration: const CacheDuration(minutes: 1),
      );
      await resource.get(key);
      fail = true;
      expect(describe(await resource.get(key)), 'error(1)');
      // Failed fetch does not break cached value
      expect(await resource.getCachedValue(key), 1);
    });
  });

  group('cache modification', () {
    late int calls;
    late CachedResource<String, int> resource;

    setUp(() {
      calls = 0;
      resource = CachedResource<String, int>.inMemory(
        'test',
        fetch: (_) async => ++calls,
      );
    });

    test('getCachedValue does not trigger fetch', () async {
      expect(await resource.getCachedValue(key), isNull);
      expect(calls, 0);
      await resource.get(key);
      expect(await resource.getCachedValue(key), 1);
      expect(await resource.getCachedValue(key, synchronized: false), 1);
      expect(calls, 1);
    });

    test('putValue stores not stale value and notifies listeners', () async {
      await resource.putValue(key, 10);
      expect(describe(await resource.get(key)), 'success(10)');
      expect(calls, 0);

      final recorder = Recorder(resource.asStream(key));
      await pump();
      await resource.putValue(key, 11);
      await pump();
      expect(recorder.successes, [10, 11]);
      await recorder.cancel();
    });

    test('updateCachedValue edits value and notifies listeners', () async {
      final recorder = Recorder(resource.asStream(key));
      await pump();

      await resource.updateCachedValue(key, (value) => value! + 10);
      await pump();
      expect(recorder.successes, [1, 11]);
      // Updated value is still not stale
      expect(describe(await resource.get(key)), 'success(11)');
      expect(calls, 1);
      await recorder.cancel();
    });

    test('updateCachedValue does not make fresh cache stale', () async {
      final resource = CachedResource<String, int>.inMemory(
        'test',
        fetch: (_) async => ++calls,
        cacheDuration: const CacheDuration(minutes: 5),
      );
      await resource.get(key);
      await resource.updateCachedValue(key, (value) => value! + 10);
      expect(describe(await resource.get(key)), 'success(11)');
      expect(calls, 1);
    });

    test('updateCachedValue with null result removes value', () async {
      final recorder = Recorder(resource.asStream(key));
      await pump();

      await resource.updateCachedValue(key, (_) => null);
      await pump();
      expect(await resource.getCachedValue(key), isNull);
      expect(recorder.successes, [1], reason: 'notifyOnNull is false');
      await recorder.cancel();

      // There is no cache, so it will be fetched
      expect(describe(await resource.get(key)), 'success(2)');
    });

    test('updateCachedValue with null result notifies if requested', () async {
      final recorder = Recorder(resource.asStream(key));
      await pump();
      await resource.updateCachedValue(key, (_) => null, notifyOnNull: true);
      await pump();
      expect(recorder.successes, [1, null]);
      await recorder.cancel();
    });

    test(
      'value created by updateCachedValue is replaced by fetched one',
      () async {
        // The value did not come from the fetch, so it is stale.
        await resource.updateCachedValue(key, (value) => value ?? 100);
        expect(await resource.getCachedValue(key), 100);

        final recorder = Recorder(resource.asStream(key));
        await pump();
        expect(recorder.log, ['loading(100)', 'success(1)']);
        await recorder.cancel();
      },
    );

    test('remove deletes value and closes subscriptions', () async {
      final recorder = Recorder(resource.asStream(key));
      final other = Recorder(resource.asStream('other'));
      await pump();

      await resource.remove(key);
      await pump();
      expect(recorder.isDone, isTrue);
      expect(other.isDone, isFalse);
      expect(await resource.getCachedValue(key), isNull);
      expect(await resource.getCachedValue('other'), isNotNull);

      // Resource can be used again
      expect((await resource.get(key)).isSuccess, isTrue);
      expect(calls, 3);
      await other.cancel();
    });

    test('clearAll clears storage and keeps subscriptions', () async {
      final recorder = Recorder(resource.asStream(key));
      await resource.get('other');
      await pump();

      await resource.clearAll();
      expect(await resource.getCachedValue(key), isNull);
      expect(await resource.getCachedValue('other'), isNull);
      expect(recorder.isDone, isFalse);

      // Value will be fetched again and listener receives it
      expect(describe(await resource.get(key)), 'success(3)');
      await pump();
      expect(recorder.successes, [1, 3]);
      await recorder.cancel();
    });

    test('clearAll closes subscriptions if requested', () async {
      final recorder = Recorder(resource.asStream(key));
      await pump();
      await resource.clearAll(closeSubscriptions: true);
      await pump();
      expect(recorder.isDone, isTrue);
      expect(await resource.getCachedValue(key), isNull);
      expect(describe(await resource.get(key)), 'success(2)');
    });

    test('clearAllCache clears storage', () async {
      await resource.get(key);
      await resource.clearAllCache();
      expect(await resource.getCachedValue(key), isNull);
      expect(describe(await resource.get(key)), 'success(2)');
    });
  });

  group('invalidate', () {
    late int calls;
    late CachedResource<String, int> resource;

    setUp(() {
      calls = 0;
      resource = CachedResource<String, int>.inMemory(
        'test',
        fetch: (_) async => ++calls,
      );
    });

    test('emits loading with data and then reloaded value', () async {
      final recorder = Recorder(resource.asStream(key));
      await pump();
      await resource.invalidate(key);
      await pump();
      expect(recorder.log, [
        'loading(null)',
        'success(1)',
        'loading(1)',
        'success(2)',
      ]);
      await recorder.cancel();
    });

    test('does not emit loading if emitLoadingOnReload is false', () async {
      final recorder = Recorder(resource.asStream(key));
      await pump();
      await resource.invalidate(key, emitLoadingOnReload: false);
      await pump();
      expect(recorder.log, ['loading(null)', 'success(1)', 'success(2)']);
      await recorder.cancel();
    });

    test(
      'does not reload listened resource if reloadIfListened is false',
      () async {
        final recorder = Recorder(resource.asStream(key));
        await pump();
        await resource.invalidate(key, reloadIfListened: false);
        await pump();
        expect(calls, 1);
        // Invalidated value is kept in cache for offline usage
        expect(await resource.getCachedValue(key), 1);

        // But it is stale, so next request fetches it
        expect(describe(await resource.get(key)), 'success(2)');
        await pump();
        expect(recorder.successes, [1, 2]);
        await recorder.cancel();
      },
    );

    test('invalidated value is available if reload failed', () async {
      var fail = false;
      final resource = CachedResource<String, int>.inMemory(
        'test',
        fetch: (_) async => fail ? throw StateError('error') : 1,
      );
      final recorder = Recorder(resource.asStream(key));
      await pump();

      fail = true;
      await resource.invalidate(key);
      await pump();
      expect(recorder.log, [
        'loading(null)',
        'success(1)',
        'loading(1)',
        'error(1)',
      ]);

      // Cache is still stale, so next request tries again
      fail = false;
      expect(describe(await resource.get(key)), 'success(1)');
      await recorder.cancel();
    });

    test('of empty cache does nothing', () async {
      await resource.invalidate(key);
      expect(calls, 0);
      expect(await resource.getCachedValue(key), isNull);
    });
  });
}
