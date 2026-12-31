import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/library/library.dart';
import 'package:frontend/features/library/library_viewmodel.dart';
import 'package:frontend/models/ui/library_row.dart';
import 'package:frontend/scenarios/fakes/sample_library.dart';
import 'package:frontend/services/settings_service.dart' show CoverStyle;

import '../../../helpers/mouse.dart';
import '../../../ui/common/cover_stage.dart' show untilEveryPicture;
import '../../../ui/shell/sample_app_frame.dart';
import 'library_page_stage.dart';

export '../../../ui/shell/sample_app_frame.dart'
    show expectButtonsAt, expectTextsAt, linesReading;

/// The six artists as the approved pages list them.
final approvedArtists = [
  for (final name in const [
    'Halcyon Pier',
    'Lantern Coast',
    'Mira Velde',
    'Oda Brink',
    'The Quiet Engines',
    'Tessel Grey',
  ])
    _artist(name),
];

/// The 23 albums as the approved pages list them. Their covers are the first of
/// the approved ones, and those of the artists follow.
final approvedAlbums = [
  for (final album in sampleLibrary.albums.reversed)
    albumRow(
      '${album.id}',
      album.name!,
      artist: album.artist,
      cover: album.id - 1,
    ),
];

LibraryArtistRow _artist(String name) {
  final artist = sampleLibrary.artists.firstWhere((it) => it.name == name);
  final tracks = sampleLibrary.tracks.where((it) => it.artistId == artist.id);
  final albums = sampleLibrary.albums.where((it) => it.artistId == artist.id);
  return artistRow(
    '${artist.id}',
    name,
    cover: sampleLibrary.albums.length + artist.id - 1,
    facts: factsOf(
      albums: albums.length,
      singles: tracks.where((it) => it.albumId == null).length,
      tracks: tracks.length,
      seconds: tracks.fold(0, (sum, track) => sum! + track.duration!),
      covers: [for (final album in albums) album.id - 1],
    ),
  );
}

Set<int> _coversOf(LibraryState state) => {
  // That of the track that plays.
  0,
  for (final row in state.rows) ...[
    ?row.coverArtId,
    if (row case LibraryArtistRow(:final facts?)) ...facts.coverArtIds,
  ],
};

/// [state] on the device that [window] stands for: a phone, where '...' always
/// shows, or a computer, where it waits for the pointer.
LibraryState _on(Size window, LibraryState state) => LibraryState(
  tab: state.tab,
  sorts: state.sorts,
  sort: state.sort,
  searchText: state.searchText,
  filter: state.filter,
  counts: state.counts,
  status: state.status,
  rows: state.rows,
  moreStatus: state.moreStatus,
  alwaysShowsRowMenu: window == compactWindow,
  canPlay: state.canPlay,
  playOffReason: state.playOffReason,
  isBusy: state.isBusy,
  shuffleLibrary: state.shuffleLibrary,
  syncLine: state.syncLine,
  canRefresh: state.canRefresh,
  mode: state.mode,
  selectedIds: state.selectedIds,
  picked: state.picked,
  deleteDownloadsLabel: state.deleteDownloadsLabel,
  offersPickAction: state.offersPickAction,
  pickedSize: state.pickedSize,
  badges: state.badges,
  onDeviceIds: state.onDeviceIds,
  openings: state.openings,
);

/// Draws the page as [drawInSampleFrame] does, as
/// `library_<name>_<width>w_<textScale>x.png`. The bell stands on the pages
/// that have it on the approved ones: not on the compact albums.
Future<void> drawLibrary(
  WidgetTester tester,
  LibraryState state, {
  required String name,
  List<Size> windows = const [compactWindow, wideWindow],
  String theme = 'dark',
  double textScale = 1,
  bool isOffline = false,
  bool isQueueOpen = false,
  CoverStyle coverStyle = .asciiFullColor,
  Future<void> Function(Size window)? prepare,
  required void Function(Size window) expectDrawn,
}) async {
  for (final window in windows) {
    await drawInSampleFrame(
      tester,
      const LibraryPage(),
      page: 'library',
      name: name,
      overrides: libraryFakes(_on(window, state)),
      windows: [window],
      theme: theme,
      textScale: textScale,
      isOffline: isOffline,
      isQueueOpen: isQueueOpen,
      hasBell: window == wideWindow || state.tab == .artists,
      covers: _coversOf(state),
      coverStyle: coverStyle,
      prepare: (window) async {
        await prepare?.call(window);
        // Scrolling brings rows whose covers were not there before.
        await untilEveryPicture(tester);
      },
      expectDrawn: expectDrawn,
    );
  }
}

/// Puts a mouse over the row or card of the item [id], until the end of the
/// test.
Future<void> hoverLibraryRow(WidgetTester tester, String id) async {
  final mouse = await mouseAt(tester, tester.getCenter(libraryRowOf(id)));
  addTearDown(mouse.removePointer);
  await tester.pump();
}
