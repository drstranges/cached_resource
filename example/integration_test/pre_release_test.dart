// Copyright 2024 The Cached Resource Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

// Pre-release check of cached_resource with real persistent (Hive)
// and secure (flutter_secure_storage) storages.
//
// Run on an emulator or a device:
//
//   cd example
//   flutter test integration_test/pre_release_test.dart -d <deviceId>
//
// Warning: the test deletes all data stored by the example app.

import 'dart:async';

import 'package:cached_resource/cached_resource.dart';
import 'package:example/api/product_api.dart';
import 'package:example/main.dart';
import 'package:example/repository/visibility_repository.dart';
import 'package:example/util/executor.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:resource_storage_hive/resource_storage_hive.dart';
import 'package:resource_storage_secure/resource_storage_secure.dart';

const _key = 'key';
const _timeout = Duration(seconds: 10);

String _describe(Resource<Object?> resource) =>
    '${resource.state.name}(${resource.data})';

/// Pumps frames until [finder] finds a widget.
Future<void> _pumpUntilFound(
  WidgetTester tester,
  Finder finder, {
  Duration timeout = const Duration(seconds: 15),
}) async {
  final end = DateTime.now().add(timeout);
  while (finder.evaluate().isEmpty) {
    if (DateTime.now().isAfter(end)) {
      fail('Timeout: widget was not found: $finder');
    }
    await tester.pump(const Duration(milliseconds: 100));
  }
}

List<Product> _products(int count, {String price = '\$1'}) => List.generate(
  count,
  (i) => Product(
    id: '$i',
    title: 'Product $i',
    iconUrl: 'phone_android',
    price: price,
  ),
);

String _titles(Iterable<Product>? products) =>
    products?.map((p) => '${p.title} ${p.price}').join(', ') ?? 'null';

/// Fake server with stores for pageable resources.
class _StoreServer {
  final stores = List.generate(7, (i) => ProductStore(name: 'Store $i'));
  final requests = <String>[];

  Future<PageableResponse<ProductStore>> byOffset(
    String key,
    int offset,
    int limit,
  ) async {
    requests.add('offset=$offset');
    return PageableResponse(
      stores.skip(offset).take(limit).toList(),
      meta: {'totalCount': stores.length},
    );
  }

