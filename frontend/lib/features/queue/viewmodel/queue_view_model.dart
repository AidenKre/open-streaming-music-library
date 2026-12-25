import 'dart:ui' show Rect;

import 'package:frontend/features/queue/viewmodel/queue_commands.dart';
import 'package:frontend/features/queue/viewmodel/queue_state.dart';
import 'package:frontend/models/app/view_model.dart';
import 'package:riverpod/riverpod.dart';

/// The queue in one of its places. In the tab and the docked panel it lives as
/// long as the session, in the full player as long as that page is open.
class QueueViewModel extends ViewModel<QueueState> implements QueueCommands {
  QueueViewModel(this.placement);

  final QueuePlacement placement;

  @override
  QueueState build() => throw UnimplementedError();

  @override
  void reportTop(int entryId, double offset, {required int lastEntryId}) =>
      throw UnimplementedError();

  @override
  void loadBefore() => throw UnimplementedError();

  @override
  void loadAfter() => throw UnimplementedError();

  @override
  void retry() => throw UnimplementedError();

  @override
  void tapRow(int entryId) => throw UnimplementedError();

  @override
  void removeRow(int entryId) => throw UnimplementedError();

  @override
  void longPressRow(int entryId, Rect anchor) => throw UnimplementedError();

  @override
  void rightClickRow(int entryId, Rect anchor) => throw UnimplementedError();

  @override
  void pressClear() => throw UnimplementedError();

  @override
  void toggleDocked() => throw UnimplementedError();
}

final queueStateProvider = NotifierProvider.autoDispose
    .family<QueueViewModel, QueueState, QueuePlacement>(QueueViewModel.new);

final queueCommandsProvider = Provider.autoDispose
    .family<QueueCommands, QueuePlacement>(
      (ref, placement) => ref.watch(queueStateProvider(placement).notifier),
    );
