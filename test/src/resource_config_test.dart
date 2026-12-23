import 'package:cached_resource/cached_resource.dart';
import 'package:test/test.dart';

import '../util/test_utils.dart';

void main() {
  const key = 'key';

  tearDown(() => ResourceConfig.setup());

  group('without setup', () {
    test('in-memory resource is available', () async {
      final resource = CachedResource<String, int>.inMemory('test');
      await resource.putValue(key, 1);
      expect(await resource.getCachedValue(key), 1);
    });

    test('persistent resource throws StateError', () {
      expect(
        () => CachedResource<String, int>.persistent('test'),
        throwsStateError,
      );
      expect(
        () => OffsetPageableResource<String, int>.persistent(
          'test',
          loadPage: (_, _, _) async => PageableResponse([]),
        ),
        throwsStateError,
      );
      expect(
        () => SizePageableResource<String, int>.persistent(
          'test',
          loadPage: (_, _, _) async => PageableResponse([]),
        ),
        throwsStateError,
      );
    });

    test('secure resource throws StateError', () {
      expect(
        () => CachedResource<String, int>.secure('test'),
        throwsStateError,
      );
    });
  });

  group('with configured storages', () {
    late FakeStorageProvider persistent;
    late FakeStorageProvider secure;
    late FakeStorageProvider memory;

    setUp(() {
      persistent = FakeStorageProvider();
      secure = FakeStorageProvider();
      memory = FakeStorageProvider();
      ResourceConfig.setup(
        persistentStorageFactory: persistent,
        secureStorageFactory: secure,
        inMemoryStorageFactory: memory,
      );
    });

    test('each kind of resource uses own storage factory', () {
      CachedResource<String, int>.persistent('p');
      CachedResource<String, int>.secure('s');
      expect(persistent.requested, ['p']);
      expect(secure.requested, ['s']);
      expect(memory.requested, isEmpty);
    });

    test(
      'persistent resource keeps primitive value between restarts',
      () async {
        var calls = 0;
        CachedResource<String, int> create() =>
            CachedResource<String, int>.persistent(
              'counter',
              fetch: (_) async => ++calls,
            );

        expect(describe(await create().get(key)), 'success(1)');
        expect(describe(await create().get(key)), 'success(1)');
        expect(calls, 1);
      },
    );

    test('persistent resource decodes model', () async {
      var calls = 0;
      CachedResource<String, User> create() =>
          CachedResource<String, User>.persistent(
            'user',
            fetch: (_) async => User(++calls, 'John'),
            decode: User.fromJson,
          );

      expect((await create().get(key)).data, const User(1, 'John'));
      expect((await create().get(key)).data, const User(1, 'John'));
      expect(calls, 1);
    });

    test('persistent resource decodes list of models', () async {
      CachedResource<String, List<User>> create() =>
          CachedResource<String, List<User>>.persistent(
            'users',
            decode: (json) => (json as List).map(User.fromJson).toList(),
          );

      await create().putValue(key, const [User(1, 'John'), User(2, 'Jane')]);
      expect(await create().getCachedValue(key), const [
        User(1, 'John'),
        User(2, 'Jane'),
      ]);
    });

    test('invalidated persistent value is stale after restart', () async {
      var calls = 0;
      CachedResource<String, int> create() =>
          CachedResource<String, int>.persistent(
            'counter',
            fetch: (_) async => ++calls,
          );

      await create().get(key);
      await create().invalidate(key);
      expect(describe(await create().get(key)), 'success(2)');
    });

    test('local persistent resource keeps value between restarts', () async {
      CachedResource<String, bool> create() =>
          CachedResource<String, bool>.persistent('settings');

      await create().updateCachedValue(key, (value) => !(value ?? false));
      expect(describe(await create().get(key)), 'success(true)');
      await create().updateCachedValue(key, (value) => !(value ?? false));
      expect(describe(await create().get(key)), 'success(false)');
    });

    test(
      'secure resource does not keep last value in memory by default',
      () async {
        final resource = CachedResource<String, String>.secure(
          'token',
          fetch: (_) async => 'secret',
        );
        await resource.get(key);

        final recorder = Recorder(resource.asStream(key));
        await pump();
        expect(recorder.log, [
          'loading(null)',
          'loading(secret)',
          'success(secret)',
        ]);
        await recorder.cancel();
      },
    );

    test('secure resource keeps last value in memory if enabled', () async {
      final resource = CachedResource<String, String>.secure(
        'token',
        fetch: (_) async => 'secret',
        internalCacheEnabled: true,
      );
      await resource.get(key);

      final recorder = Recorder(resource.asStream(key));
      await pump();
      expect(recorder.log, ['loading(secret)', 'success(secret)']);
      await recorder.cancel();
    });

    test('resources with the same storage name share stored data', () async {
      final first = CachedResource<String, int>.persistent('shared');
      final second = CachedResource<String, int>.persistent('shared');
      await first.putValue(key, 1);
      expect(await second.getCachedValue(key), 1);

      final other = CachedResource<String, int>.persistent('other');
      expect(await other.getCachedValue(key), isNull);
    });
  });

  test('custom in-memory storage factory is used', () async {
    final memory = FakeStorageProvider();
    ResourceConfig.setup(inMemoryStorageFactory: _MemoryProvider(memory));
    final resource = CachedResource<String, int>.inMemory('custom');
    await resource.putValue(key, 1);
    expect(memory.requested, ['custom']);
  });
}

/// In-memory factory does not receive a decoder, so add one.
class _MemoryProvider implements ResourceStorageProvider {
  _MemoryProvider(this._delegate);

  final FakeStorageProvider _delegate;

  @override
  ResourceStorage<K, V> createStorage<K, V>({
    required String storageName,
    StorageDecoder<V>? decode,
    StorageExecutor? executor,
    TimestampProvider? timestampProvider,
    ResourceLogger? logger,
  }) => _delegate.createStorage<K, V>(
    storageName: storageName,
    decode: decode ?? (value) => value as V,
  );
}
