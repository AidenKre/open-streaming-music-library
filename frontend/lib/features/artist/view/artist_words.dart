import 'package:frontend/features/artist/artist_viewmodel.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/duration_text.dart';
import 'package:frontend/models/facts_text.dart';
import 'package:frontend/models/library_sort.dart';
import 'package:frontend/models/media_kind.dart';
import 'package:frontend/models/track_names.dart';
import 'package:frontend/models/ui/library_row.dart';

/// Stands where a track without an album would name that.
const _single = 'Single';

/// What the page calls a section.
extension ArtistSectionWords on ArtistSection {
  /// 'Albums', on its heading and as the title of its full list.
  String get label => switch (this) {
    .albums => 'Albums',
    .singles => 'Singles',
    .tracks => 'Tracks',
  };

  /// 'No albums'.
  String get emptyLabel => 'No ${label.toLowerCase()}';
}

/// What the page says of an artist. A fact that is not known is left out.
extension ArtistWords on ArtistHeader {
  /// '5 albums', '7 singles', '56 tracks', '202 min'.
  List<String> get totals => [
    for (final section in ArtistSection.values) ?_countLineOf(section),
    ?_minutes,
  ];

  /// What stands under the title of the full [list], with its order at the end.
  String? lineOf(ArtistFullList list, {required bool isWide}) =>
      joinKnownFacts([
        _countLineOf(list.section),
        ...switch (list.section) {
          .albums => [_albumTracks],
          .singles => [
            _minutesOf(list),
            isWide ? 'tracks with no album' : 'no album',
          ],
          .tracks => [_minutes],
        },
        _orderText(list.sort),
      ]);

  String? _countLineOf(ArtistSection section) => switch (countOf(section)) {
    null => null,
    final count => section.kind.countLine(count),
  };

  /// Every track is on an album or a single.
  String? get _albumTracks => switch (facts) {
    null => null,
    final facts => MediaKind.tracks.countLine(
      facts.trackCount - facts.singleCount,
    ),
  };

  String? get _minutes => switch (facts?.duration) {
    final seconds? when facts!.trackCount > 0 => formatInMinutes(seconds),
    _ => null,
  };
}

/// The length of all tracks in [list]; null until all are read, and when that
/// of one is not known.
String? _minutesOf(ArtistFullList list) {
  if (list.moreStatus is! ReadyStatus || list.rows.isEmpty) return null;
  var all = Duration.zero;
  for (final track in list.rows.cast<LibraryTrackRow>()) {
    final length = track.length;
    if (length == null) return null;
    all += length;
  }
  return formatInMinutes(all.inMilliseconds / Duration.millisecondsPerSecond);
}

/// How the rows of a list in the order [sort] follow each other. A list of an
/// artist has no other order than the first four.
String? _orderText(LibrarySort sort) => switch (sort) {
  .year => 'oldest first',
  .title => 'by title',
  .dateAdded => 'recently added first',
  .album => 'album by album',
  .artist || .recentlyPlayed || .bestMatch => null,
};

extension ArtistTrackWords on LibraryTrackRow {
  /// The name of its album, or 'Single' where it has none.
  String get albumText => namesAlbum(album) ? album! : _single;
}
