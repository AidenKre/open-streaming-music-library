import 'package:frontend/models/count_text.dart';

/// A kind of library item: a tab of Library, or what a section lists.
enum MediaKind {
  artists,
  albums,
  singles,
  tracks;

  /// 'Artists', on a tab and over a section.
  String get tabLabel => switch (this) {
    .artists => 'Artists',
    .albums => 'Albums',
    .singles => 'Singles',
    .tracks => 'Tracks',
  };

  /// '1,204 artists', '1 artist'.
  String countLine(int count) => switch (this) {
    .artists => countText(count, '1 artist', 'artists'),
    .albums => countText(count, '1 album', 'albums'),
    .singles => countText(count, '1 single', 'singles'),
    .tracks => countText(count, '1 track', 'tracks'),
  };
}
