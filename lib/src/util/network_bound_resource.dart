// Copyright 2024 The Cached Resource Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';

import 'package:resource_storage/resource_storage.dart';
import 'package:rxdart/rxdart.dart';
import 'package:synchronized/synchronized.dart';

import '../resource.dart';
import 'cache_duration.dart';

/// Callback to load resource from external source, usually from the network
/// by [key] ([key] == [_resourceKey])
typedef FetchCallable<K, V> = Future<V> Function(K key);

/// Implementation of NetworkBoundResource to follow the single source of truth
/// principle.
///
/// Usage:
///
/// ```dart
///   final userResource = NetworkBoundResource(
///     userId,
///     cacheDurationResolver: (_, __) => const Duration(minutes: 15),
///     storage: MemoryResourceStorage(),
///     fetch: userApi.getUserById,
///   );
///
/// void init() {
///   subscription = userResource.asStream().listen((resource) {
///       if (resource.hasData) {
///         final user = resource.data;
///         // ...
///       } else if (resource.isLoading) {
///        // ...
///       } else if (res.isError) {
///        // ...
///       }
///     });
/// }
///
/// void onRefresh() => userResource.invalidate();
///
/// ```
class NetworkBoundResource<K, V> {
  /// Creates NetworkBoundResource for [_resourceKey].
  ///
  /// Each time when [NetworkBoundResource.asStream] called the next sequence
  /// is executed:
  ///
  /// 1. Immediately emits [Resource.loading] state for new subscriber.
  ///    If [internalCacheEnabled] then loading state contains
  ///    the last known value.
  /// 2. Retrieve cached data from [storage].
  /// 3. If [fetch] callback is not provided then emits Resource.success
  ///    with cached data and breaks.
  /// 4. If [fetch] callback is provided and cached data exists
  ///    then [cacheDurationResolver] is called to resolve cache duration.
  /// 5. If cached data is not stale yet - emits [Resource.success] with
  ///    cached data and breaks.
  /// 5. If cached data is stale - [Resource.loading] emits and
  ///    [fetch] callback executes to fetch fresh data.
  /// 6. Regarding the result of [fetch], emits [Resource.success]
  ///    or [Resource.error]
  ///
  NetworkBoundResource(
    this._resourceKey, {
    required ResourceStorage<K, V> storage,
    required CacheDuration<K, V> cacheDuration,
    FetchCallable<K, V>? fetch,
    ResourceLogger? logger,
    TimestampProvider timestampProvider = const TimestampProvider(),
    bool internalCacheEnabled = true,
  })  : _logger = logger,
        _fetch = fetch,
        _cacheDuration = cacheDuration,
        _storage = storage,
        _timestampProvider = timestampProvider,
        _last = _InternalCache<V>(enabled: internalCacheEnabled);

  final K _resourceKey;
  final FetchCallable<K, V>? _fetch;
  final CacheDuration<K, V> _cacheDuration;
  final ResourceStorage<K, V> _storage;
  final ResourceLogger? _logger;

  /// Set custom timestamp provider if you need it in tests
  final TimestampProvider _timestampProvider;

  final _subject = PublishSubject<_Emission<V>>();
  final _lock = Lock(reentrant: true);
  final _InternalCache<V> _last;

  bool _isLoading = false;
  bool _shouldReload = false;
  bool _isClosed = false;

  /// Increments each time the cache is cleared from outside, so a fetch
  /// that is in flight can detect that its result is already outdated.
  int _cacheVersion = 0;

  /// Count of reloads requested with `forceReload`.
  int _requestedReloads = 0;

  /// Count of requested reloads that already satisfied by a finished loading.
  int _completedReloads = 0;

  /// Whether there is at least one subscriber using [asStream].
  bool get hasListener => _subject.hasListener;

