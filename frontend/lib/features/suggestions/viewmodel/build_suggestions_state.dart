import 'package:frontend/features/suggestions/viewmodel/suggestions_reading.dart';
import 'package:frontend/features/suggestions/viewmodel/suggestions_state.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/services/browse/library_rows.dart';

/// The state of the rails from what the model says ([reading]). [isBusy] is
/// whether anything is being started.
SuggestionsState buildSuggestionsState(
  SuggestionsReading reading, {
  required bool isBusy,
}) => SuggestionsState(
  rails: [
    for (final rail in reading.rails)
      if (_statusOf(rail) case final status?)
        ShownSuggestionRail(
          rail: rail.rail,
          status: status,
          rows: [
            for (final (:track, :marks, :playOffReason)
                in rail.tracks ?? const <SuggestedTrack>[])
              SuggestedTrackRow(
                libraryTrackRowOf(track, marks),
                playOffReason: playOffReason,
              ),
          ],
          pickRound: rail.pickRound,
          updateStatus: rail.hasFailed && status is ReadyStatus
              ? const ErrorStatus(
                  message: suggestionsUpdateFailedMessage,
                  canRetry: true,
                )
              : const ReadyStatus(),
        ),
  ],
  alwaysShowsRowMenu: reading.alwaysShowsRowMenu,
  isBusy: isBusy,
);

/// Null for a rail with nothing to suggest.
LoadStatus? _statusOf(SuggestionRailReading rail) {
  final tracks = rail.tracks;
  if (tracks != null && tracks.isNotEmpty) return const ReadyStatus();
  if (rail.hasFailed) {
    return const ErrorStatus(
      message: suggestionsLoadFailedMessage,
      canRetry: true,
    );
  }
  if (tracks == null) return const LoadingStatus();
  return rail.isEmptiedByFilter
      ? const EmptyStatus(message: noDownloadedSuggestionsMessage)
      : null;
}
