import 'package:frontend/features/library/library_viewmodel.dart';
import 'package:frontend/models/count_text.dart';
import 'package:frontend/models/duration_text.dart';
import 'package:frontend/models/facts_text.dart';
import 'package:frontend/models/media_kind.dart';
import 'package:frontend/models/ui/artist_facts.dart';

/// What the page calls the lists of the library.
extension LibraryTabWords on MediaKind {
  /// 'Artists', on its tab.
  String get tabLabel => switch (this) {
    .artists => 'Artists',
    .albums => 'Albums',
    .singles => 'Singles',
    .tracks => 'Tracks',
  };

  /// 'Search artists', in the search field.
  String get searchHint => 'Search ${tabLabel.toLowerCase()}';

  /// '1,204 artists', '1 artist'.
  String countLine(int count) => switch (this) {
    .artists => countText(count, '1 artist', 'artists'),
    .albums => countText(count, '1 album', 'albums'),
    .singles => countText(count, '1 single', 'singles'),
    .tracks => countText(count, '1 track', 'tracks'),
  };
}

extension LibraryCountWords on LibraryState {
  /// '6 artists · 23 albums · 7 singles · 219 tracks', in the order of the
  /// tabs. A number that is not known is left out; null when none is known.
  String? get allCountsLine =>
      joinKnownFacts([for (final tab in MediaKind.values) _countLineOf(tab)]);

  /// '6 artists', of the shown tab. Null when it is not known.
  String? get shownCountLine => _countLineOf(tab);

  String? _countLineOf(MediaKind tab) => switch (counts[tab]) {
    null => null,
    final count => tab.countLine(count),
  };
}

/// What the page says of an artist, each line with at least one fact.
///
/// The length is rounded to the nearest minute, '202 min', and one below a
/// minute is 'Under 1 min'; it is left out when it is not known. An artist
/// without albums, or without singles, has no word of them.
extension ArtistFactWords on ArtistFacts {
  /// For a row: '5 albums · 7 singles' and '56 tracks · 202 min'.
  List<String> get rowLines => [
    ?joinKnownFacts([_albums, _singles]),
    ?joinKnownFacts([_tracks, _length]),
  ];

  /// For a card: '5 albums · 7 singles · 56 tracks' and '202 min'.
  List<String> get cardLines => [
    ?joinKnownFacts([_albums, _singles, _tracks]),
    ?_length,
  ];

  String? get _albums =>
      albumCount == 0 ? null : MediaKind.albums.countLine(albumCount);

  String? get _singles =>
      singleCount == 0 ? null : MediaKind.singles.countLine(singleCount);

  String get _tracks => MediaKind.tracks.countLine(trackCount);

  String? get _length => switch (duration) {
    null => null,
    final seconds => formatInMinutes(seconds),
  };
}
