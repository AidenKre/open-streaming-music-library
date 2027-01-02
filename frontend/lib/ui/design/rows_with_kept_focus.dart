import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import 'told_when_built.dart';

/// So many rows before the last one more are asked for.
const _rowsAhead = 10;

/// The [rows] below each other, as a sliver that builds those in view. A row
/// keeps the keyboard focus when one above it comes or goes, by its key
/// ([keyOf]), which no other row has.
///
/// [onNearEnd] is called each time the row some places before the last one is
/// built. Null while no more rows may follow; one that is given while that row
/// is there is called then.
Widget rowsWithKeptFocus<R extends Object>(
  List<R> rows, {
  required Key Function(R row) keyOf,
  required Widget Function(R row) rowOf,
  VoidCallback? onNearEnd,
}) {
  late final places = {
    for (final (index, row) in rows.indexed) keyOf(row): index,
  };
  final asking = math.max(0, rows.length - _rowsAhead);
  return SliverList.builder(
    itemCount: rows.length,
    findChildIndexCallback: (key) => places[key],
    itemBuilder: (_, index) => KeyedSubtree(
      key: keyOf(rows[index]),
      child: ToldWhenBuilt(
        onBuilt: index == asking ? onNearEnd : null,
        child: rowOf(rows[index]),
      ),
    ),
  );
}
