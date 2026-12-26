// What the Deletions page says of itself and of its receipts. The words for a
// deletion and its tracks are in `services/deletion/deletion_text.dart`.
import 'package:frontend/models/count_text.dart';
import 'package:frontend/models/facts_text.dart';

const noDeletionsText = 'No deletions yet.';

const deletionHistoryFailedText = "Couldn't load your deletion history.";

const moreDeletionHistoryFailedText =
    "Couldn't load more of your deletion history.";

/// The tracks of an open receipt could not be read.
const deletionTracksFailedText = "Couldn't load the tracks of this deletion.";

/// Why the result of a deletion is not known.
const deletionResultUnknownText =
    "The server has no record of this deletion any more, so the app can't tell "
    'which tracks were deleted.';

/// The names of the tracks with [titles], null or blank where not known: every
/// known one of up to five tracks; of more, the first four known ones and how
/// many tracks are not named. Null when none is known.
String? trackNamesText(Iterable<String?> titles) {
  final all = [for (final title in titles) title?.trim()];
  final known = [
    for (final title in all)
      if (title != null && title.isNotEmpty) title,
  ];
  final isShort = all.length <= 5;
  final named = isShort ? known : known.take(4).toList();
  final text = joinKnownFacts(named, separator: ', ');
  if (text == null || isShort) return text;
  return '$text and ${formatCount(all.length - named.length)} more';
}