  Future<PageableResponse<ProductStore>> byPage(
    String key,
    int page,
    int size,
  ) async {
    requests.add('page=$page');
    return PageableResponse(
      stores.skip((page - 1) * size).take(size).toList(),
      meta: {'totalCount': stores.length},
    );
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    ResourceConfig.setup(
      persistentStorageFactory: const HiveResourceStorageProvider(),
      secureStorageFactory: const FlutterSecureResourceStorageProvider(),
    );
    // Start from clean state.
    await HiveResourceStorage.clearAllStorage();
  });

  group('persistent storage', () {
    testWidgets('fetched value is stored and restored without fetch', (
      tester,
    ) async {
      var calls = 0;
      CachedResource<String, int> create() =>
          CachedResource<String, int>.persistent(
            'it_counter',
            fetch: (_) async => ++calls,
          );

      final events = <String>[];
      final resource = create();
      final subscription = resource
          .asStream(_key)
          .map(_describe)
          .listen(events.add);
      await resource.get(_key).timeout(_timeout);
      await Future<void>.delayed(const Duration(milliseconds: 100));
      await subscription.cancel();
      expect(events, ['loading(null)', 'success(1)']);

      // New instance (like after restart of an app) with default duration
      expect(
        _describe(await create().get(_key).timeout(_timeout)),
        'success(1)',
      );
      expect(
        _describe(await create().get(_key).timeout(_timeout)),
        'success(1)',
      );
      expect(calls, 1);
    });

    testWidgets('list of models is stored and decoded', (tester) async {
      var calls = 0;
      CachedResource<String, List<Product>> create({bool isolate = false}) =>
          CachedResource<String, List<Product>>.persistent(
            'it_products',
            fetch: (_) async => _products(3, price: '\$${++calls}'),
            decode: Product.listFromJson,
            cacheDuration: const CacheDuration(minutes: 5),
            executor: isolate ? Executor().execute : null,
          );

      final fetched = await create().get(_key).timeout(_timeout);
      expect(fetched.isSuccess, isTrue);
      expect(
        _titles(fetched.data),
        r'Product 0 $1, Product 1 $1, Product 2 $1',
      );

      final restored = await create().get(_key).timeout(_timeout);
      expect(_titles(restored.data), _titles(fetched.data));
      expect(calls, 1);

      // Decoding in separate isolate
      final decoded = await create(isolate: true).get(_key).timeout(_timeout);
      expect(_titles(decoded.data), _titles(fetched.data));
      expect(calls, 1);
    });

    testWidgets('value is edited, invalidated and removed on disk', (
      tester,
    ) async {
      var calls = 0;
      CachedResource<String, List<Product>> create() =>
          CachedResource<String, List<Product>>.persistent(
            'it_products_edit',
            fetch: (_) async => _products(3, price: '\$${++calls}'),
            decode: Product.listFromJson,
            cacheDuration: const CacheDuration(minutes: 5),
          );

      await create().get(_key).timeout(_timeout);
      await create().updateCachedValue(
        _key,
        (products) => products?.where((p) => p.id != '1').toList(),
      );
      // Edited value is still fresh
      expect(
        _titles((await create().get(_key).timeout(_timeout)).data),
        r'Product 0 $1, Product 2 $1',
      );
      expect(calls, 1);

      // Invalidated value is stale for a new instance
      await create().invalidate(_key).timeout(_timeout);
      expect(
        _titles(await create().getCachedValue(_key)),
        r'Product 0 $1, Product 2 $1',
      );
      expect(
        _titles((await create().get(_key).timeout(_timeout)).data),
        r'Product 0 $2, Product 1 $2, Product 2 $2',
      );
      expect(calls, 2);

      await create().remove(_key).timeout(_timeout);
      expect(await create().getCachedValue(_key), isNull);

      await create().get(_key).timeout(_timeout);
      await create().clearAll().timeout(_timeout);
      expect(await create().getCachedValue(_key), isNull);
    });

    testWidgets('listened resource is reloaded on invalidate', (tester) async {
      var calls = 0;
      final resource = CachedResource<String, int>.persistent(
        'it_invalidate',
        fetch: (_) async => ++calls,
      );
      final events = <String>[];
      final subscription = resource
          .asStream(_key)
          .map(_describe)
          .listen(events.add);
      await resource.get(_key).timeout(_timeout);

      await resource.invalidate(_key).timeout(_timeout);
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(events, [
        'loading(null)',
        'success(1)',
        'loading(1)',
        'success(2)',
      ]);
      await subscription.cancel();
    });

    testWidgets('error of fetch is emitted with cached value', (tester) async {
      var fail = false;
      CachedResource<String, int> create() =>
          CachedResource<String, int>.persistent(
            'it_error',
            fetch: (_) async => fail ? throw Exception('no network') : 1,
          );

      await create().get(_key).timeout(_timeout);
      fail = true;
      final failed = await create()
          .get(_key, forceReload: true)
          .timeout(_timeout);
      expect(_describe(failed), 'error(1)');
      expect(await create().getCachedValue(_key), 1);
    });

    testWidgets('local resource without fetch keeps values', (tester) async {
      CachedResource<VisibilityGroup, bool> create() =>
          CachedResource<VisibilityGroup, bool>.persistent('it_visibility');

      expect(
        _describe(await create().get(VisibilityGroup.price).timeout(_timeout)),
        'success(null)',
      );

      final events = <bool?>[];
      final resource = create();
      final subscription = resource
          .asStream(VisibilityGroup.price)
          .where((r) => r.isSuccess)
          .listen((r) => events.add(r.data));
      // Wait for the initial value
      await resource.get(VisibilityGroup.price).timeout(_timeout);
      await Future<void>.delayed(const Duration(milliseconds: 100));
      Future<void> toggle() => resource.updateCachedValue(
        VisibilityGroup.price,
        (visible) => !(visible ?? true),
      );
      await toggle();
      await toggle();
      await toggle();
      await Future<void>.delayed(const Duration(milliseconds: 100));
      await subscription.cancel();
      expect(events, [null, false, true, false]);

      // New instance, any cache duration: value is never stale without fetch
      final restored = CachedResource<VisibilityGroup, bool>.persistent(
        'it_visibility',
        cacheDuration: const CacheDuration(seconds: 0),
      );
      expect(
        _describe(await restored.get(VisibilityGroup.price).timeout(_timeout)),
        'success(false)',
      );
      expect(
        _describe(
          await restored.get(VisibilityGroup.accountBalance).timeout(_timeout),
        ),
        'success(null)',
      );

      await restored.invalidate(VisibilityGroup.price).timeout(_timeout);
      expect(await create().getCachedValue(VisibilityGroup.price), isFalse);
    });

    testWidgets('remove and clearAll work while fetch is in flight', (
      tester,
    ) async {
      final fetches = <Completer<int>>[];
      final resource = CachedResource<String, int>.persistent(
        'it_in_flight',
        fetch: (_) {
          fetches.add(Completer());
          return fetches.last.future;
        },
      );

      var subscription = resource.asStream(_key).listen((_) {});
      await Future<void>.delayed(const Duration(milliseconds: 200));
      await resource.remove(_key).timeout(_timeout);
      fetches.last.complete(1);
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(await resource.getCachedValue(_key), isNull);
      await subscription.cancel();

      final results = <int?>[];
      subscription = resource
          .asStream(_key)
          .where((r) => r.isSuccess)
          .listen((r) => results.add(r.data));
      await Future<void>.delayed(const Duration(milliseconds: 200));
      await resource.clearAll().timeout(_timeout);
      fetches.last.complete(2);
      await Future<void>.delayed(const Duration(milliseconds: 200));
      // Outdated result was dropped and value is fetching again
      expect(await resource.getCachedValue(_key, synchronized: false), isNull);
      expect(results, isEmpty);
      fetches.last.complete(3);
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(results, [3]);
      expect(await resource.getCachedValue(_key), 3);
      await subscription.cancel();
    });

    testWidgets('long and non ASCII keys are supported', (tester) async {
      CachedResource<String, String> create() =>
          CachedResource<String, String>.persistent(
            'it_keys',
            fetch: (key) async => 'value of ${key.hashCode}',
          );

      final keys = [
        'ключ ✓',
        '鍵' * 200,
        'https://example.com/${'path/' * 100}?a',
        'https://example.com/${'path/' * 100}?b',
      ];
      for (final key in keys) {
        final fetched = await create().get(key).timeout(_timeout);
        expect(_describe(fetched), 'success(value of ${key.hashCode})');
      }
      for (final key in keys) {
        expect(await create().getCachedValue(key), 'value of ${key.hashCode}');
      }
      // Storage is still readable and values can be removed one by one
      await create().remove(keys[2]).timeout(_timeout);
      expect(await create().getCachedValue(keys[2]), isNull);
      expect(
        await create().getCachedValue(keys[3]),
        'value of ${keys[3].hashCode}',
      );
    });

    testWidgets('offset pageable resource restores pages and meta', (
      tester,
    ) async {
      final server = _StoreServer();
      OffsetPageableResource<String, ProductStore> create() =>
          OffsetPageableResource<String, ProductStore>.persistent(
            'it_stores_offset',
            loadPage: server.byOffset,
            decode: ProductStore.fromJson,
            pageSize: 3,
          );

      final resource = create();
      await resource.resource.get(_key).timeout(_timeout);
      await resource.loadNextPage(_key).timeout(_timeout);

      final restored =
          (await create().resource.get(_key).timeout(_timeout)).data;
      expect(restored?.items.map((s) => s.name), [
        'Store 0',
        'Store 1',
        'Store 2',
        'Store 3',
        'Store 4',
      ]);
      expect(restored?.loadedAll, isFalse);
      expect(restored?.meta, {'totalCount': 7});
      expect(server.requests, ['offset=0', 'offset=2']);

      final next = create();
      await next.loadNextPage(_key).timeout(_timeout);
      await next.loadNextPage(_key).timeout(_timeout);
      final all = await create().getCachedValue(_key);
      expect(all?.items, server.stores);
      expect(all?.loadedAll, isTrue);

      await next.invalidate(_key).timeout(_timeout);
      expect(
        (await create().resource.get(_key).timeout(_timeout))
            .data
            ?.items
            .length,
        3,
      );
    });

    testWidgets('size pageable resource restores pages and meta', (
      tester,
    ) async {
      final server = _StoreServer();
      SizePageableResource<String, ProductStore> create() =>
          SizePageableResource<String, ProductStore>.persistent(
            'it_stores_size',
            loadPage: server.byPage,
            decode: ProductStore.fromJson,
            pageSize: 3,
          );

      final resource = create();
      await resource.resource.get(_key).timeout(_timeout);
      await resource.loadNextPage(_key).timeout(_timeout);

      final restored =
          (await create().resource.get(_key).timeout(_timeout)).data;
      expect(restored?.items, server.stores.take(6));
      expect(restored?.nextPage, 3);
      expect(restored?.meta, {'totalCount': 7});
      expect(server.requests, ['page=1', 'page=2']);

      final next = create();
      await next.loadNextPage(_key).timeout(_timeout);
      final all = await create().getCachedValue(_key);
      expect(all?.items, server.stores);
      expect(all?.loadedAll, isTrue);
      await next.loadNextPage(_key).timeout(_timeout);
      expect(server.requests, ['page=1', 'page=2', 'page=3']);
    });
  });

  group('secure storage', () {
    testWidgets('value is stored, restored and removed', (tester) async {
      var calls = 0;
      CachedResource<String, String> create() =>
          CachedResource<String, String>.secure(
            'it_secret',
            fetch: (key) async => 'secret of $key #${++calls}',
          );
      await create().clearAll().timeout(_timeout);

      expect(
        _describe(await create().get('a').timeout(_timeout)),
        'success(secret of a #1)',
      );
      expect(
        _describe(await create().get('b').timeout(_timeout)),
        'success(secret of b #2)',
      );
      // Restored without fetch
      expect(
        _describe(await create().get('a').timeout(_timeout)),
        'success(secret of a #1)',
      );
      expect(calls, 2);

      // Last value is not kept in memory by default
      final resource = create();
      await resource.get('a').timeout(_timeout);
      final events = <String>[];
      final subscription = resource
          .asStream('a')
          .map(_describe)
          .listen(events.add);
      await resource.get('a').timeout(_timeout);
      await Future<void>.delayed(const Duration(milliseconds: 200));
      await subscription.cancel();
      expect(events.first, 'loading(null)');
      expect(events.last, 'success(secret of a #1)');

      await create().invalidate('a').timeout(_timeout);
      expect(
        _describe(await create().get('a').timeout(_timeout)),
        'success(secret of a #3)',
      );

      await create().remove('a').timeout(_timeout);
      expect(await create().getCachedValue('a'), isNull);
      expect(await create().getCachedValue('b'), 'secret of b #2');
    });

    testWidgets('any string can be used as key', (tester) async {
      CachedResource<String, String> create() =>
          CachedResource<String, String>.secure('it_secure_keys');
      await create().clearAll().timeout(_timeout);

      final keys = ['a:b', 'ключ ✓', 'https://example.com/${'p/' * 200}'];
      for (final key in keys) {
        await create().putValue(key, 'value of ${key.hashCode}');
      }
      for (final key in keys) {
        expect(await create().getCachedValue(key), 'value of ${key.hashCode}');
      }
      await create().clearAll().timeout(_timeout);
      expect(await create().getCachedValue(keys.first), isNull);
    });

    testWidgets('clearAll clears only own storage', (tester) async {
      CachedResource<String, String> first() =>
          CachedResource<String, String>.secure('it_secure_first');
      CachedResource<String, String> second() =>
          CachedResource<String, String>.secure('it_secure_second');

      await first().putValue(_key, 'first');
      await second().putValue(_key, 'second');
      await first().clearAll().timeout(_timeout);
      expect(await first().getCachedValue(_key), isNull);
      expect(await second().getCachedValue(_key), 'second');
      await second().clearAll().timeout(_timeout);
      expect(await second().getCachedValue(_key), isNull);
    });
  });

  group('example app', () {
    testWidgets('shows products, toggles prices and opens stores', (
      tester,
    ) async {
      await tester.pumpWidget(const MyApp());

      // Fake api fails on the first request to demonstrate error state.
      final retry = find.text('Retry');
      final product = find.text('Smartphone');
      await _pumpUntilFound(
        tester,
        find.byWidgetPredicate(
          (widget) =>
              widget is Text &&
              (widget.data == 'Retry' || widget.data == 'Smartphone'),
        ),
      );
      if (retry.evaluate().isNotEmpty) {
        await tester.tap(retry);
        await _pumpUntilFound(tester, product);
      }
      expect(find.text('Laptop'), findsOneWidget);

      // Local persistent resource without fetch: visibility of prices
      expect(find.text('***'), findsNothing);
      await tester.tap(find.byIcon(Icons.visibility));
      await _pumpUntilFound(tester, find.text('***'));
      await tester.tap(find.byIcon(Icons.visibility_off));
      await _pumpUntilFound(tester, find.byIcon(Icons.visibility));
      expect(find.text('***'), findsNothing);

      // In-memory resource: product details
      await tester.tap(product);
      await _pumpUntilFound(tester, find.text('Where to buy'));

      // Persistent pageable resource: stores
      await tester.tap(find.text('Where to buy'));
      await _pumpUntilFound(
        tester,
        find.textContaining('Total stores: 200, loaded: 15'),
      );
    });
  });
}
