// What the Deletions page says of itself and of its receipts. The words for a
// deletion and its tracks are in `services/deletion/deletion_text.dart`.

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

/// The known ones of [titles] on one line, which its place cuts at the end;
/// null when none is known.
String? trackNamesText(Iterable<String?> titles) {
  final known = [
    for (final title in titles)
      if (title != null && title.trim().isNotEmpty) title.trim(),
  ];
  return known.isEmpty ? null : known.join(', ');
}
