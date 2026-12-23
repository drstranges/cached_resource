import 'package:collection/collection.dart';

/// Represents pageable data with items and optional meta information.
/// Meta information can be used to store additional data like total count, etc.
class PageableResponse<V> {
  PageableResponse(this.items, {this.meta});

  final List<V> items;
  final Map<String, dynamic>? meta;

  @override
  String toString() {
    return 'PageableResponse{items: $items, meta: $meta}';
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is PageableResponse &&
          runtimeType == other.runtimeType &&
          DeepCollectionEquality().equals(items, other.items) &&
          DeepCollectionEquality().equals(meta, other.meta);

  @override
  int get hashCode => Object.hash(
        const DeepCollectionEquality().hash(items),
        const DeepCollectionEquality().hash(meta),
      );
}
