import 'dart:async';

import 'package:cached_resource/cached_resource.dart';
import 'package:test/test.dart';

/// Storage that fails on reading while [failOnRead] is set.
class _FailingStorage<K, V> extends MemoryResourceStorage<K, V> {
  _FailingStorage() : super(storageName: 'failing');

  bool failOnRead = true;

  @override
  Future<CacheEntry<V>?> getOrNull(K key) async {
    if (failOnRead) throw const FormatException('decode failed');
    return super.getOrNull(key);
  }
}

const _timeout = Duration(seconds: 2);

/// Lets all pending microtasks and timers run.
Future<void> _pump() => Future<void>.delayed(const Duration(milliseconds: 20));

void main() {
  const key = 'key';

  group('default cacheDuration', () {
    test('CachedResource loads from cache on second request', () async {
      var calls = 0;
      final resource = CachedResource<String, int>(
        storage: MemoryResourceStorage(storageName: 'test'),
        fetch: (_) async => ++calls,
      );
      expect((await resource.get(key).timeout(_timeout)).data, 1);
      expect((await resource.get(key).timeout(_timeout)).data, 1);
      expect(calls, 1);
    });

    test(
      'CachedResource.inMemory loads from cache on second request',
      () async {
        var calls = 0;
        final resource = CachedResource<String, int>.inMemory(
          'test',
          fetch: (_) async => ++calls,
        );
        expect((await resource.get(key).timeout(_timeout)).data, 1);
        expect((await resource.get(key).timeout(_timeout)).data, 1);
        expect(calls, 1);
      },
    );
  });

  group('loading errors', () {
    test('storage error is emitted and resource recovers', () async {
      final storage = _FailingStorage<String, int>();
      final resource = CachedResource<String, int>(
        storage: storage,
        fetch: (_) async => 7,
      );

      final failed = await resource.get(key).timeout(_timeout);
      expect(failed.isError, isTrue);
      expect(failed.error, isA<FormatException>());

      storage.failOnRead = false;
      final loaded = await resource.get(key).timeout(_timeout);
      expect(loaded.isSuccess, isTrue);
      expect(loaded.data, 7);
    });

    test('storage error is emitted for resource without fetch', () async {
      final storage = _FailingStorage<String, int>();
      final resource = CachedResource<String, int>(storage: storage);

      expect((await resource.get(key).timeout(_timeout)).isError, isTrue);

      storage.failOnRead = false;
      await resource.putValue(key, 3);
      expect((await resource.get(key).timeout(_timeout)).data, 3);
    });

    test(
      'synchronous error of fetch is emitted and resource recovers',
      () async {
        var fail = true;
        final resource = CachedResource<String, int>.inMemory(
          'test',
          fetch: (_) {
            if (fail) throw StateError('sync error');
            return Future.value(1);
          },
        );

        final failed = await resource.get(key).timeout(_timeout);
        expect(failed.isError, isTrue);
        expect(failed.error, isStateError);

        fail = false;
        expect((await resource.get(key).timeout(_timeout)).data, 1);
      },
    );

    test('asynchronous error of fetch is emitted with cached data', () async {
      var fail = false;
      final resource = CachedResource<String, int>.inMemory(
        'test',
        fetch: (_) async => fail ? throw StateError('async error') : 1,
      );
      expect((await resource.get(key).timeout(_timeout)).data, 1);

      fail = true;
      final failed = await resource
          .get(key, forceReload: true)
          .timeout(_timeout);
      expect(failed.isError, isTrue);
      expect(failed.data, 1);
    });
  });

  group('remove and clear while fetch is in flight', () {
    test('remove closes subscriptions and ignores fetch result', () async {
      final fetch = Completer<int>();
      final resource = CachedResource<String, int>.inMemory(
        'test',
        fetch: (_) => fetch.future,
      );
      final done = Completer<void>();
      resource.asStream(key).listen((_) {}, onDone: done.complete);
      await _pump();

      await resource.remove(key).timeout(_timeout);
      await done.future.timeout(_timeout);

      // Late result of the fetch is just ignored.
      fetch.complete(1);
      await _pump();
    });

    test('remove does not let in-flight fetch to store its result', () async {
      final storage = MemoryResourceStorage<String, int>(storageName: 'test');
      final fetch = Completer<int>();
      final resource = CachedResource<String, int>(
        storage: storage,
        fetch: (_) => fetch.future,
      );
      final subscription = resource.asStream(key).listen((_) {});
      await _pump();

      await resource.remove(key).timeout(_timeout);
      fetch.complete(1);
      await _pump();

      expect(await storage.getOrNull(key), isNull);
      await subscription.cancel();
    });

    test('clearAll with closeSubscriptions does not throw', () async {
      final storage = MemoryResourceStorage<String, int>(storageName: 'test');
      final fetch = Completer<int>();
      final resource = CachedResource<String, int>(
        storage: storage,
        fetch: (_) => fetch.future,
      );
      final done = Completer<void>();
      resource.asStream(key).listen((_) {}, onDone: done.complete);
      await _pump();

      await resource.clearAll(closeSubscriptions: true).timeout(_timeout);
      await done.future.timeout(_timeout);
      fetch.complete(1);
      await _pump();

      expect(await storage.getOrNull(key), isNull);
    });

    test(
      'clearAll drops result of in-flight fetch and fetches again',
      () async {
        final storage = MemoryResourceStorage<String, String>(
          storageName: 'test',
        );
        final fetches = <Completer<String>>[];
        final resource = CachedResource<String, String>(
          storage: storage,
          fetch: (_) {
            fetches.add(Completer());
            return fetches.last.future;
          },
        );
        final emitted = <Resource<String>>[];
        final subscription = resource.asStream(key).listen(emitted.add);
        await _pump();
        expect(fetches, hasLength(1));

        await resource.clearAll().timeout(_timeout);
        fetches[0].complete('value before clear');
        await _pump();

        // Outdated value was neither stored nor emitted.
        expect(await storage.getOrNull(key), isNull);
        expect(emitted.where((r) => r.isNotLoading), isEmpty);
        expect(fetches, hasLength(2));

        fetches[1].complete('value after clear');
        await _pump();
        expect((await storage.getOrNull(key))?.value, 'value after clear');
        expect(emitted.last.isSuccess, isTrue);
        expect(emitted.last.data, 'value after clear');
        await subscription.cancel();
      },
    );
  });

  group('invalidate', () {
    test('makes never stale cache stale if there are no listeners', () async {
      var calls = 0;
      final resource = CachedResource<String, int>.inMemory(
        'test',
        fetch: (_) async => ++calls,
      );
      expect((await resource.get(key).timeout(_timeout)).data, 1);

      await resource.invalidate(key).timeout(_timeout);
      expect(calls, 1, reason: 'should not reload if not listened');

      expect((await resource.get(key).timeout(_timeout)).data, 2);
      expect((await resource.get(key).timeout(_timeout)).data, 2);
      expect(calls, 2);
    });

    test('reloads listened resource and completes after reload', () async {
      var calls = 0;
      final resource = CachedResource<String, int>.inMemory(
        'test',
        fetch: (_) async => ++calls,
      );
      final emitted = <Resource<int>>[];
      final subscription = resource.asStream(key).listen(emitted.add);
      await _pump();
      expect(emitted.last.data, 1);

      await resource.invalidate(key).timeout(_timeout);
      expect(calls, 2);
      expect(await resource.getCachedValue(key), 2);
      await _pump();
      expect(emitted.last.isSuccess, isTrue);
      expect(emitted.last.data, 2);
      await subscription.cancel();
    });

    test('completes after reload if fetch was already in flight', () async {
      final fetches = <Completer<int>>[];
      final resource = CachedResource<String, int>.inMemory(
        'test',
        fetch: (_) {
          fetches.add(Completer());
          return fetches.last.future;
        },
      );
      final subscription = resource.asStream(key).listen((_) {});
      await _pump();

      var invalidated = false;
      final invalidate = resource
          .invalidate(key)
          .then((_) => invalidated = true);
      await _pump();

      fetches[0].complete(1);
      await _pump();
      expect(
        invalidated,
        isFalse,
        reason: 'fetch started before invalidate is not a reload',
      );
      expect(fetches, hasLength(2));

      fetches[1].complete(2);
      await invalidate.timeout(_timeout);
      expect(await resource.getCachedValue(key), 2);
      await subscription.cancel();
    });

    test('propagates storage error', () async {
      final storage = _FailingStorage<String, int>();
      final resource = CachedResource<String, int>(
        storage: storage,
        fetch: (_) async => 1,
      );
      await expectLater(resource.invalidate(key), throwsFormatException);
    });
  });

  group('forceReload', () {
    test('get skips result of fetch that was already in flight', () async {
      final fetches = <Completer<int>>[];
      final resource = CachedResource<String, int>.inMemory(
        'test',
        fetch: (_) {
          fetches.add(Completer());
          return fetches.last.future;
        },
      );
      final emitted = <Resource<int>>[];
      final subscription = resource.asStream(key).listen(emitted.add);
      await _pump();

      final forced = resource.get(key, forceReload: true);
      await _pump();
      fetches[0].complete(1);
      await _pump();
      // Regular subscriber receives each result.
      expect(emitted.last.data, 1);
      expect(fetches, hasLength(2));

      fetches[1].complete(2);
      expect((await forced.timeout(_timeout)).data, 2);
      await _pump();
      expect(emitted.last.data, 2);
      await subscription.cancel();
    });

    test('get reloads not stale cache', () async {
      var calls = 0;
      final resource = CachedResource<String, int>.inMemory(
        'test',
        fetch: (_) async => ++calls,
      );
      expect((await resource.get(key).timeout(_timeout)).data, 1);
      expect(
        (await resource.get(key, forceReload: true).timeout(_timeout)).data,
        2,
      );
    });
  });

  group('resource without fetch', () {
    test('emits values that was put or updated', () async {
      final resource = CachedResource<String, int>.inMemory('test');
      final emitted = <Resource<int>>[];
      final subscription = resource.asStream(key).listen(emitted.add);
      await _pump();
      expect(emitted.last.isSuccess, isTrue);
      expect(emitted.last.data, isNull);

      await resource.putValue(key, 1);
      await resource.updateCachedValue(key, (value) => value! + 1);
      await _pump();
      expect(emitted.where((r) => r.isSuccess).map((r) => r.data), [
        null,
        1,
        2,
      ]);
      await subscription.cancel();
    });
  });
}
