import 'dart:ui' show Rect;

import 'package:frontend/features/stats/viewmodel/stats_commands.dart';
import 'package:frontend/features/stats/viewmodel/stats_state.dart';
import 'package:frontend/models/app/view_model.dart';
import 'package:frontend/models/item_kind.dart';
import 'package:frontend/models/stats_period.dart';
import 'package:riverpod/riverpod.dart';

/// The statistics page. It lives as long as the page is open on some tab.
class StatsViewModel extends ViewModel<StatsState> implements StatsCommands {
  @override
  StatsState build() => throw UnimplementedError();

  @override
  void setFrame(StatsFrame frame) => throw UnimplementedError();

  @override
  void pressPrevious() => throw UnimplementedError();

  @override
  void pressNext() => throw UnimplementedError();

  @override
  void pressCurrentPeriod() => throw UnimplementedError();

  @override
  void pressPeriod() => throw UnimplementedError();

  @override
  void closePicker() => throw UnimplementedError();

  @override
  void pressPickerPrevious() => throw UnimplementedError();

  @override
  void pressPickerNext() => throw UnimplementedError();

  @override
  void pickPeriod(DateTime date) => throw UnimplementedError();

  @override
  void tapRow(ItemKind kind, String id) => throw UnimplementedError();

  @override
  void longPressRow(ItemKind kind, String id, Rect anchor) =>
      throw UnimplementedError();

  @override
  void rightClickRow(ItemKind kind, String id, Rect anchor) =>
      throw UnimplementedError();

  @override
  void pressSeeAll(ItemKind kind) => throw UnimplementedError();

  @override
  void pressRefresh() => throw UnimplementedError();

  @override
  void retry() => throw UnimplementedError();
}

final statsStateProvider =
    NotifierProvider.autoDispose<StatsViewModel, StatsState>(
      StatsViewModel.new,
    );

final statsCommandsProvider = Provider.autoDispose<StatsCommands>(
  (ref) => ref.watch(statsStateProvider.notifier),
);
