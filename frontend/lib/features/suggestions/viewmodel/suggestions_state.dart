import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/app/value_equal.dart';
import 'package:frontend/models/suggestions.dart' show SuggestionRail;
import 'package:frontend/models/ui/library_row.dart';

/// Shown in place of a rail that could not be read.
const suggestionsLoadFailedMessage = "Couldn't load suggestions.";

/// Shown beside the rows of a rail that could not be read again.
const suggestionsUpdateFailedMessage = "Couldn't update suggestions.";

/// Shown when the Downloaded filter hides all that a rail has to suggest.
const noDownloadedSuggestionsMessage = 'No downloaded suggestions';

final class SuggestionsState extends ValueEqual {
  SuggestionsState({
    required List<ShownSuggestionRail> rails,
    required this.alwaysShowsRowMenu,
    required this.isBusy,
  }) : rails = List.unmodifiable(rails);

  /// The rails to show, from the top. A rail is left out while its setting is
  /// off or not known yet, and when there is nothing to suggest.
  final List<ShownSuggestionRail> rails;

  /// Whether the '...' of a row does not wait for a pointer over the row.
  final bool alwaysShowsRowMenu;

  /// Whether a command that plays or queues is under way.
  final bool isBusy;

  @override
  List<Object?> get fields => [rails, alwaysShowsRowMenu, isBusy];
}

final class ShownSuggestionRail extends ValueEqual {
  ShownSuggestionRail({
    required this.rail,
    required this.status,
    required List<SuggestedTrackRow> rows,
    required this.pickRound,
    required this.updateStatus,
  }) : rows = List.unmodifiable(rows);

  final SuggestionRail rail;

  /// Loading until the first rows are there, and again after a change of the
  /// filter, but not while other new picks are taken. An [EmptyStatus] says
  /// [noDownloadedSuggestionsMessage]. An [ErrorStatus] says
  /// [suggestionsLoadFailedMessage] and can be retried. Ready whenever there
  /// are [rows], and only then.
  final LoadStatus status;

  final List<SuggestedTrackRow> rows;

  /// Another one when all [rows] are new picks, also when they are the same
  /// tracks again, and not when single rows are replaced. The rail then starts
  /// at its beginning.
  final int pickRound;

  /// An [ErrorStatus] with [suggestionsUpdateFailedMessage] when the last read
  /// failed and [rows] are still there, else a [ReadyStatus].
  final LoadStatus updateStatus;

  @override
  List<Object?> get fields => [rail, status, rows, pickRound, updateStatus];
}

/// A row that keeps following its track.
final class SuggestedTrackRow extends ValueEqual {
  const SuggestedTrackRow(this.track, {required this.playOffReason});

  final LibraryTrackRow track;

  /// Why it does not play now; null when it does.
  final String? playOffReason;

  @override
  List<Object?> get fields => [track, playOffReason];
}
