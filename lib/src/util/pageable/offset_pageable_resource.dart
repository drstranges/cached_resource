// Copyright 2024 The Cached Resource Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';
import 'dart:math';

import 'package:cached_resource/cached_resource.dart';
import 'package:collection/collection.dart';

/// Default page size for [OffsetPageableResource]
const defaultResourcePageSize = 15;

/// Default negative shift in offset value during page loading.
const defaultIntersectionCount = 1;

/// Callback to load items from the external source (server api, etc.)
typedef LoadPageCallback<K, V> =
    Future<PageableResponse<V>> Function(K key, int offset, int limit);

@Deprecated('Use PageableDataFactory instead')
typedef OffsetPageableDataFactory<V> = PageableDataFactory<V>;
@Deprecated('Use PageableData instead')
typedef OffsetPageableData<V> = PageableData<V>;

/// Cached resource that allows pageable loading.
class OffsetPageableResource<K, V> {
  /// Creates pageable resource with custom storage
  OffsetPageableResource({
    required ResourceStorage<K, PageableData<V>> storage,
    required LoadPageCallback<K, V> loadPage,
    CacheDuration<K, PageableData<V>>? cacheDuration,
    PageableDataFactory<V>? pageableDataFactory,
    this.pageSize = defaultResourcePageSize,
    this.intersectionCount = defaultIntersectionCount,
    ResourceLogger? logger,
  }) : assert(intersectionCount >= 0),
       assert(pageSize > intersectionCount),
       _loadPage = loadPage,
       _cacheDuration = cacheDuration ?? CacheDuration.neverStale(),
       _logger = logger ?? ResourceConfig.instance.logger,
       _storage = storage,
       _pageableDataFactory = pageableDataFactory ?? PageableDataFactory<V>();

  /// Creates pageable resource with default in-memory storage.
  OffsetPageableResource.inMemory(
    String storageName, {
    required LoadPageCallback<K, V> loadPage,
    CacheDuration<K, PageableData<V>>? cacheDuration,
    PageableDataFactory<V>? pageableDataFactory,
    this.pageSize = defaultResourcePageSize,
    this.intersectionCount = defaultIntersectionCount,
    ResourceLogger? logger,
  }) : assert(intersectionCount >= 0),
       assert(pageSize > intersectionCount),
       _loadPage = loadPage,
       _cacheDuration = cacheDuration ?? CacheDuration.neverStale(),
       _logger = logger ?? ResourceConfig.instance.logger,
       _pageableDataFactory = pageableDataFactory ?? PageableDataFactory<V>(),
       _storage = ResourceConfig.instance.inMemoryStorageFactory
           .createStorage<K, PageableData<V>>(
             storageName: storageName,
             logger: logger ?? ResourceConfig.instance.logger,
           );

  /// Creates pageable resource with default persistent storage.
  ///
  /// [decode] or [decodePageableData] should be provided for complex [V].
  /// Otherwise, the default JSON decoder will be used.
  OffsetPageableResource.persistent(
    String storageName, {
    required LoadPageCallback<K, V> loadPage,
    CacheDuration<K, PageableData<V>>? cacheDuration,
    StorageDecoder<V>? decode,
    StorageDecoder<PageableData<V>>? decodePageableData,
    PageableDataFactory<V>? pageableDataFactory,
    this.pageSize = defaultResourcePageSize,
    this.intersectionCount = defaultIntersectionCount,
    ResourceLogger? logger,
  }) : assert(intersectionCount >= 0),
       assert(pageSize > intersectionCount),
       _loadPage = loadPage,
       _cacheDuration = cacheDuration ?? CacheDuration.neverStale(),
       _logger = logger ?? ResourceConfig.instance.logger,
       _pageableDataFactory = pageableDataFactory ?? PageableDataFactory<V>(),
       _storage = ResourceConfig.instance
           .requirePersistentStorageProvider()
           .createStorage<K, PageableData<V>>(
             storageName: storageName,
             decode:
                 decodePageableData ??
                 PageableData.defaultJsonStorageDecoder<V>(
                   decode,
                   logger ?? ResourceConfig.instance.logger,
                 ),
             logger: logger ?? ResourceConfig.instance.logger,
           );

