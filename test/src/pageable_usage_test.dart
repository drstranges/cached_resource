import 'dart:async';
import 'dart:convert';

import 'package:cached_resource/cached_resource.dart';
import 'package:test/test.dart';

import '../util/test_utils.dart';

/// Fake server with list of items.
class _Server {
  _Server(int count) : items = List.generate(count, (i) => i);

  List<int> items;
  final requests = <String>[];

  /// Loader for [SizePageableResource]. Page starts from 1.
  Future<PageableResponse<int>> byPage(String key, int page, int size) async {
    requests.add('page=$page');
    return PageableResponse(
      items.skip((page - 1) * size).take(size).toList(),
      meta: {'total': items.length},
    );
  }

  /// Loader for [OffsetPageableResource].
  Future<PageableResponse<int>> byOffset(
    String key,
    int offset,
    int limit,
  ) async {
    requests.add('offset=$offset');
    return PageableResponse(
      items.skip(offset).take(limit).toList(),
      meta: {'total': items.length},
    );
  }
}

class _ReusingSizeResource extends SizePageableResource<String, int> {
  _ReusingSizeResource(_Server server)
    : super.inMemory('test', loadPage: server.byPage, pageSize: 3);

  @override
  bool canReuseCache(
    SizePageableData<int> cache,
    PageableResponse<int> firstPageResponse,
  ) => cache.items.take(pageSize).join() == firstPageResponse.items.join();

  @override
  bool isLoadedAll(PageableResponse<int> response, int pageSize) =>
      response.items.isEmpty;

  @override
  Map<String, dynamic>? buildMeta(
    SizePageableData<int>? data,
    PageableResponse<int> nextPageResponse,
  ) => {'pages': ((data?.meta?['pages'] as int?) ?? 0) + 1};
}

class _ReusingOffsetResource extends OffsetPageableResource<String, int> {
  _ReusingOffsetResource(_Server server)
    : super.inMemory('test', loadPage: server.byOffset, pageSize: 3);

  @override
  bool canReuseCache(PageableData<int> cache, List<int> firstPageResponse) =>
      cache.items.take(pageSize).join() == firstPageResponse.join();

  @override
  void checkConsistency(
    PageableData<int>? data,
    PageableResponse<int> nextPageResponse,
  ) {
    if (data != null &&
        data.meta?['total'] != nextPageResponse.meta?['total']) {
      throw const InconsistentPageDataException('total count was changed');
    }
  }
}

class _CustomSizeData extends SizePageableData<int> {
  const _CustomSizeData({required super.nextPage, required super.items});
}

class _CustomSizeFactory extends SizePageableDataFactory<int> {
  const _CustomSizeFactory();

  @override
  SizePageableData<int> create({
    required int? nextPage,
    required List<int> items,
    Map<String, dynamic>? meta,
  }) => _CustomSizeData(nextPage: nextPage, items: items);
}

class _CustomOffsetData extends PageableData<int> {
  const _CustomOffsetData({required super.loadedAll, required super.items});
}

class _CustomOffsetFactory extends PageableDataFactory<int> {
  const _CustomOffsetFactory();

  @override
  PageableData<int> create({
    required bool loadedAll,
    required List<int> items,
    Map<String, dynamic>? meta,
  }) => _CustomOffsetData(loadedAll: loadedAll, items: items);
}

