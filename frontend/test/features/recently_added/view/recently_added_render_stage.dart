import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/recently_added/recently_added.dart';
import 'package:frontend/features/recently_added/recently_added_viewmodel.dart';
import 'package:frontend/models/ui/album_ui.dart';
import 'package:frontend/models/ui/library_row.dart';
import 'package:frontend/scenarios/fakes/sample_library.dart';

import '../../../ui/common/cover_stage.dart' show untilEveryPicture;
import '../../../ui/shell/sample_app_frame.dart';
import 'recently_added_page_stage.dart';

/// When each of the last albums came, the newest first, as the approved pages
/// say it. Those after them came in August too.
const _albumsCame = [
  ...['today', 'yesterday', 'Friday', 'last week', '2 weeks ago'],
  ...['3 weeks ago', '3 weeks ago', 'last month', 'August'],
];

/// The newest first, as the approved pages list them.
final _newestAlbums = [...sampleLibrary.albums.reversed];

String _albumCame(int index) =>
    _albumsCame[index < _albumsCame.length ? index : _albumsCame.length - 1];

final approvedAlbums = [
  for (final (index, album) in _newestAlbums.indexed)
    albumRow(
      '${album.id}',
      album.name!,
      artist: album.artist,
      cover: album.id - 1,
      year: album.year,
      tracks: sampleLibrary.tracksOf(album).length,
      when: _albumCame(index),
    ),
];

final approvedArtists = [
  for (final (name, came) in const [
    ('Tessel Grey', 'last month'),
    ('Halcyon Pier', 'August'),
    ('Oda Brink', 'August'),
    ('The Quiet Engines', 'August'),
    ('Lantern Coast', 'August'),
  ])
    _artist(name, came),
];

RecentlyAddedRow<LibraryArtistRow> _artist(String name, String when) {
  final artist = sampleLibrary.artists.firstWhere((it) => it.name == name);
  return artistRow(
    '${artist.id}',
    name,
    cover: sampleLibrary.albums.length + artist.id - 1,
    when: when,
  );
}

/// The four newest singles.
final approvedSingles = [
  for (final (index, came) in const [
    'yesterday',
    'Friday',
    'last week',
    '2 weeks ago',
  ].indexed)
    _single(index, came),
];

/// The [index]th newest single. The pictures of the approved ones come after
/// those of the artists.
RecentlyAddedRow<LibraryTrackRow> _single(int index, String when) {
  final place = sampleLibrary.singles.length - 1 - index;
  final single = sampleLibrary.singles[place];
  final cover =
      sampleLibrary.albums.length +
      sampleLibrary.artists.length +
      7 +
      3 * place;
  return trackRow(
    single.uuidId,
    single.title!,
    artist: single.artist,
    cover: cover,
    when: when,
  );
}

List<RecentlyAddedRow<LibraryTrackRow>> _firstTwoOf(
  AlbumUI album,
  String when,
) => [
  for (final track in sampleLibrary.tracksOf(album).take(2))
    trackRow(
      track.uuidId,
      track.title!,
      artist: track.artist,
      album: track.album,
      cover: album.id - 1,
      when: when,
    ),
];

final approvedTracks = [
  ..._firstTwoOf(_newestAlbums[0], 'today'),
  approvedSingles[0],
  ..._firstTwoOf(_newestAlbums[1], 'yesterday'),
  approvedSingles[1],
  ..._firstTwoOf(_newestAlbums[2], 'Friday'),
];

/// All, as the approved pages show it.
final approvedOverview = addedState(
  content: overviewOf(
    artists: approvedArtists,
    albums: [...approvedAlbums.take(5)],
    singles: approvedSingles,
    tracks: approvedTracks,
  ),
);

Set<int> _coversOf(RecentlyAddedState state) => {
  // That of the track that plays.
  0,
  for (final row in switch (state.content) {
    RecentlyAddedOverview(
      :final artists,
      :final albums,
      :final singles,
      :final tracks,
    ) =>
      [...artists, ...albums, ...singles, ...tracks],
    RecentlyAddedList(:final rows) => rows,
  })
    ?row.row.coverArtId,
};

/// [state] on the device that [window] stands for: a phone, where '...' always
/// shows, or a computer, where it waits for the pointer.
RecentlyAddedState _on(Size window, RecentlyAddedState state) =>
    RecentlyAddedState(
      status: state.status,
      content: state.content,
      moreStatus: state.moreStatus,
      count: state.count,
      isDownloadedOnly: state.isDownloadedOnly,
      alwaysShowsRowMenu: window == compactWindow,
      canPlay: state.canPlay,
      playOffReason: state.playOffReason,
      isBusy: state.isBusy,
      syncLine: state.syncLine,
      canRefresh: state.canRefresh,
    );

/// Draws the page as [drawInSampleFrame] does, on the tab Home, as
/// `recently_added_<name>_<width>w_1x.png`.
Future<void> drawAdded(
  WidgetTester tester,
  RecentlyAddedState state, {
  required String name,
  List<Size> windows = const [compactWindow, wideWindow],
  bool isQueueOpen = false,
  Future<void> Function(Size window)? prepare,
  required void Function(Size window) expectDrawn,
}) async {
  for (final window in windows) {
    await drawInSampleFrame(
      tester,
      const RecentlyAddedPage(),
      page: 'recently_added',
      name: name,
      tab: .home,
      overrides: addedFakes(_on(window, state)),
      windows: [window],
      isQueueOpen: isQueueOpen,
      covers: _coversOf(state),
      prepare: (window) async {
        await prepare?.call(window);
        await untilEveryPicture(tester);
      },
      expectDrawn: expectDrawn,
    );
  }
}
