import 'dart:async';
import 'dart:ui' show Rect;

import 'package:frontend/features/queue/viewmodel/build_queue_state.dart';
import 'package:frontend/features/queue/viewmodel/queue_commands.dart';
import 'package:frontend/features/queue/viewmodel/queue_docked_view_model.dart';
import 'package:frontend/features/queue/viewmodel/queue_edits.dart';
import 'package:frontend/features/queue/viewmodel/queue_reading.dart';
import 'package:frontend/features/queue/viewmodel/queue_rows_window.dart';
import 'package:frontend/features/queue/viewmodel/queue_state.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/destination_payloads.dart';
import 'package:frontend/models/app/effects_queue.dart';
import 'package:frontend/models/app/keep_while_open.dart';
import 'package:frontend/models/app/view_model.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/playback/audio_providers.dart';
import 'package:riverpod/riverpod.dart';

/// The queue in one of its places. In the tab and the docked panel it lives as
/// long as the session, in the full player as long as that page is open.
class QueueViewModel extends ViewModel<QueueState> implements QueueCommands {
  QueueViewModel(this.placement);

  final QueuePlacement placement;

  late final _edits = QueueEdits(ref);
  late QueueRowsWindow _window;
  bool _isReporting = false;

  @override
  QueueState build() {
    switch (placement) {
      case QueuePlacement.tab || QueuePlacement.docked:
        keepForSession(ref);
      case QueuePlacement.player:
        keepWhileOpen(ref, const OpenPlayer());
    }
    _window = ref.watch(queueRowsWindowProvider(placement));
    return buildQueueState(_window, ref.watch(queueReadingProvider(placement)));
  }

  // The view that reports where it stands knows it. The state has it all the
  // same, for the next view.
  @override
  bool updateShouldNotify(QueueState previous, QueueState next) => _isReporting
      ? previous.scrolledToCurrent != next.scrolledToCurrent
      : super.updateShouldNotify(previous, next);

  @override
  void reportTop(int entryId, double offset, {required int lastEntryId}) {
    _window.reportTop(entryId, offset, lastEntryId: lastEntryId);
    // Read first: a change that has already come is told by this read.
    final current = state;
    _isReporting = true;
    state = current.standingAt(
      _window.place,
      scrolledToCurrent: _window.showsCurrent,
    );
    _isReporting = false;
  }

  @override
  void loadBefore() => _window.loadBefore();

  @override
  void loadAfter() => _window.loadAfter();

  @override
  void retry() => _window.retry();

  @override
  void tapRow(int entryId) => unawaited(_edits.play(entryId));

  @override
  void removeRow(int entryId) {
    if (entryId == ref.read(queueCurrentItemIdProvider)) return;
    unawaited(_edits.remove(entryId));
  }

  @override
  void longPressRow(int entryId, Rect anchor) => _openMenu(entryId, anchor);

  @override
  void rightClickRow(int entryId, Rect anchor) => _openMenu(entryId, anchor);

  void _openMenu(int entryId, Rect anchor) {
    for (final entry in _window.entries) {
      if (entry.itemId != entryId) continue;
      final subject = QueueEntrySubject(
        entryId: entryId,
        scope: TrackScope(entry.track),
      );
      ref.read(effectsCommandsProvider).open(OpenItemMenu(subject, anchor));
    }
  }

  @override
  void pressClear() {
    if (state.canClear) unawaited(_edits.clear());
  }

  @override
  void toggleDocked() => ref.read(queueDockCommandsProvider).toggleDocked();
}

final queueStateProvider = NotifierProvider.autoDispose
    .family<QueueViewModel, QueueState, QueuePlacement>(QueueViewModel.new);

final queueCommandsProvider = Provider.autoDispose
    .family<QueueCommands, QueuePlacement>(
      (ref, placement) => ref.watch(queueStateProvider(placement).notifier),
    );
