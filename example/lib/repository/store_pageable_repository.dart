// Copyright 2024 The Cached Resource Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:cached_resource/cached_resource.dart';
import 'package:example/api/product_api.dart';

// Pageable repository
class StorePageableRepository
    extends
        //
        OffsetPageableResource<String, ProductStore> {
  StorePageableRepository(ProductApi api)
    : super.persistent(
        'stores',
        loadPage: _offsetLimitLoader(api),
        cacheDuration: const CacheDuration(minutes: 15),
        decode: ProductStore.fromJson,
        pageSize: 15,
      );
  //or
  //     SizePageableResource<String, ProductStore> {
  //   StorePageableRepository(ProductApi api)
  //       : super.persistent(
  //           'stores',
  //           loadPage: _pageSizeLoader(api),
  //           cacheDuration: const CacheDuration(minutes: 15),
  //           decode: ProductStore.fromJson,
  //           pageSize: 15,
  //           duplicatesDetectionEnabled: true,
  //         );
  //or
  //     SizePageableResource<String, ProductStore> {
  //   StorePageableRepository(ProductApi api)
  //       : super.inMemory(
  //           'stores',
  //           loadPage: _pageSizableLoader(api),
  //           cacheDuration: const CacheDuration(minutes: 15),
  //           pageSize: 15,
  //         );
  //or
  //     OffsetPageableResource<String, ProductStore> {
  //   StorePageableRepository(ProductApi api)
  //       : super.inMemory(
  //           'stores',
  //           loadPage: _offsetLimitLoader(api),
  //           cacheDuration: const CacheDuration(minutes: 15),
  //           pageSize: 15,
  //         );
}

typedef _PageSizeLoader =
    Future<PageableResponse<ProductStore>> Function(
      String key,
      int page,
      int size,
    );

typedef _OffsetLimitLoader =
    Future<PageableResponse<ProductStore>> Function(
      String key,
      int offset,
      int limit,
    );

// ignore: unused_element
_PageSizeLoader _pageSizableLoader(ProductApi api) => (key, page, size) async {
  var response = await api.getProductStoresPageSizable(key, page, size);
  return PageableResponse(
    response.items,
    meta: _Meta(response.totalCount).toMap(),
  );
};

// ignore: unused_element
_OffsetLimitLoader _offsetLimitLoader(ProductApi api) =>
    (key, offset, limit) async {
      var response = await api.getProductStoresPageable(key, offset, limit);
      return PageableResponse(
        response.items,
        meta: _Meta(response.totalCount).toMap(),
      );
    };

class _Meta {
  _Meta(this.totalCount);

  final int totalCount;

  Map<String, dynamic> toMap() => {'totalCount': totalCount};

  static _Meta fromMap(Map<String, dynamic> json) {
    return _Meta(json['totalCount'] as int);
  }
}

extension PageableDataProductStoreExtension on PageableData<ProductStore> {
  int get totalCount => meta == null ? 0 : _Meta.fromMap(meta!).totalCount;
}

extension SizePageableDataProductStoreExtension
    on SizePageableData<ProductStore> {
  int get totalCount => meta == null ? 0 : _Meta.fromMap(meta!).totalCount;
}
