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
    required this.playOffReason,
  }) : rails = List.unmodifiable(rails);

  /// The rails to show, from the top. A rail is left out while its setting is
  /// off or not known yet, and when there is nothing to suggest.
  final List<ShownSuggestionRail> rails;

  /// Whether the '...' of a row does not wait for a pointer over the row.
  final bool alwaysShowsRowMenu;

  /// Whether a command that plays or queues is under way.
  final bool isBusy;

  /// Why the rows that cannot play now do not; null while every one can.
  final String? playOffReason;

  @override
  List<Object?> get fields => [
    rails,
    alwaysShowsRowMenu,
    isBusy,
    playOffReason,
  ];
}

final class ShownSuggestionRail extends ValueEqual {
  ShownSuggestionRail({
    required this.rail,
    required this.status,
    required List<LibraryTrackRow> rows,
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

  /// Each keeps following its track.
  final List<LibraryTrackRow> rows;

  /// Another one when new picks are other tracks than the [rows] before them,
  /// or in another order, and not when single rows are replaced. The rail then
  /// starts at its beginning.
  final int pickRound;

  /// An [ErrorStatus] with [suggestionsUpdateFailedMessage] when the last read
  /// failed and [rows] are still there, else a [ReadyStatus].
  final LoadStatus updateStatus;

  @override
  List<Object?> get fields => [rail, status, rows, pickRound, updateStatus];
}
