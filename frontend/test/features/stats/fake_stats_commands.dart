import 'dart:ui' show Rect;

import 'package:frontend/features/stats/stats_viewmodel.dart';
import 'package:frontend/models/item_kind.dart';
import 'package:frontend/models/stats_period.dart';

/// Records every command a view of the statistics sends, for widget tests that
/// override `statsCommandsProvider`.
class FakeStatsCommands implements StatsCommands {
  final calls = <String>[];

  /// The place given with each command that opens a menu, in order.
  final anchors = <Rect>[];

  void _menu(String call, Rect anchor) {
    anchors.add(anchor);
    calls.add(call);
  }

  @override
  void setFrame(StatsFrame frame) => calls.add('frame ${frame.name}');

  @override
  void pressPrevious() => calls.add('previous');

  @override
  void pressNext() => calls.add('next');

  @override
  void pressCurrentPeriod() => calls.add('current');

  @override
  void pressPeriod() => calls.add('period');

  @override
  void closePicker() => calls.add('close picker');

  @override
  void pressPickerPrevious() => calls.add('picker previous');

  @override
  void pressPickerNext() => calls.add('picker next');

  @override
  void pickPeriod(DateTime date) => calls.add('pick $date');

  @override
  void tapRow(ItemKind kind, String id) => calls.add('tap ${kind.name} $id');

  @override
  void longPressRow(ItemKind kind, String id, Rect anchor) =>
      _menu('long press ${kind.name} $id', anchor);

  @override
  void rightClickRow(ItemKind kind, String id, Rect anchor) =>
      _menu('right click ${kind.name} $id', anchor);

  @override
  void pressSeeAll(ItemKind kind) => calls.add('see all ${kind.name}');

  @override
  Future<void> pressRefresh() async => calls.add('refresh');

  @override
  void pressSettings() => calls.add('settings');

  @override
  void retry() => calls.add('retry');
}
