import 'package:cached_resource/cached_resource.dart';
import 'package:test/test.dart';

void main() {
  group('Resource states', () {
    test('loading', () {
      final resource = Resource<int>.loading(1);
      expect(resource.state, ResourceState.loading);
      expect(resource.isLoading, isTrue);
      expect(resource.isNotLoading, isFalse);
      expect(resource.isSuccess, isFalse);
      expect(resource.isError, isFalse);
      expect(resource.isNotError, isTrue);
      expect(resource.hasData, isTrue);
      expect(Resource<int>.loading().hasData, isFalse);
    });

    test('success', () {
      final resource = Resource<int>.success(1);
      expect(resource.state, ResourceState.success);
      expect(resource.isSuccess, isTrue);
      expect(resource.isNotLoading, isTrue);
      expect(resource.isNotError, isTrue);
      expect(resource.data, 1);
      expect(Resource<int>.success(null).hasData, isFalse);
    });

    test('error', () {
      final error = StateError('error');
      final trace = StackTrace.current;
      final resource = Resource<int>.error(
        'message',
        error: error,
        stackTrace: trace,
        data: 1,
      );
      expect(resource.state, ResourceState.error);
      expect(resource.isError, isTrue);
      expect(resource.isNotError, isFalse);
      expect(resource.isNotLoading, isTrue);
      expect(resource.isSuccess, isFalse);
      expect(resource.errorMessage, 'message');
      expect(resource.error, same(error));
      expect(resource.stackTrace, same(trace));
      expect(resource.data, 1);
    });
  });

  group('Resource.map', () {
    test('transforms data and preserves state', () {
      expect(
        Resource<int>.success(1).map((v) => '$v'),
        Resource<String>.success('1'),
      );
      expect(
        Resource<int>.loading(1).map((v) => '$v'),
        Resource<String>.loading('1'),
      );
    });

    test('preserves error', () {
      final error = StateError('error');
      final mapped = Resource<int>.error(
        'message',
        error: error,
        data: 1,
      ).map((v) => v! + 1);
      expect(mapped.isError, isTrue);
      expect(mapped.errorMessage, 'message');
      expect(mapped.error, same(error));
      expect(mapped.data, 2);
    });
  });

  group('Resource.combineWith', () {
    String? join(int? a, String? b) => '$a$b';

    test('success if both are success', () {
      final combined = Resource<int>.success(
        1,
      ).combineWith(Resource.success('a'), join);
      expect(combined, Resource<String>.success('1a'));
    });

    test('loading if at least one is loading', () {
      final loading = Resource<String>.loading('a');
      expect(
        Resource<int>.success(1).combineWith(loading, join).isLoading,
        isTrue,
      );
      expect(
        Resource<int>.error('message').combineWith(loading, join).isLoading,
        isTrue,
      );
    });

    test('error preserves error of the failed resource', () {
      final error = StateError('error');
      final failed = Resource<String>.error('message', error: error, data: 'a');

      final first = Resource<int>.success(1).combineWith(failed, join);
      expect(first.isError, isTrue);
      expect(first.error, same(error));
      expect(first.data, '1a');

      final second = failed.combineWith<String, int>(
        Resource.success(1),
        (a, b) => '$a$b',
      );
      expect(second.isError, isTrue);
      expect(second.errorMessage, 'message');
      expect(second.data, 'a1');
    });

    test('combiner function can be used with streams', () {
      final combiner = Resource.combiner<String, int, String>(join);
      expect(combiner(Resource.success(1), Resource.success('a')).data, '1a');
    });
  });

  group('Resource equality', () {
    test('equal resources have the same hash code', () {
      final a = Resource.success([1, 2]);
      final b = Resource.success([1, 2]);
      expect(a, b);
      expect(a.hashCode, b.hashCode);
      expect({a, b}, hasLength(1));

      final c = Resource.success({
        'k': [1, 2],
      });
      final d = Resource.success({
        'k': [1, 2],
      });
      expect(c, d);
      expect(c.hashCode, d.hashCode);
    });

    test('resources with different data, state or error are not equal', () {
      expect(Resource.success([1, 2]), isNot(Resource.success([1, 3])));
      expect(Resource<int>.success(1), isNot(Resource<int>.loading(1)));
      expect(
        Resource<int>.error('a', data: 1),
        isNot(Resource<int>.error('b', data: 1)),
      );
      expect(Resource<int>.success(1), isNot(Resource<int>.success(null)));
    });

    test('distinct stream skips only not changed values', () async {
      final events = await Stream.fromIterable([
        Resource.loading([1]),
        Resource.success([1]),
        Resource.success([1]),
        Resource.success([1, 2]),
        Resource.success([1, 2]),
        Resource.success([1]),
      ]).distinct().toList();
      expect(events, [
        Resource.loading([1]),
        Resource.success([1]),
        Resource.success([1, 2]),
        Resource.success([1]),
      ]);
    });
  });
}
