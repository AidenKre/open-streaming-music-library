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

/// What a person reads of what an unsent edit is about: its name, and whose it
/// is where that is known and not the name itself.
typedef EditSubject = ({String name, String? artist});

/// The track of an unsent edit: the track on this device, else the edit's
/// original values, else [unknownTrackName]. Never the track's internal ID.
EditSubject editedTrack({TrackUI? track, String? originalValuesJson}) {
  final title = track?.title;
  if (title != null && title.isNotEmpty) {
    return (name: title, artist: _nameOrNull(track?.artist));
  }
  final original = _decodeObject(originalValuesJson);
  return switch (_nameOrNull(original?['title'])) {
    final title? => (name: title, artist: _nameOrNull(original?['artist'])),
    null => (name: unknownTrackName, artist: null),
  };
}

/// The whole album or artist of an edit that is not saved yet, by the names
/// from before the edit. An album without a name gathers an artist's singles.
EditSubject editedCollection({
  required bool isAlbum,
  required String? originalValuesJson,
}) {
  final original = _decodeObject(originalValuesJson);
  final artist = original?['artist'] as String?;
  if (!isAlbum) return (name: artist ?? unknownArtistName, artist: null);
  return (
    name: original?['album'] as String? ?? 'Singles',
    artist: _nameOrNull(artist),
  );
}

/// [editedTrack] in one line: `Title — Artist`, or just `Title`.
String editTrackName({TrackUI? track, String? originalValuesJson}) =>
    _inLine(editedTrack(track: track, originalValuesJson: originalValuesJson));

/// [editedCollection] in one line: `Album — Artist`, or the artist.
String editCollectionName({
  required bool isAlbum,
  required String? originalValuesJson,
}) => _inLine(
  editedCollection(isAlbum: isAlbum, originalValuesJson: originalValuesJson),
);

String _inLine(EditSubject subject) => switch (subject) {
  (:final name, artist: null) => name,
  (:final name, :final artist?) => '$name — $artist',
};

String? _nameOrNull(Object? value) =>
    value is String && value.isNotEmpty ? value : null;

Map<String, dynamic>? _decodeObject(String? json) {
  if (json == null) return null;
  try {
    final decoded = jsonDecode(json);
    return decoded is Map<String, dynamic> ? decoded : null;
  } on FormatException {
    return null;
  }
}
