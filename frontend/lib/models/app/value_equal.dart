import 'package:collection/collection.dart';
import 'package:flutter/foundation.dart';

/// Equal to another object of the same type whose [fields] are equal. Lists,
/// sets and maps in [fields] are compared by what they hold.
@immutable
abstract class ValueEqual {
  const ValueEqual();

  static const _content = DeepCollectionEquality();

  /// Every field of the class. Of a field that counts only in part, those
  /// parts, such as `track.uuidId`.
  @protected
  List<Object?> get fields;

  @override
  bool operator ==(Object other) =>
      other is ValueEqual &&
      other.runtimeType == runtimeType &&
      _content.equals(other.fields, fields);

  @override
  int get hashCode => Object.hash(runtimeType, _content.hash(fields));
}

/// A list, set or map that is compared by what it holds, for a `select`.
final class ByContent<T> extends ValueEqual {
  const ByContent(this.value);

  final T value;

  @override
  List<Object?> get fields => [value];
}