void main() {
  const key = 'key';

  tearDown(() => ResourceConfig.setup());

  group('SizePageableResource', () {
    late _Server server;
    late SizePageableResource<String, int> resource;

    setUp(() {
      server = _Server(7);
      resource = SizePageableResource<String, int>.inMemory(
        'test',
        loadPage: server.byPage,
        pageSize: 3,
      );
    });

    test('stream emits first page and then all loaded items', () async {
      final recorder = Recorder(resource.asStream(key));
      await pump();
      expect(recorder.successes.last?.items, [0, 1, 2]);
      expect(recorder.successes.last?.nextPage, 2);
      expect(recorder.successes.last?.loadedAll, isFalse);
      expect(recorder.successes.last?.meta, {'total': 7});

      await resource.loadNextPage(key);
      await pump();
      expect(recorder.successes.last?.items, [0, 1, 2, 3, 4, 5]);
      expect(recorder.successes.last?.nextPage, 3);
      expect(recorder.successes, hasLength(2));
      await recorder.cancel();
    });

    test('loads pages until all items are loaded', () async {
      await resource.resource.get(key);
      await resource.loadNextPage(key);
      await resource.loadNextPage(key);
      final data = await resource.getCachedValue(key);
      expect(data?.items, [0, 1, 2, 3, 4, 5, 6]);
      expect(data?.loadedAll, isTrue);
      expect(data?.nextPage, isNull);

      // No more requests if all items are loaded
      await resource.loadNextPage(key);
      expect(server.requests, ['page=1', 'page=2', 'page=3']);
    });

    test('empty page means that all items are loaded', () async {
      server.items = [0, 1, 2];
      await resource.resource.get(key);
      expect((await resource.getCachedValue(key))?.loadedAll, isFalse);
      await resource.loadNextPage(key);
      final data = await resource.getCachedValue(key);
      expect(data?.items, [0, 1, 2]);
      expect(data?.loadedAll, isTrue);
    });

    test('loadNextPage loads the first page if cache is empty', () async {
      await resource.loadNextPage(key);
      expect((await resource.getCachedValue(key))?.items, [0, 1, 2]);
      expect(server.requests, ['page=1']);
    });

    test('second request is ignored while the next page is loading', () async {
      await resource.resource.get(key);
      await Future.wait([
        resource.loadNextPage(key),
        resource.loadNextPage(key),
      ]);
      expect(server.requests, ['page=1', 'page=2']);
    });

    test('throws if the next page has already loaded items', () async {
      await resource.resource.get(key);
      // New item on the top shifts all items
      server.items = [100, ...server.items];
      await expectLater(
        resource.loadNextPage(key),
        throwsA(isA<InconsistentPageDataException>()),
      );
      // Cached data was not changed
      expect((await resource.getCachedValue(key))?.items, [0, 1, 2]);
    });

    test('duplicates detection can be disabled', () async {
      final resource = SizePageableResource<String, int>.inMemory(
        'test',
        loadPage: server.byPage,
        pageSize: 3,
        duplicatesDetectionEnabled: false,
      );
      await resource.resource.get(key);
      server.items = [100, ...server.items];
      await resource.loadNextPage(key);
      expect((await resource.getCachedValue(key))?.items, [0, 1, 2, 2, 3, 4]);
    });

    test(
      'error of loading next page is thrown and does not break data',
      () async {
        var fail = false;
        final resource = SizePageableResource<String, int>.inMemory(
          'test',
          pageSize: 3,
          loadPage: (key, page, size) => fail
              ? Future.error(StateError('error'))
              : server.byPage(key, page, size),
        );
        final recorder = Recorder(resource.asStream(key));
        await pump();

        fail = true;
        await expectLater(resource.loadNextPage(key), throwsStateError);
        await pump();
        expect(recorder.events.last.isSuccess, isTrue);
        expect(recorder.events.last.data?.items, [0, 1, 2]);

        fail = false;
        await resource.loadNextPage(key);
        expect((await resource.getCachedValue(key))?.items, [0, 1, 2, 3, 4, 5]);
        await recorder.cancel();
      },
    );

    test('invalidate resets data to the first page', () async {
      final recorder = Recorder(resource.asStream(key));
      await pump();
      await resource.loadNextPage(key);
      server.items = [100, ...server.items];

      await resource.invalidate(key);
      await pump();
      expect(recorder.successes.last?.items, [100, 0, 1]);
      expect(recorder.successes.last?.nextPage, 2);
      expect(recorder.successes.last?.meta, {'total': 8});
      await recorder.cancel();
    });

    test('next page is ignored if data was changed while loading', () async {
      final gate = Completer<void>();
      final resource = SizePageableResource<String, int>.inMemory(
        'test',
        pageSize: 3,
        loadPage: (key, page, size) async {
          if (page == 2) await gate.future;
          return server.byPage(key, page, size);
        },
      );
      await resource.resource.get(key);

      final loading = resource.loadNextPage(key);
      await pump();
      await resource.putValue(
        key,
        const SizePageableData(nextPage: 2, items: [9, 8, 7]),
      );
      gate.complete();
      await loading;
      expect((await resource.getCachedValue(key))?.items, [9, 8, 7]);
    });

    test('cached data can be edited', () async {
      final recorder = Recorder(resource.asStream(key));
      await pump();
      await resource.updateCachedValue(
        key,
        (data) => SizePageableData(
          nextPage: data!.nextPage,
          items: data.items.where((item) => item != 1).toList(),
          meta: data.meta,
        ),
      );
      await pump();
      expect(recorder.successes.last?.items, [0, 2]);

      // Next page is appended to edited data
      await resource.loadNextPage(key);
      expect((await resource.getCachedValue(key))?.items, [0, 2, 3, 4, 5]);
      await recorder.cancel();
    });

    test('remove and clearAll delete loaded pages', () async {
      await resource.resource.get('a');
      await resource.resource.get('b');
      await resource.remove('a');
      expect(await resource.getCachedValue('a'), isNull);
      expect(await resource.getCachedValue('b'), isNotNull);
      await resource.clearAll();
      expect(await resource.getCachedValue('b'), isNull);
    });

    test('behaviour can be customized by overriding', () async {
      final resource = _ReusingSizeResource(server);
      await resource.resource.get(key);
      await resource.loadNextPage(key);
      expect((await resource.getCachedValue(key))?.meta, {'pages': 2});

      // First page is the same => all loaded pages are kept
      await resource.invalidate(key);
      final reused = (await resource.resource.get(key)).data;
      expect(reused?.items, [0, 1, 2, 3, 4, 5]);
      expect(reused?.nextPage, 3);

      // First page was changed => reset to the first page
      server.items = [100, ...server.items];
      await resource.invalidate(key);
      expect((await resource.resource.get(key)).data?.items, [100, 0, 1]);

      // Custom [isLoadedAll]: only empty page is the last one
      server.items = [0, 1];
      await resource.invalidate(key);
      expect((await resource.resource.get(key)).data?.loadedAll, isFalse);
      await resource.loadNextPage(key);
      expect((await resource.getCachedValue(key))?.loadedAll, isTrue);
    });

    test('custom data factory is used', () async {
      for (final resource in [
        SizePageableResource<String, int>.inMemory(
          'test',
          loadPage: server.byPage,
          pageSize: 3,
          pageableDataFactory: const _CustomSizeFactory(),
        ),
        SizePageableResource<String, int>(
          storage: MemoryResourceStorage(storageName: 'test'),
          loadPage: server.byPage,
          pageSize: 3,
          pageableDataFactory: const _CustomSizeFactory(),
        ),
      ]) {
        expect((await resource.resource.get(key)).data, isA<_CustomSizeData>());
        await resource.loadNextPage(key);
        final data = await resource.getCachedValue(key);
        expect(data, isA<_CustomSizeData>());
        expect(data?.items, [0, 1, 2, 3, 4, 5]);
      }
    });

    test('stale data is reloaded from the first page', () async {
      final storage = MemoryResourceStorage<String, SizePageableData<int>>(
        storageName: 'test',
        timestampProvider: TimestampProvider.from(
          () =>
              DateTime.now().millisecondsSinceEpoch -
              const Duration(minutes: 2).inMilliseconds,
        ),
      );
      final resource = SizePageableResource<String, int>(
        storage: storage,
        loadPage: server.byPage,
        pageSize: 3,
        cacheDuration: const CacheDuration(minutes: 1),
      );
      await resource.resource.get(key);
      await resource.resource.get(key);
      expect(server.requests, ['page=1', 'page=1']);
    });

    test('persistent data is restored with all pages and meta', () async {
      ResourceConfig.setup(persistentStorageFactory: FakeStorageProvider());
      SizePageableResource<String, int> create() =>
          SizePageableResource<String, int>.persistent(
            'pages',
            loadPage: server.byPage,
            pageSize: 3,
          );

      final beforeRestart = create();
      await beforeRestart.resource.get(key);
      await beforeRestart.loadNextPage(key);

      final afterRestart = create();
      final restored = (await afterRestart.resource.get(key)).data;
      expect(restored?.items, [0, 1, 2, 3, 4, 5]);
      expect(restored?.nextPage, 3);
      expect(restored?.meta, {'total': 7});
      expect(server.requests, ['page=1', 'page=2']);

      await afterRestart.loadNextPage(key);
      expect((await afterRestart.getCachedValue(key))?.loadedAll, isTrue);
    });

    test('persistent data of models is restored using decoder', () async {
      ResourceConfig.setup(persistentStorageFactory: FakeStorageProvider());
      SizePageableResource<String, User> create() =>
          SizePageableResource<String, User>.persistent(
            'users',
            pageSize: 2,
            decode: User.fromJson,
            loadPage: (key, page, size) async => PageableResponse(
              List.generate(size, (i) => User(page * 10 + i, 'User')),
            ),
          );

      await create().resource.get(key);
      expect((await create().getCachedValue(key))?.items, const [
        User(10, 'User'),
        User(11, 'User'),
      ]);
    });
  });

  group('OffsetPageableResource', () {
    late _Server server;
    late OffsetPageableResource<String, int> resource;

    setUp(() {
      server = _Server(5);
      resource = OffsetPageableResource<String, int>.inMemory(
        'test',
        loadPage: server.byOffset,
        pageSize: 3,
      );
    });

    test('stream emits first page and then all loaded items', () async {
      final recorder = Recorder(resource.asStream(key));
      await pump();
      expect(recorder.successes.last?.items, [0, 1, 2]);
      expect(recorder.successes.last?.loadedAll, isFalse);
      expect(recorder.successes.last?.meta, {'total': 5});

      await resource.loadNextPage(key);
      await pump();
      expect(recorder.successes.last?.items, [0, 1, 2, 3, 4]);
      expect(recorder.successes, hasLength(2));
      await recorder.cancel();
    });

    test(
      'requests pages with intersection until all items are loaded',
      () async {
        await resource.resource.get(key);
        await resource.loadNextPage(key);
        expect((await resource.getCachedValue(key))?.loadedAll, isFalse);
        await resource.loadNextPage(key);
        final data = await resource.getCachedValue(key);
        expect(data?.items, [0, 1, 2, 3, 4]);
        expect(data?.loadedAll, isTrue);
        expect(server.requests, ['offset=0', 'offset=2', 'offset=4']);
      },
    );

    test('skipIfLoadedAll controls request for new items', () async {
      await resource.resource.get(key);
      await resource.loadNextPage(key);
      await resource.loadNextPage(key);
      server.requests.clear();

      await resource.loadNextPage(key, skipIfLoadedAll: true);
      expect(server.requests, isEmpty);

      // By default it checks if there are new items on the server
      server.items = [...server.items, 5];
      await resource.loadNextPage(key);
      expect(server.requests, ['offset=4']);
      expect((await resource.getCachedValue(key))?.items, [0, 1, 2, 3, 4, 5]);
    });

    test(
      'pages are requested without intersection if it is disabled',
      () async {
        final resource = OffsetPageableResource<String, int>.inMemory(
          'test',
          loadPage: server.byOffset,
          pageSize: 3,
          intersectionCount: 0,
        );
        await resource.resource.get(key);
        await resource.loadNextPage(key);
        expect(server.requests, ['offset=0', 'offset=3']);
        final data = await resource.getCachedValue(key);
        expect(data?.items, [0, 1, 2, 3, 4]);
        expect(data?.loadedAll, isTrue);
      },
    );

    test('loadNextPage loads the first page if cache is empty', () async {
      await resource.loadNextPage(key);
      expect((await resource.getCachedValue(key))?.items, [0, 1, 2]);
      expect(server.requests, ['offset=0']);
    });

    test('throws if intersection was changed', () async {
      await resource.resource.get(key);
      server.items = [100, ...server.items];
      await expectLater(
        resource.loadNextPage(key),
        throwsA(isA<InconsistentPageDataException>()),
      );
      expect((await resource.getCachedValue(key))?.items, [0, 1, 2]);
    });

    test('invalidate resets data to the first page', () async {
      final recorder = Recorder(resource.asStream(key));
      await pump();
      await resource.loadNextPage(key);
      server.items = [100, ...server.items];

      await resource.invalidate(key);
      await pump();
      expect(recorder.successes.last?.items, [100, 0, 1]);
      expect(recorder.successes.last?.loadedAll, isFalse);
      await recorder.cancel();
    });

    test('cached data can be put and edited', () async {
      await resource.putValue(
        key,
        const PageableData(loadedAll: false, items: [0, 1]),
      );
      await resource.updateCachedValue(
        key,
        (data) => PageableData(loadedAll: false, items: [...data!.items, 2]),
      );
      expect((await resource.getCachedValue(key))?.items, [0, 1, 2]);
      await resource.loadNextPage(key);
      expect((await resource.getCachedValue(key))?.items, [0, 1, 2, 3, 4]);
    });

    test('remove and clearAll delete loaded pages', () async {
      await resource.resource.get('a');
      await resource.resource.get('b');
      await resource.remove('a');
      expect(await resource.getCachedValue('a'), isNull);
      expect(await resource.getCachedValue('b'), isNotNull);
      await resource.clearAll();
      expect(await resource.getCachedValue('b'), isNull);
    });

    test('behaviour can be customized by overriding', () async {
      final resource = _ReusingOffsetResource(server);
      await resource.resource.get(key);
      await resource.loadNextPage(key);

      // First page is the same => all loaded pages are kept
      await resource.invalidate(key);
      expect((await resource.resource.get(key)).data?.items, [0, 1, 2, 3, 4]);

      // Custom [checkConsistency]
      server.items = [...server.items, 5, 6];
      await expectLater(
        resource.loadNextPage(key),
        throwsA(
          isA<InconsistentPageDataException>().having(
            (e) => e.toString(),
            'toString',
            contains('total count'),
          ),
        ),
      );
    });

    test('custom data factory is used', () async {
      for (final resource in [
        OffsetPageableResource<String, int>.inMemory(
          'test',
          loadPage: server.byOffset,
          pageSize: 3,
          pageableDataFactory: const _CustomOffsetFactory(),
        ),
        OffsetPageableResource<String, int>(
          storage: MemoryResourceStorage(storageName: 'test'),
          loadPage: server.byOffset,
          pageSize: 3,
          pageableDataFactory: const _CustomOffsetFactory(),
        ),
      ]) {
        expect(
          (await resource.resource.get(key)).data,
          isA<_CustomOffsetData>(),
        );
        await resource.loadNextPage(key);
        final data = await resource.getCachedValue(key);
        expect(data, isA<_CustomOffsetData>());
        expect(data?.items, [0, 1, 2, 3, 4]);
      }
    });

    test('constructors check page size and intersection', () {
      Future<PageableResponse<int>> load(String key, int offset, int limit) =>
          server.byOffset(key, offset, limit);
      ResourceConfig.setup(persistentStorageFactory: FakeStorageProvider());

      expect(
        () => OffsetPageableResource<String, int>.inMemory(
          'test',
          loadPage: load,
          pageSize: 1,
          intersectionCount: 1,
        ),
        throwsA(isA<AssertionError>()),
      );
      expect(
        () => OffsetPageableResource<String, int>.inMemory(
          'test',
          loadPage: load,
          intersectionCount: -1,
        ),
        throwsA(isA<AssertionError>()),
      );
      expect(
        () => OffsetPageableResource<String, int>.persistent(
          'test',
          loadPage: load,
          pageSize: 1,
          intersectionCount: 1,
        ),
        throwsA(isA<AssertionError>()),
      );
      expect(
        () => OffsetPageableResource<String, int>(
          storage: MemoryResourceStorage(storageName: 'test'),
          loadPage: load,
          pageSize: 1,
          intersectionCount: 1,
        ),
        throwsA(isA<AssertionError>()),
      );
    });

    test('persistent data is restored with all pages and meta', () async {
      ResourceConfig.setup(persistentStorageFactory: FakeStorageProvider());
      OffsetPageableResource<String, int> create() =>
          OffsetPageableResource<String, int>.persistent(
            'pages',
            loadPage: server.byOffset,
            pageSize: 3,
          );

      final beforeRestart = create();
      await beforeRestart.resource.get(key);
      await beforeRestart.loadNextPage(key);

      final restored = (await create().resource.get(key)).data;
      expect(restored?.items, [0, 1, 2, 3, 4]);
      expect(restored?.loadedAll, isFalse);
      expect(restored?.meta, {'total': 5});
      expect(server.requests, ['offset=0', 'offset=2']);
    });
  });

  group('pageable data', () {
    test('PageableData equality and hash code', () {
      PageableData<int> create([List<int> items = const [1, 2]]) =>
          PageableData(
            loadedAll: false,
            items: List.of(items),
            meta: {
              'tags': ['a'],
            },
          );
      expect(create(), create());
      expect(create().hashCode, create().hashCode);
      expect(create(), isNot(create([1])));
      expect(
        create(),
        isNot(
          PageableData(loadedAll: true, items: [1, 2], meta: create().meta),
        ),
      );
    });

    test('SizePageableData equality and hash code', () {
      SizePageableData<int> create([int? nextPage = 2]) => SizePageableData(
        nextPage: nextPage,
        items: [1, 2],
        meta: {
          'tags': ['a'],
        },
      );
      expect(create(), create());
      expect(create().hashCode, create().hashCode);
      expect(create(), isNot(create(3)));
      expect(create(null).loadedAll, isTrue);
    });

    test('PageableResponse equality and hash code', () {
      PageableResponse<int> create() =>
          PageableResponse([1, 2], meta: {'a': 1});
      expect(create(), create());
      expect(create().hashCode, create().hashCode);
      expect(create(), isNot(PageableResponse([1, 2])));
    });

    test('PageableData is restored from JSON', () async {
      const data = PageableData(
        loadedAll: true,
        items: [User(1, 'John')],
        meta: {'total': 1},
      );
      final decode = PageableData.defaultJsonStorageDecoder<User>(
        User.fromJson,
      );
      final restored = await decode(jsonDecode(jsonEncode(data)));
      expect(restored, data);
    });

    test('SizePageableData is restored from JSON', () async {
      const data = SizePageableData(
        nextPage: 4,
        items: ['a', 'b'],
        meta: {'total': 10},
      );
      final decode = SizePageableData.defaultJsonStorageDecoder<String>(null);
      final restored = await decode(jsonDecode(jsonEncode(data)));
      expect(restored, data);

      const last = SizePageableData<String>(nextPage: null, items: []);
      expect(await decode(jsonDecode(jsonEncode(last))), last);
    });
  });
}