  /// Page size that used to load data from external source.
  /// Passing as [limit] param in [LoadPageCallback].
  final int pageSize;

  /// Negative shift in offset value during page loading to allow
  /// intersection in results of two consecutive fetch requests.
  /// Intersection is needed to simple check if there is no new items
  /// on the server.
  final int intersectionCount;

  final ResourceStorage<K, PageableData<V>> _storage;

  /// Factory for [PageableData].
  /// Provide custom factory if you want to create custom [PageableData].
  final PageableDataFactory<V> _pageableDataFactory;

  final CacheDuration<K, PageableData<V>> _cacheDuration;
  final LoadPageCallback<K, V> _loadPage;
  final ResourceLogger? _logger;

  /// Keys for which the next page is loading right now.
  final _loadingKeys = <K>{};

  late final CachedResource<K, PageableData<V>> _cachedResource =
      CachedResource(
        storage: _storage,
        fetch: _loadFirstPage,
        cacheDuration: _cacheDuration,
      );

  /// Getter for he resource to access its methods.
  CachedResource<K, PageableData<V>> get resource => _cachedResource;

  /// Creates cold (defer) stream of the resource. On subscribe it triggers
  /// resource to load from cache or external source ([_loadPage] callback)
  /// if cache is stale.
  ///
  /// Set [forceReload] = true to force resource reloading from external source
  /// even if cache is not stale yet.
  ///
  /// Call [loadNextPage] to load new page. After new page loaded it emits
  /// new resource with all loaded items: old + new page.
  Stream<Resource<PageableData<V>>> asStream(
    K key, {
    bool forceReload = false,
  }) => _cachedResource.asStream(key, forceReload: forceReload);

  /// Makes cache stale.
  ///
  /// Also, if [reloadIfListened] (by default) then for each resource that
  /// currently is listened triggers reloading. If [emitLoadingOnReload]
  /// then emits loading state firstly.
  ///
  /// Returns future that completes after reloading finished with success
  /// or error.
  Future<void> invalidate(
    K key, {
    bool reloadIfListened = true,
    bool emitLoadingOnReload = true,
  }) => _cachedResource.invalidate(
    key,
    reloadIfListened: reloadIfListened,
    emitLoadingOnReload: emitLoadingOnReload,
  );

  /// Closes all active subscriptions for the resource assigned to [key]
  /// and deletes its cached value from storage
  Future<void> remove(K key) => _cachedResource.remove(key);

  /// Completely clears resource storage
  /// and if [closeSubscriptions] closes all active subscriptions for resource
  /// of any key that was opened before.
  Future<void> clearAll({bool closeSubscriptions = false}) =>
      _cachedResource.clearAll(closeSubscriptions: closeSubscriptions);

  /// Applies [edit] function to cached value and emit as new success value
  /// If [notifyOnNull] set as true then will emit success(null) in case
  /// if there was a cached value but edit function returned null
  Future<void> updateCachedValue(
    K key,
    PageableData<V>? Function(PageableData<V>? value) edit, {
    bool notifyOnNull = false,
  }) =>
      _cachedResource.updateCachedValue(key, edit, notifyOnNull: notifyOnNull);

  /// Returns cached value if exists
  /// Set [synchronized] to false if you need to call this function
  /// inside [FetchCallable] or [updateCachedValue]
  Future<PageableData<V>?> getCachedValue(K key, {bool synchronized = true}) =>
      _cachedResource.getCachedValue(key, synchronized: synchronized);

  /// Puts new value to cache and emits Resource.success(value)
  Future<void> putValue(K key, PageableData<V> value) =>
      _cachedResource.putValue(key, value);

