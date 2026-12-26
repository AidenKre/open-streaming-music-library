import 'package:frontend/features/duplicates/viewmodel/copy_actions_commands.dart';
import 'package:frontend/features/duplicates/viewmodel/copy_actions_reading.dart';
import 'package:frontend/features/duplicates/viewmodel/copy_actions_state.dart';
import 'package:frontend/features/duplicates/viewmodel/duplicates_reading.dart';
import 'package:frontend/features/duplicates/viewmodel/duplicates_view_model.dart';
import 'package:frontend/features/player/player_viewmodel.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/destination_payloads.dart';
import 'package:frontend/models/app/effects_queue.dart';
import 'package:frontend/models/app/view_model.dart';
import 'package:frontend/models/audio_preview.dart';
import 'package:frontend/models/dto/library_tools_dtos.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/models/track_selection.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/services/duplicates/duplicates_delete_rules.dart';
import 'package:frontend/services/duplicates/duplicates_review.dart';
import 'package:riverpod/riverpod.dart';

/// What can be done with one copy of the pair on screen. It lives while the
/// page is drawn.
class CopyActionsViewModel extends ViewModel<CopyActionsState>
    implements CopyActionsCommands {
  PreviewCommands get _preview => ref.read(previewCommandsProvider);

  /// The pair on screen as the server listed it last; null without one.
  DuplicatePairDto? get _pair =>
      ref.read(duplicatesStateProvider.notifier).shownPair;

  /// Listens and never watches: a new build would not know which pair was on
  /// screen before. Nothing else of the page listens to the preview, so leaving
  /// the page ends it.
  @override
  CopyActionsState build() {
    ref
      ..listen(copyActionsReadingProvider, (before, now) {
        final idBefore = before?.pairId;
        if (idBefore != null && idBefore != now.pairId) _preview.close();
        state = _currentState();
      })
      ..listen(previewStateProvider, (_, _) => state = _currentState());
    return _currentState();
  }

  CopyActionsState _currentState() {
    final reading = ref.read(copyActionsReadingProvider);
    final pair = _pair;
    return CopyActionsState(
      copies: {
        for (final MapEntry(key: id, value: track) in reading.tracks.entries)
          id: _actionsOf(id, track, canStream: reading.canStream),
      },
      offersDelete: reading.offersDelete,
      canDelete: pair != null && _canDelete(pair, reading),
      deleteStatus: pair == null
          ? null
          : duplicateDeleteStatus(pair, reading.jobs.values),
    );
  }

  CopyActions _actionsOf(String id, TrackUI? track, {required bool canStream}) {
    final current = ref.read(previewStateProvider);
    final preview = current.source == LibraryTrackPreview(id)
        ? current
        : const PreviewState();
    return CopyActions(
      track: track,
      preview: preview,
      // One that plays can be paused, also once the server is gone.
      canPreview: canStream || previewIsActive(preview.status),
    );
  }

  bool _canDelete(DuplicatePairDto pair, CopyActionsReading reading) =>
      reading.offersDelete &&
      !duplicateDeleteBlocked(
        pair,
        jobs: reading.jobs,
        submitted: const [],
        unfinishedKnown: reading.areDeletionsKnown,
      );

  @override
  void pressPreview(String id) {
    final copy = state.copies[id];
    if (copy == null || !copy.canPreview) return;
    togglePreview(_preview, copy.preview, LibraryTrackPreview(id));
  }

  @override
  void seekPreview(String id, Duration position) {
    if (state.copies[id]?.preview.source != null) _preview.seek(position);
  }

  @override
  void pressEditTags(String id) {
    if (state.copies[id]?.track case final track?) {
      ref.read(effectsCommandsProvider).open(OpenGetInfo(TrackScope(track)));
    }
  }

  @override
  void pressDelete(String id) {
    // Read anew: a deletion may have been handed over since the last state.
    final reading = ref.read(copyActionsReadingProvider);
    final pair = _pair;
    if (pair == null || !_canDelete(pair, reading)) return;
    final DuplicatePairDto(:trackA, :trackB) = pair;
    if (id == pair.uuidA) _reviewDeletion(trackA, mustRemain: trackB);
    if (id == pair.uuidB) _reviewDeletion(trackB, mustRemain: trackA);
  }

  void _reviewDeletion(
    DuplicatePairTrackDto copy, {
    required DuplicatePairTrackDto mustRemain,
  }) {
    SelectedTrack asListed(DuplicatePairTrackDto track) =>
        SelectedTrack(uuid: track.uuidId, baseRevision: track.revision);
    final times = ref.read(duplicatesReadingProvider).times;
    final request = DeletionRequest(
      [asListed(copy)],
      details: {copy.uuidId: copyIdentityLines(copy, times: times)},
      mustRemain: asListed(mustRemain),
    );
    ref.read(effectsCommandsProvider).open(OpenDeletionReview(request));
  }
}

final copyActionsStateProvider =
    NotifierProvider.autoDispose<CopyActionsViewModel, CopyActionsState>(
      CopyActionsViewModel.new,
    );

final copyActionsCommandsProvider = Provider.autoDispose<CopyActionsCommands>(
  (ref) => ref.watch(copyActionsStateProvider.notifier),
);
