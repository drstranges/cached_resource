## 1.3.1
* Update README: current versions of storage packages (resource_storage_hive 2.0.0,
  resource_storage_secure 2.0.0), requirements and pre-release check
* Example uses resource_storage_hive 2.0.0 and resource_storage_secure 2.0.0

## 1.3.0
* Require Dart 3.8

## 1.2.1
* Fix `TypeError` (and endless loading) on second load of a resource created with default `cacheDuration`
* Fix `CacheDuration(days, hours, minutes, seconds)`: duration was 1000 times longer than requested
* Fix resource stuck in loading state after an error of storage or a synchronous error of `fetch`: now `Resource.error` is emitted
* Fix `StateError` in [remove] and [clearAll] called while fetch is in flight
* Fix result of in-flight fetch stored to cache after [clearAll]/[clearAllCache]/[remove]: now it is dropped (and fetched again if resource was not closed)
* [invalidate] now makes cache stale regardless of `CacheDuration` (previously ignored by `CacheDuration.neverStale` if resource was not listened)
* [invalidate] and `forceReload` now wait for the result of reload if another fetch was already in flight
* [invalidate] now propagates storage errors
* [PAGEABLE] `loadNextPage` for one key is not ignored anymore while next page for another key is loading
* [PAGEABLE] `PageableData`, `SizePageableData` and their factories can be extended now
* [PAGEABLE] Add `putValue` to [OffsetPageableResource] and `pageableDataFactory` to `inMemory` constructors
* Fix `hashCode` of [Resource], [PageableData], [SizePageableData] and [PageableResponse] to be consistent with `==`

## 1.2.0
* !!!BREAKING CHANGE!!! Refactor [SizePageableResource] and [OffsetPageableResource] to support metadata (total count, etc.)

## 1.1.7
* [PAGEABLE] Add cache-related methods to [SizePageableResource] and [OffsetPageableResource]

## 1.1.6
* Use reentrant lock to fix dead-lock in [clearAllCache]
* [PAGEABLE] Fix InconsistentPageDataException if try to load next page if all items already

## 1.1.5
* SizePageableResource: Fix loading next page

## 1.1.4
* SizePageableResource: Fix resolving the next page to load

## 1.1.3
* SizePageableResource: Breaking change: [PageableData] => [SizePageableData].
* Fixed issue with restoring meta in [PageableData].

## 1.1.2
* SizePageableResource: Add method [isLoadedAll] to check if all items are loaded and [canReuseCache] to check if cache can be reused after invalidate.

## 1.1.1
* Make [PageableData] public

## 1.1.0
* Add [SizePageableResource] for pageable resource loading by page and size
 
## 1.0.9
* Allow rxdart >=0.27.0 <0.29.0

## 1.0.8
* Add [Resource.combineWith] method
* Fix StateError('You cannot add items while items are being added from addStream') on invalidate request while resource is already invalidating

## 1.0.7
* Add [CacheDuration.of] resolver

## 1.0.6
* Improve cache invalidation

## 1.0.5
* Override == and hashCode for [OffsetPageableData]

## 1.0.4
* Add [OffsetPageableResource]

## 1.0.3
* Upgrade resource_storage version to 1.0.2

## 1.0.2
* Set lover Dart sdk requirements

## 1.0.1
* Improved performance of loading from cache.
* Simplified interface.

## 1.0.0
* Add initial implementation of cached_resource package