  /// Loads next page of pageable data and updates cache.
  ///
  /// [skipIfLoadedAll] - if true, then will not load next page if all items
  /// are already loaded. Else, will try to load next page even if
  /// [PageableData.loadedAll] is true.
  ///
  /// Throws [InconsistentPageDataException] when detected that data
  /// was changed on the remote side, so we need to invalidate all data.
  Future<void> loadNextPage(K key, {bool skipIfLoadedAll = false}) async {
    if (!_loadingKeys.add(key)) return;
    _logger?.trace(LoggerLevel.debug, 'PageableRes: Load next page requested');
    try {
      final currentData = (await _cachedResource.getCachedValue(key));
      if (skipIfLoadedAll && currentData?.loadedAll == true) {
        _logger?.trace(
          LoggerLevel.debug,
          'PageableRes: All items are already loaded',
        );
        return;
      }

      // Get offset with shift to overlay [intersectionCount] items
      var loadedCount = currentData?.items.length ?? 0;
      final offset = max(0, loadedCount - intersectionCount);
      final expectedIntersection = offset == 0
          ? loadedCount
          : intersectionCount;

      _logger?.trace(
        LoggerLevel.debug,
        'PageableRes: Load next page with offset=[$offset]',
      );

      final nextPageResponse = await _loadPage(key, offset, pageSize);
      final nextPageItems = nextPageResponse.items;

      await _cachedResource.updateCachedValue(key, (data) {
        if (data != currentData) {
          _logger?.trace(
            LoggerLevel.warning,
            'PageableRes: Cached data was changed during loading next page => ignore next page data',
          );
          return data;
        }
        final oldItems = data?.items ?? <V>[];
        _assertIntersectedItems(oldItems, nextPageItems, expectedIntersection);
        checkConsistency(data, nextPageResponse);
        return _pageableDataFactory.create(
          loadedAll: nextPageItems.length < pageSize,
          items: oldItems + nextPageItems.sublist(expectedIntersection),
          meta: buildMeta(data, nextPageResponse),
        );
      });
    } catch (error, trace) {
      _logger?.trace(
        LoggerLevel.error,
        'PageableRes: Error loading next page',
        error,
        trace,
      );
      rethrow;
    } finally {
      _loadingKeys.remove(key);
    }
  }

  /// Detects if in next page data we receive [expectedIntersectionCount] items
  /// from old data, else throws [InconsistentPageDataException].
  ///
  /// Warning: we assumed that item can not change its relative position.
  /// Warning: In case of N new items inserted and the same amount (N)
  /// of old items deleted on previous pages, it can not be detected this way.
  void _assertIntersectedItems(
    List<V> oldItems,
    List<V> nextPage,
    int expectedIntersectionCount,
  ) {
    if (expectedIntersectionCount == 0) {
      // Nothing to check.
      return;
    }
    final expectedIntersection = oldItems.sublist(
      max(oldItems.length - expectedIntersectionCount, 0),
    );
    final actualItems = nextPage.take(expectedIntersectionCount).toList();

    if (!DeepCollectionEquality().equals(actualItems, expectedIntersection)) {
      _logger?.trace(
        LoggerLevel.warning,
        'PageableRes: Data inconsistent: wrong intersection',
      );
      throw const InconsistentPageDataException();
    }
  }

  Future<PageableData<V>> _loadFirstPage(K key) async {
    // Load first page
    final firstPageResponse = await _loadPage(key, 0, pageSize);
    final items = firstPageResponse.items;
    // Try to detect if we can reuse cached data
    // to not reset cache to the first page.
    final cache = await _cachedResource.getCachedValue(
      key,
      synchronized: false,
    );
    if (cache != null && canReuseCache(cache, items)) {
      return cache;
    }
    return _pageableDataFactory.create(
      loadedAll: items.length < pageSize,
      items: items,
      meta: buildMeta(null, firstPageResponse),
    );
  }

  /// Override this method to build meta information for the next page if needed.
  Map<String, dynamic>? buildMeta(
    PageableData<V>? data,
    PageableResponse<V> nextPageResponse,
  ) {
    return nextPageResponse.meta;
  }

  /// Override this method to check consistency of the data.
  /// If data is inconsistent, throw [InconsistentPageDataException].
  void checkConsistency(
    PageableData<V>? data,
    PageableResponse<V> nextPageResponse,
  ) {
    // Do nothing by default.
  }

  /// Override this method to check if cache can be reused after invalidate.
  /// If cache can be reused, return true.
  /// [cache] - current cached data.
  /// [firstPageResponse] - response of the first page after [invalidate].
  bool canReuseCache(PageableData<V> cache, List<V> firstPageResponse) => false;
}
