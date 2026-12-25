import 'dart:async';
import 'dart:developer' as developer;

import 'package:frontend/models/duration_text.dart';
import 'package:frontend/models/known_total.dart';
import 'package:frontend/models/track_selection.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/repositories/browse_repository.dart';
import 'package:frontend/services/deletion/delete_jobs_manager.dart';
import 'package:frontend/services/deletion/delete_jobs_wiring.dart';
import 'package:riverpod/riverpod.dart';

/// The tracks picked on the page. It tells its listeners of every change,
/// though it stays the same object.
final trackPicksProvider = Provider.autoDispose<TrackPicks>((ref) {
  final picks = TrackPicks(
    ref.watch(browseRepositoryProvider),
    ref.watch(deleteJobsManagerProvider),
    onChanged: ref.notifyListeners,
  );
  ref
    ..onCancel(picks.pause)
    ..onResume(picks.resume)
    ..onDispose(picks.dispose);
  return picks;
});

/// The tracks picked to be deleted, and those tracks as the library has them.
///
/// A track that leaves the library is no longer picked, nor is one whose
/// deletion was handed over.
class TrackPicks {
  TrackPicks(
    this._library,
    this._deletions, {
    required void Function() onChanged,
  }) : _onChanged = onChanged {
    _knownJobs.addAll(_deletions.jobs.value.keys);
    _deletions.jobs.addListener(_onJobs);
  }

  final BrowseRepository _library;
  final DeleteJobsManager _deletions;
  final void Function() _onChanged;

  TrackSelection _selection = const TrackSelection.empty();

  /// Of every picked track at least, by its uuid.
  Map<String, TrackUI> _tracks = {};
  StreamSubscription<List<TrackUI>>? _following;
  bool _isPaused = false;

  /// The deletions seen so far, by their id.
  final _knownJobs = <String>{};

  TrackSelection get selection => _selection;

  Iterable<TrackUI> get _picked =>
      _selection.entries.map((entry) => _tracks[entry.uuid]!);

  /// Null while the length of any of them is not known.
  Duration? get length {
    final total = knownTotal(
      _picked.map((track) => durationOfSeconds(track.duration)?.inMilliseconds),
    );
    return total == null ? null : Duration(milliseconds: total);
  }

  /// The size of their files on the server; null while any is not known.
  int? get serverBytes => totalMasterSizeBytes(_picked);

  /// Picks [track] at the revision it has, or takes the pick back.
  void toggle(TrackUI track) {
    _tracks[track.uuidId] = track;
    _change(
      _selection.toggled(uuid: track.uuidId, baseRevision: track.revision),
    );
  }

  void clear() => _change(const TrackSelection.empty());

  /// Follows the library for the tracks of [selection] from now on. An answer
  /// for the ones before no longer comes.
  void _change(TrackSelection selection) {
    _selection = selection;
    unawaited(_following?.cancel());
    _following = selection.isEmpty
        ? null
        : _library
              .watchTracksByUuids([
                for (final entry in selection.entries) entry.uuid,
              ])
              .listen(_onTracks, onError: _onFailure);
    if (_isPaused) _following?.pause();
    _onChanged();
  }

  void _onTracks(List<TrackUI> tracks) {
    _tracks = {for (final track in tracks) track.uuidId: track};
    _selection = _without((uuid) => !_tracks.containsKey(uuid));
    _onChanged();
  }

  /// What was known stays. The next change of the library is read again.
  void _onFailure(Object error, StackTrace stack) {
    // Only the type: an error's text can carry paths or SQL.
    developer.log('${error.runtimeType}', name: 'TrackPicks');
  }

  void _onJobs() {
    final handedOver = {
      for (final job in _deletions.jobs.value.values)
        // One that already has an answer was not handed over just now.
        if (_knownJobs.add(job.operationUuid) && job.phase.awaitsAnswer)
          for (final target in job.targets) target.uuidId,
    };
    if (handedOver.any(_selection.contains)) {
      _change(_without(handedOver.contains));
    }
  }

  TrackSelection _without(bool Function(String uuid) isGone) => _selection
      .entries
      .map((entry) => entry.uuid)
      .where(isGone)
      .fold(_selection, (rest, uuid) => rest.without(uuid));

  /// Follows the library no more until [resume].
  void pause() {
    if (_isPaused) return;
    _isPaused = true;
    _following?.pause();
  }

  void resume() {
    if (!_isPaused) return;
    _isPaused = false;
    _following?.resume();
  }

  void dispose() {
    _deletions.jobs.removeListener(_onJobs);
    unawaited(_following?.cancel());
  }
}
