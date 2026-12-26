import 'dart:convert';

import 'package:frontend/models/count_text.dart';
import 'package:frontend/models/track_names.dart';
import 'package:frontend/models/ui/track_ui.dart';

/// How many unsent edits there are: the parts that are not zero, in order,
/// joined by ` • ` (for example `2 edits pending • 1 edit in conflict`).
String pendingEditsSummary({
  required int pending,
  required int conflicted,
  required int rejected,
}) => [
  if (pending > 0) countText(pending, '1 edit pending', 'edits pending'),
  if (conflicted > 0)
    countText(conflicted, '1 edit in conflict', 'edits in conflict'),
  if (rejected > 0) countText(rejected, '1 edit rejected', 'edits rejected'),
].join(' • ');

/// The sentences kept with unsent edits, each once, in the order they first
/// appear.
List<String> editSentences(Iterable<String?> reasons) => [
  ...{
    for (final reason in reasons)
      if (reason != null) reason,
  },
];

/// What a rename asks when another artist, [name], turns out to have the new
/// name.
String artistMergeQuestion(String name) =>
    'Another artist is now called $name. Renaming would merge the two.';

/// What is said of an edit of an album or an artist that was not saved because
/// the server has newer versions of the tracks [titles]. Three are named.
String changedTracksSentence(List<String> titles) {
  const mostNamed = 3;
  final names = titles.take(mostNamed).join(', ');
  final others = titles.length - mostNamed;
  return titles.length == 1
      ? 'Not saved. This track was changed on the server: $names.'
      : 'Not saved. These tracks were changed on the server: $names'
            '${others > 0 ? ' and ${formatCount(others)} more' : ''}.';
}

/// The name a person reads for the track of an unsent edit: the track on this
/// device (`Title — Artist`, or just `Title`), else the edit's original values
/// by the same rule, else [unknownTrackName]. Never the track's internal ID.
String editTrackName({TrackUI? track, String? originalValuesJson}) {
  final title = track?.title;
  if (namesTitle(title)) return _name(title!, track?.artist);
  final original = _decodeObject(originalValuesJson);
  final originalTitle = original?['title'];
  if (originalTitle is String && namesTitle(originalTitle)) {
    final artist = original?['artist'];
    return _name(originalTitle, artist is String ? artist : null);
  }
  return unknownTrackName;
}

/// The name a person reads for an edit of a whole album (`Album — Artist`) or
/// artist that is not saved yet: the one it had before the edit. An album
/// without a name gathers an artist's singles.
String editCollectionName({
  required bool isAlbum,
  required String? originalValuesJson,
}) {
  final original = _decodeObject(originalValuesJson);
  final artist = original?['artist'] as String?;
  if (!isAlbum) return artist ?? unknownArtistName;
  final album = original?['album'] as String?;
  return _name(namesAlbum(album) ? album! : 'Singles', artist);
}

String _name(String title, String? artist) =>
    artist == null || artist.trim().isEmpty ? title : '$title — $artist';

Map<String, dynamic>? _decodeObject(String? json) {
  if (json == null) return null;
  try {
    final decoded = jsonDecode(json);
    return decoded is Map<String, dynamic> ? decoded : null;
  } on FormatException {
    return null;
  }
}