  /// Creates cold (defer) stream of the resource. On subscribe, it triggers
  /// resource to load from cache or external source ([_fetch] callback)
  /// if cache is stale.
  ///
  /// Set [forceReload] = true to force resource reloading from external source
  /// even if cache is not stale yet. In this case the stream skips the result
  /// of a loading that was started before the subscription.
  Stream<Resource<V>> asStream({bool forceReload = false}) => Rx.defer(() {
        _requestLoading(forceReload: forceReload);
        // The subscriber that forced reload should not receive the result
        // of a loading that was already in flight before its request.
        final awaitedReload = forceReload ? _requestedReloads : 0;
        return _subject
            .where((emission) =>
                emission.resource.isLoading ||
                emission.completedReloads >= awaitedReload)
            .map((emission) => emission.resource)
            .startWith(Resource.loading(_last.value))
            .distinct();
      });

  /// Applies [edit] function to cached value and emit as new success value
  /// If [notifyOnNull] set as true then will emit success(null) in case
  /// if there was a cached value but edit function returned null
  Future<void> updateCachedValue(
    V? Function(V? value) edit, {
    bool notifyOnNull = false,
  }) async {
    return _lock.synchronized(() async {
      final cache = await _storage.getOrNull(_resourceKey);
      final newValue = edit(cache?.value);

      if (newValue != null) {
        await _storage.put(
          _resourceKey,
          newValue,
          storeTime: cache?.storeTime ?? 0,
        );
        _emit(Resource.success(newValue));
      } else if (cache != null) {
        // newValue is null, so we need to remove old one from cache
        await _storage.remove(_resourceKey);
        if (notifyOnNull) _emit(Resource.success(null));
      }
    });
  }

  void _emit(Resource<V> resource) {
    if (_subject.isClosed) return;
    _last.value = resource.data;
    _subject.add(_Emission(resource, _completedReloads));
  }

  /// Returns cached value if exists
  /// Set [synchronized] to false if you need to call this function
  /// inside [FetchCallable] or [updateCachedValue]
  Future<V?> getCachedValue({bool synchronized = true}) {
    return synchronized
        ? _lock.synchronized(() => _getCachedValue())
        : _getCachedValue();
  }

  Future<V?> _getCachedValue() async {
    final cache = await _storage.getOrNull(_resourceKey);
    return cache?.value;
  }

  /// Puts new value in cache and emits Resource.success(value)
  Future<void> putValue(V value) => _lock.synchronized(() async {
        await _storage.put(_resourceKey, value);
        _emit(Resource.success(value));
      });

  /// Removes resource associated to [_resourceKey] from cache
  Future<void> clearCache() {
    clearInternalCache();
    return _storage.remove(_resourceKey);
  }

  /// Clears the last emitted value kept in memory.
  ///
  /// Call it each time when the storage is cleared from outside: a result of
  /// a fetch that is in flight at this moment will not be stored to the cache,
  /// the resource will be fetched again instead.
  void clearInternalCache() {
    _cacheVersion++;
    _last.clear();
  }

  /// Makes cache stale.
  ///
  /// Also, if [reloadIfListened] (by default) then for each resource that
  /// currently is listened triggers reloading. If [emitLoadingOnReload]
  /// then emits loading state firstly (except if resource is already refreshing).
  ///
  /// Returns future that completes after reloading finished with success
  /// or error.
  Future<void> invalidate({
    bool reloadIfListened = true,
    bool emitLoadingOnReload = false,
  }) async {
    // don't clear cache for offline usage, just override store time
    await _overrideStoreTime(0);

    if (reloadIfListened && hasListener) {
      if (emitLoadingOnReload && !_isLoading) {
        _emit(Resource.loading(_last.value));
      }
      // Wait for the result of reloading
      // (or until the resource is closed).
      await for (final resource in asStream(forceReload: true)) {
        if (resource.isNotLoading) break;
      }
    }
  }

  /// Closes all active subscriptions.
  /// New subscriptions will be closed immediately after this call.
  /// A result of a fetch that is in flight at this moment will be ignored.
  Future<void> close() {
    _isClosed = true;
    return _subject.close();
  }

