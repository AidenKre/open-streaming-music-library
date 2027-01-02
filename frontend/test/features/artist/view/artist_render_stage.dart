import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/artist/artist.dart';
import 'package:frontend/features/artist/artist_viewmodel.dart';
import 'package:frontend/features/player/player_viewmodel.dart';
import 'package:frontend/models/ui/artist_facts.dart';
import 'package:frontend/models/ui/library_row.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/scenarios/fakes/sample_library.dart';

import '../../../helpers/mouse.dart';
import '../../../ui/common/cover_stage.dart' show untilEveryPicture;
import '../../../ui/shell/sample_app_frame.dart';
import 'artist_page_stage.dart';

export '../../../ui/shell/sample_app_frame.dart'
    show expectButtonsAt, expectTextsAt, linesReading;

/// Mira Velde as the approved pages show her.
final _artist = sampleLibrary.artists.first;

int get _artistCover => sampleLibrary.albums.length + _artist.id - 1;

/// The pictures of the approved singles come after those of the artists.
int _singleCover(int index) =>
    sampleLibrary.albums.length + sampleLibrary.artists.length + 7 + 3 * index;

final approvedAlbums = _albums();

List<LibraryAlbumRow> _albums({bool isSaved = false}) => [
  for (final album in sampleLibrary.albums)
    if (album.artistId == _artist.id)
      albumRow(
        '${album.id}',
        album.name!,
        cover: album.id - 1,
        year: album.year,
        tracks: sampleLibrary.tracksOf(album).length,
        isPlaying: album.id == sampleLibrary.playing.albumId,
        isSaved: isSaved,
      ),
];

final approvedSingles = _singles();

List<LibraryTrackRow> _singles({bool isSaved = false}) => [
  for (final (index, single) in sampleLibrary.singles.indexed)
    _row(single, cover: _singleCover(index), isSaved: isSaved),
];

/// Album by album, and then the singles.
final approvedTracks = _tracks();

List<LibraryTrackRow> _tracks({bool isSaved = false}) => [
  for (final track in sampleLibrary.tracks)
    if (track.artistId == _artist.id && track.album != null)
      _row(track, cover: track.albumId! - 1, isSaved: isSaved),
  ..._singles(isSaved: isSaved),
];

LibraryTrackRow _row(
  TrackUI track, {
  required int cover,
  required bool isSaved,
}) => trackRow(
  track.uuidId,
  track.title!,
  cover: cover,
  album: track.album,
  year: track.year,
  length: Duration(seconds: track.duration!.toInt()),
  isPlaying: track.uuidId == sampleLibrary.playing.uuidId,
  isSaved: isSaved,
);

/// The header of an artist who has just these.
ArtistHeader _headerOf(
  List<LibraryAlbumRow> albums,
  List<LibraryTrackRow> singles,
  List<LibraryTrackRow> tracks,
) => ArtistHeader(
  name: _artist.name,
  coverArtId: _artistCover,
  facts: ArtistFacts(
    albumCount: albums.length,
    singleCount: singles.length,
    trackCount: tracks.length,
    duration: tracks.fold(0, (sum, row) => sum! + row.length!.inSeconds),
    coverArtIds: const [],
  ),
);

/// The overview of the approved pages, with no more rows of a section than it
/// shows. Offline all of it is downloaded.
ArtistState approvedOverview({
  bool hasAlbums = true,
  bool hasSingles = true,
  String tabName = 'Library',
  bool isOffline = false,
}) {
  final albums = hasAlbums ? _albums(isSaved: isOffline) : <LibraryAlbumRow>[];
  final singles = hasSingles
      ? _singles(isSaved: isOffline)
      : <LibraryTrackRow>[];
  final tracks = [
    for (final track in _tracks(isSaved: isOffline))
      if (track.album == null ? hasSingles : hasAlbums) track,
  ];
  return artistState(
    tabName: tabName,
    header: _headerOf(albums, singles, tracks),
    content: overviewOf(
      albums: [...albums.take(6)],
      singles: [...singles.take(4)],
      tracks: [...tracks.take(12)],
    ),
    canPlay: tracks.isNotEmpty,
    isPlaybackOn: true,
    isOffline: isOffline,
  );
}

ArtistState approvedList(ArtistSection section) => artistState(
  header: _headerOf(approvedAlbums, approvedSingles, approvedTracks),
  content: fullList(
    section,
    rows: switch (section) {
      .albums => approvedAlbums,
      .singles => approvedSingles,
      .tracks => approvedTracks,
    },
  ),
  isPlaybackOn: true,
);

/// [state] where every row has its '...'.
ArtistState _onPhone(ArtistState state) => ArtistState(
  status: state.status,
  tabName: state.tabName,
  syncLine: state.syncLine,
  header: state.header,
  content: state.content,
  isOffline: state.isOffline,
  alwaysShowsRowMenu: true,
  canPlay: state.canPlay,
  playOffReason: state.playOffReason,
  isPlaybackOn: state.isPlaybackOn,
  isBusy: state.isBusy,
);

Set<int> _coversOf(ArtistState state) => {
  // That of the track that plays.
  0,
  _artistCover,
  for (final row in switch (state.content) {
    ArtistOverview(:final albums, :final singles, :final tracks) => [
      ...albums,
      ...singles,
      ...tracks,
    ],
    ArtistFullList(:final rows) => rows,
  })
    ?row.coverArtId,
};

/// Draws the page as [drawInSampleFrame] does, as
/// `artist_<name>_<width>w_1x.png`. The bell stands on the wide pages only, as
/// on the approved ones.
Future<void> drawArtist(
  WidgetTester tester,
  ArtistState state, {
  required String name,
  List<Size> windows = const [compactWindow, wideWindow],
  String theme = 'dark',
  PlayerState? player,
  bool isQueueOpen = false,
  Future<void> Function(Size window)? prepare,
  required void Function(Size window) expectDrawn,
}) async {
  for (final window in windows) {
    await drawInSampleFrame(
      tester,
      const ArtistPage(artist: shownArtist),
      page: 'artist',
      name: name,
      tab: window == compactWindow ? .search : .library,
      overrides: artistFakes(window == compactWindow ? _onPhone(state) : state),
      windows: [window],
      theme: theme,
      player: player,
      isQueueOpen: isQueueOpen,
      isOffline: state.isOffline,
      hasBell: window == wideWindow,
      covers: _coversOf(state),
      prepare: (window) async {
        await prepare?.call(window);
        await untilEveryPicture(tester);
      },
      expectDrawn: expectDrawn,
    );
  }
}

/// Puts a mouse over [row] until the end of the test.
Future<void> hoverArtistRow(WidgetTester tester, Finder row) async {
  final mouse = await mouseAt(tester, tester.getCenter(row));
  addTearDown(mouse.removePointer);
  await tester.pump();
}
