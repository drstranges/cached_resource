import 'dart:async';

import 'package:cached_resource/cached_resource.dart';
import 'package:test/test.dart';

const _timeout = Duration(seconds: 2);

Future<void> _pump() => Future<void>.delayed(const Duration(milliseconds: 20));

void main() {
  group('SizePageableResource', () {
    test('works with default cacheDuration', () async {
      final resource = SizePageableResource<String, int>.inMemory(
        'test',
        pageSize: 3,
        loadPage: (key, page, size) async =>
            PageableResponse(List.generate(size, (i) => page * 100 + i)),
      );
      final first = await resource.resource.get('a').timeout(_timeout);
      expect(first.data?.items, [100, 101, 102]);
      final second = await resource.resource.get('a').timeout(_timeout);
      expect(second.data?.items, [100, 101, 102]);

      await resource.loadNextPage('a').timeout(_timeout);
      final cached = await resource.getCachedValue('a');
      expect(cached?.items, [100, 101, 102, 200, 201, 202]);
      expect(cached?.nextPage, 3);
    });

    test('loads next pages of different keys independently', () async {
      final gate = Completer<void>();
      final requests = <String>[];
      final resource = SizePageableResource<String, int>.inMemory(
        'test',
        pageSize: 3,
        loadPage: (key, page, size) async {
          requests.add('$key:$page');
          if (key == 'a') await gate.future;
          return PageableResponse(List.generate(size, (i) => page * 100 + i));
        },
      );

      final loadingA = resource.loadNextPage('a');
      await _pump();
      // Repeated request for the same key is ignored while loading
      await resource.loadNextPage('a').timeout(_timeout);
      // But request for another key is not
      await resource.loadNextPage('b').timeout(_timeout);

      expect(requests, ['a:1', 'b:1']);
      expect((await resource.getCachedValue('b'))?.items, [100, 101, 102]);

      gate.complete();
      await loadingA.timeout(_timeout);
      expect((await resource.getCachedValue('a'))?.items, [100, 101, 102]);
    });
  });

  group('OffsetPageableResource', () {
    List<int> page(int offset, int limit) =>
        List.generate(limit, (i) => offset + i);

    test('works with default cacheDuration', () async {
      final resource = OffsetPageableResource<String, int>.inMemory(
        'test',
        pageSize: 3,
        loadPage: (key, offset, limit) async =>
            PageableResponse(page(offset, limit), meta: {'total': 100}),
      );
      final first = await resource.resource.get('a').timeout(_timeout);
      expect(first.data?.items, [0, 1, 2]);
      final second = await resource.resource.get('a').timeout(_timeout);
      expect(second.data?.items, [0, 1, 2]);

      await resource.loadNextPage('a').timeout(_timeout);
      final cached = await resource.getCachedValue('a');
      // One item of intersection is requested twice
      expect(cached?.items, [0, 1, 2, 3, 4]);
      expect(cached?.loadedAll, isFalse);
      expect(cached?.meta, {'total': 100});
    });

    test('loads next pages of different keys independently', () async {
      final gate = Completer<void>();
      final requests = <String>[];
      final resource = OffsetPageableResource<String, int>.inMemory(
        'test',
        pageSize: 3,
        loadPage: (key, offset, limit) async {
          requests.add('$key:$offset');
          if (key == 'a') await gate.future;
          return PageableResponse(page(offset, limit));
        },
      );

      final loadingA = resource.loadNextPage('a');
      await _pump();
      await resource.loadNextPage('a').timeout(_timeout);
      await resource.loadNextPage('b').timeout(_timeout);

      expect(requests, ['a:0', 'b:0']);
      expect((await resource.getCachedValue('b'))?.items, [0, 1, 2]);

      gate.complete();
      await loadingA.timeout(_timeout);
      expect((await resource.getCachedValue('a'))?.items, [0, 1, 2]);
    });

    test('throws if intersection of pages is inconsistent', () async {
      var shift = 0;
      final resource = OffsetPageableResource<String, int>.inMemory(
        'test',
        pageSize: 3,
        loadPage: (key, offset, limit) async =>
            PageableResponse(page(offset + shift, limit)),
      );
      await resource.loadNextPage('a').timeout(_timeout);
      shift = 10;
      await expectLater(
        resource.loadNextPage('a'),
        throwsA(isA<InconsistentPageDataException>()),
      );
      // And it is possible to load again after error
      shift = 0;
      await resource.loadNextPage('a').timeout(_timeout);
      expect((await resource.getCachedValue('a'))?.items, [0, 1, 2, 3, 4]);
    });
  });
}
