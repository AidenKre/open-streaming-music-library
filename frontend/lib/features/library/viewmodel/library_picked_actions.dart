import 'dart:async';

import 'package:frontend/features/downloads/downloads_viewmodel.dart';
import 'package:frontend/features/library/viewmodel/library_reading.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/effects_queue.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/models/list_query.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/playback/playback_requests.dart';
import 'package:frontend/services/browse/library_selection.dart';
import 'package:frontend/services/conversion/conversion_service.dart';
import 'package:frontend/services/library_action_runner.dart';
import 'package:frontend/services/library_actions.dart';
import 'package:riverpod/riverpod.dart';

typedef _Picks = ({
  Future<List<TrackUI>> Function() read,

  /// Whether they are still what is picked, and the page is there.
  bool Function() areCurrent,
});

/// The actions of the Library on what is picked. One that goes through ends
/// the picking, unless the user has changed the picks since it began.
class LibraryPickedActions {
  LibraryPickedActions(
    this._ref,
    this._runner, {
    required void Function() onEnd,
  }) : _onEnd = onEnd;

  final Ref Function() _ref;
  final LibraryActionRunner _runner;
  final void Function() _onEnd;

  LibrarySelection get _selection => _ref().read(librarySelectionProvider);

  _Picks _picks(LibraryFilter filter) {
    final selection = _selection;
    final revision = selection.revision;
    return (
      read: selection.trackReader(filter: filter),
      areCurrent: () => _ref().mounted && revision == selection.revision,
    );
  }

  void _endIfCurrent(_Picks picks) {
    if (picks.areCurrent()) _onEnd();
  }

  void start(PickedStart start, LibraryFilter filter) {
    if (_selection.isEmpty) return;
    final picks = _picks(filter);
    unawaited(
      _runner.run((actions) async {
        // Not only the downloaded ones: a track picked before the filter was
        // turned on counts too.
        final outcome = await actions.startPicked(start, picks.read);
        if (outcome is Accepted) _endIfCurrent(picks);
        return outcome;
      }),
    );
  }

  void deleteDownloads() {
    final picks = _picks(LibraryFilter.downloaded);
    unawaited(
      _runner.askToDeletePicked(
        picks.read,
        isWanted: picks.areCurrent,
        onDeleted: () => _endIfCurrent(picks),
      ),
    );
  }

  Future<void> download(LibraryFilter filter) async {
    final picks = _picks(filter);
    if (await _runner.downloadPicked(picks.read)) _endIfCurrent(picks);
  }

  void downloadInQuality(LibraryFilter filter) {
    final picks = _picks(filter);
    final quality = _ref().read(downloadQualityCommandsProvider);
    unawaited(
      _runner.runOrTell((_) async {
        final scope = TracksScope(await picks.read());
        if (scope.tracks.isEmpty || !picks.areCurrent()) return;
        final answer = await quality.askQuality(DownloadInQuality(scope));
        if (answer == QualityAnswer.done) _endIfCurrent(picks);
      }, failure: downloadFailedMessage(const TracksScope([]))),
    );
  }

  void convert(LibraryFilter filter) {
    final picks = _picks(filter);
    final effects = _ref().read(effectsCommandsProvider);
    unawaited(
      _runner.runOrTell((_) async {
        final scope = TracksScope(await picks.read());
        if (scope.tracks.isEmpty || !picks.areCurrent()) return;
        effects.open(OpenConvert(scope));
        _onEnd();
      }, failure: conversionNotStartedMessage),
    );
  }
}
