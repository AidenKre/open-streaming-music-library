import 'dart:ui' show Rect;

import 'package:frontend/features/queue/queue_viewmodel.dart';

/// Records every command a view of the queue sends, for widget tests that
/// override `queueCommandsProvider`.
class FakeQueueCommands implements QueueCommands {
  /// All but the reports, oldest first.
  final calls = <String>[];

  /// What was told to be on screen, oldest first.
  final reports = <({int entryId, double offset, int lastEntryId})>[];

  /// Is called with the entry of each x.
  void Function(int entryId)? onRemove;

  @override
  void reportTop(int entryId, double offset, {required int lastEntryId}) =>
      reports.add((entryId: entryId, offset: offset, lastEntryId: lastEntryId));

  @override
  void loadBefore() => calls.add('load before');

  @override
  void loadAfter() => calls.add('load after');

  @override
  void retry() => calls.add('retry');

  @override
  void tapRow(int entryId) => calls.add('tap $entryId');

  @override
  void removeRow(int entryId) {
    calls.add('remove $entryId');
    onRemove?.call(entryId);
  }

  @override
  void longPressRow(int entryId, Rect anchor) =>
      calls.add('long press $entryId $anchor');

  @override
  void rightClickRow(int entryId, Rect anchor) =>
      calls.add('right click $entryId $anchor');

  @override
  void pressClear() => calls.add('clear');

  @override
  void toggleDocked() => calls.add('toggle docked');
}
