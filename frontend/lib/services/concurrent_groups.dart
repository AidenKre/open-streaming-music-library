import 'package:collection/collection.dart';

/// The answers of [ask] for [items], in their order. A group of items is asked
/// at a time, so that many file checks neither wait for each other one by one
/// nor all start at once.
Future<List<R>> askInGroups<T, R>(
  List<T> items,
  Future<R> Function(T item) ask,
) async => [
  for (final group in items.slices(32)) ...await Future.wait(group.map(ask)),
];
