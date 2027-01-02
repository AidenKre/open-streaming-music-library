import 'dart:ui' show Rect;

import 'package:frontend/features/stats/stats_viewmodel.dart';
import 'package:frontend/models/stats_period.dart';

/// Records every command a view of a ranking sends, for widget tests that
/// override `rankingCommandsProvider`.
class FakeRankingCommands implements RankingCommands {
  final calls = <String>[];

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
  Future<void> pressRefresh() async => calls.add('refresh');

  @override
  void pressSettings() => calls.add('settings');

  @override
  void pressPlay() => calls.add('play');

  @override
  void pressShuffle() => calls.add('shuffle');

  @override
  void loadMore() => calls.add('more');

  @override
  void retry() => calls.add('retry');

  @override
  void tapRow(String id) => calls.add('tap $id');

  @override
  void pressRowPlay(String id) => calls.add('play row $id');

  @override
  void longPressRow(String id, Rect anchor) => calls.add('long press $id');

  @override
  void rightClickRow(String id, Rect anchor) => calls.add('right click $id');
}
