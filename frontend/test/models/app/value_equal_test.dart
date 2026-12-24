import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/app/value_equal.dart';

class _Value extends ValueEqual {
  const _Value(this.content);

  final Object? content;

  @override
  List<Object?> get fields => [content];
}

class _Other extends _Value {
  const _Other(super.content);
}

void main() {
  void expectEqual(Object? a, Object? b) {
    expect(_Value(a), _Value(b));
    expect(_Value(a).hashCode, _Value(b).hashCode);
  }

  test('lists and maps are compared by what they hold', () {
    expectEqual([1, 2], [1, 2]);
    expectEqual({'a': 1, 'b': 2}, {'b': 2, 'a': 1});
    expectEqual(
      {
        'a': [_Value(1)],
      },
      {
        'a': [_Value(1)],
      },
    );

    expect(_Value([1, 2]) == _Value([2, 1]), isFalse);
    expect(_Value({'a': null}) == _Value({'b': null}), isFalse);
    expect(_Value({'a': <int>[]}) == _Value({'a': null}), isFalse);
  });

  test('another type with the same fields is not equal', () {
    expect(_Value(1) == _Other(1), isFalse);
    expect(_Other(1) == _Value(1), isFalse);
  });
}
