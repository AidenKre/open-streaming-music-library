import 'package:flutter/widgets.dart';

/// The [rows] below each other, as a sliver that builds those in view. A row
/// keeps the keyboard focus when one above it comes or goes, by its key
/// ([keyOf]), which no other row has.
Widget rowsWithKeptFocus<R extends Object>(
  List<R> rows, {
  required Key Function(R row) keyOf,
  required Widget Function(R row) rowOf,
}) {
  late final places = {
    for (final (index, row) in rows.indexed) keyOf(row): index,
  };
  return SliverList.builder(
    itemCount: rows.length,
    findChildIndexCallback: (key) => places[key],
    itemBuilder: (_, index) =>
        KeyedSubtree(key: keyOf(rows[index]), child: rowOf(rows[index])),
  );
}
