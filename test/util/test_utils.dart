import 'dart:async';

import 'package:cached_resource/cached_resource.dart';

const testTimeout = Duration(seconds: 2);

/// Lets all pending microtasks and timers run.
Future<void> pump() => Future<void>.delayed(const Duration(milliseconds: 20));

/// Short description of resource, like `loading(null)` or `success(1)`.
String describe(Resource<Object?> resource) =>
    '${resource.state.name}(${resource.data})';

/// Collects all events of the [stream].
class Recorder<T> {
  Recorder(Stream<Resource<T>> stream) {
    _subscription = stream.listen(events.add, onDone: () => isDone = true);
  }

  late final StreamSubscription<Resource<T>> _subscription;
  final events = <Resource<T>>[];
  bool isDone = false;

  List<String> get log => events.map(describe).toList();

  List<T?> get successes =>
      events.where((r) => r.isSuccess).map((r) => r.data).toList();

  Future<void> cancel() => _subscription.cancel();
}

/// Storage that keeps values as JSON strings in the [box],
/// the same way as persistent storages do.
/// Use the same [box] for a few storages to emulate restart of an app.
class JsonMemoryStorage<K, V> implements ResourceStorage<K, V> {
  JsonMemoryStorage(this.box, {required StorageDecoder<V> decode})
      : _adapter = JsonStorageAdapter<V>(
          decode: decode,
          executor: syncStorageExecutor,
        );

  final Map<String, (String json, int storeTime)> box;
  final JsonStorageAdapter<V> _adapter;

  @override
  Future<CacheEntry<V>?> getOrNull(K key) async {
    final entry = box['$key'];
    if (entry == null) return null;
    final value = await _adapter.decodeFromJson(entry.$1);
    return CacheEntry(value, storeTime: entry.$2);
  }

  @override
  Future<void> put(K key, V data, {int? storeTime}) async {
    final json = await _adapter.encodeToJson(data);
    box['$key'] = (json, storeTime ?? const TimestampProvider().getTimestamp());
  }

  @override
  Future<void> remove(K key) async => box.remove('$key');

  @override
  Future<void> clear() async => box.clear();
}

/// Provider of [JsonMemoryStorage]. Storages with the same name share data.
class FakeStorageProvider implements ResourceStorageProvider {
  final boxes = <String, Map<String, (String, int)>>{};

  /// Names of all requested storages.
  final requested = <String>[];

  @override
  ResourceStorage<K, V> createStorage<K, V>({
    required String storageName,
    StorageDecoder<V>? decode,
    StorageExecutor? executor,
    TimestampProvider? timestampProvider,
    ResourceLogger? logger,
  }) {
    requested.add(storageName);
    return JsonMemoryStorage<K, V>(
      boxes.putIfAbsent(storageName, () => {}),
      decode: ArgumentError.checkNotNull(decode, 'decode'),
    );
  }
}

/// Simple model with JSON serialization.
class User {
  const User(this.id, this.name);

  factory User.fromJson(dynamic json) =>
      User(json['id'] as int, json['name'] as String);

  final int id;
  final String name;

  Map<String, dynamic> toJson() => {'id': id, 'name': name};

  @override
  bool operator ==(Object other) =>
      other is User && other.id == id && other.name == name;

  @override
  int get hashCode => Object.hash(id, name);

  @override
  String toString() => 'User($id, $name)';
}