  void _requestLoading({bool forceReload = false}) async {
    if (_isClosed) return;
    if (forceReload) {
      _shouldReload = true;
      _requestedReloads++;
    }
    if (_isLoading) {
      // don't need to start new loading if there is already loading
      return;
    }
    _isLoading = true;
    try {
      if (_fetch == null) {
        await _loadFromCache();
      } else {
        await _loadFromExternal();
      }
    } catch (error, trace) {
      // Usually it is an error of the storage (reading or decoding).
      // Emit it to not keep subscribers in the loading state forever.
      _shouldReload = false;
      _completedReloads = _requestedReloads;
      _logger?.trace(LoggerLevel.error,
          'Error loading resource by key [$_resourceKey]', error, trace);
      _emit(Resource.error(
        'Error loading resource by key [$_resourceKey]',
        error: error,
        stackTrace: trace,
        data: _last.value,
      ));
    } finally {
      _isLoading = false;
    }

    if (_shouldReload) {
      _requestLoading();
    }
  }

  Future<void> _loadFromCache() => _lock.synchronized(() async {
        // No need to perform another requested loading as fetch was not called yet
        _shouldReload = false;
        final reloads = _requestedReloads;
        final cache = await _storage.getOrNull(_resourceKey);
        _completedReloads = reloads;
        _emit(Resource.success(cache?.value));
      });

  Future<void> _loadFromExternal() => _lock.synchronized(() async {
        assert(_fetch != null);
        final cacheVersion = _cacheVersion;
        // get value from cache
        final cache = await _storage.getOrNull(_resourceKey);
        if (_isClosed) return;
        if (cacheVersion != _cacheVersion) {
          // Cache was cleared while reading => read it again.
          _shouldReload = true;
          return;
        }

        if (_last.value != cache?.value) {
          _emit(Resource.loading(cache?.value));
        }

        // if cache is stale then need to reload resource from external source
        bool shouldReload =
            _shouldReload || (cache != null && _isCacheStale(cache));

        // no need to perform another requested loading as fetch was not called yet
        _shouldReload = false;
        final reloads = _requestedReloads;

        if (cache != null && !shouldReload) {
          // There is not stale cache and forceReload not requested
          _completedReloads = reloads;
          _emit(Resource.success(cache.value));
          return;
        }

        // fetch new value from external source
        Resource<V> result;
        try {
          // Future.sync to handle a synchronous error of the callback as well
          final data = await Future.sync(() => _fetch!(_resourceKey));
          if (_isClosed) return;
          if (cacheVersion != _cacheVersion) {
            // Cache was cleared while fetching, so the fetched value can be
            // outdated (for example, it belongs to a logged out user).
            // Don't store it, fetch again.
            _shouldReload = true;
            return;
          }
          //store new value in the cache before emitting
          await _storage.put(_resourceKey, data);
          result = Resource.success(data);
        } catch (error, trace) {
          _logger?.trace(LoggerLevel.error,
              'Error loading resource by key [$_resourceKey]', error, trace);
          result = Resource.error(
            'Error loading resource by key [$_resourceKey]',
            error: error,
            stackTrace: trace,
            data: cacheVersion == _cacheVersion ? cache?.value : null,
          );
        }
        _completedReloads = reloads;
        _emit(result);
      });

  /// Zero [CacheEntry.storeTime] means that cache was invalidated,
  /// so it is stale regardless of [CacheDuration].
  bool _isCacheStale(CacheEntry<V> cache) =>
      cache.storeTime <= 0 ||
      _cacheDuration.isCacheStale(_resourceKey, cache, _timestampProvider);

  Future<void> _overrideStoreTime(int storeTime) =>
      _lock.synchronized(() async {
        final cache = await _storage.getOrNull(_resourceKey);
        if (cache != null) {
          await _storage.put(_resourceKey, cache.value, storeTime: storeTime);
        }
      });
}

/// Emitted resource with the count of forced reloads that were completed
/// at the moment of emission.
class _Emission<V> {
  const _Emission(this.resource, this.completedReloads);

  final Resource<V> resource;
  final int completedReloads;
}

/// Internal fast cache for last emitted value.
/// Can be disabled for security reason to not keep a value in memory
class _InternalCache<V> {
  _InternalCache({required this.enabled});

  final bool enabled;
  V? _cache;

  V? get value => _cache;

  set value(V? newValue) {
    if (enabled) {
      _cache = newValue;
    }
  }

  void clear() {
    _cache = null;
  }
}
