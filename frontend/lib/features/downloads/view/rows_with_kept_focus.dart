import 'package:flutter/widgets.dart';
import 'package:frontend/features/downloads/downloads_viewmodel.dart';

/// The [rows] below each other, as a sliver that builds those in view. A row
/// keeps the keyboard focus when one above it comes or goes.
Widget rowsWithKeptFocus<R extends TrackDownloadRow>(
  List<R> rows,
  Widget Function(R row) rowOf,
) => SliverList.builder(
  itemCount: rows.length,
  findChildIndexCallback: (key) {
    final index = rows.indexWhere((row) => ValueKey(row.id) == key);
    return index < 0 ? null : index;
  },
  itemBuilder: (_, index) =>
      KeyedSubtree(key: ValueKey(rows[index].id), child: rowOf(rows[index])),
);
