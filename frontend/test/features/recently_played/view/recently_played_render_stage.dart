import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/recently_played/recently_played.dart';
import 'package:frontend/features/recently_played/recently_played_viewmodel.dart';
import 'package:frontend/models/media_kind.dart';
import 'package:frontend/models/ui/library_row.dart';

import '../../../helpers/mouse.dart';
import '../../../ui/common/cover_stage.dart' show untilEveryPicture;
import '../../../ui/design/print_piece.dart' show linesOf;
import '../../../ui/shell/sample_app_frame.dart';
import 'recently_played_stage.dart';

export '../../../ui/shell/sample_app_frame.dart'
    show expectButtonsAt, expectTextsAt, linesReading;

/// The six artists with their plays, the first five as the approved page has
/// them. Their covers follow those of the 23 albums.
final approvedArtists = [
  for (final (index, (name, plays)) in const [
    ('Mira Velde', '9 plays'),
    ('Lantern Coast', '6 plays'),
    ('The Quiet Engines', '5 plays'),
    ('Oda Brink', '4 plays'),
    ('Halcyon Pier', '3 plays'),
    ('Tessel Grey', '1 play'),
  ].indexed)
    PlayedRow(
      artistRow('${index + 1}', name, cover: 23 + index),
      detail: plays,
    ),
];

/// The albums as the approved page has them, and those before.
final approvedAlbums = [
  for (final (id, title, artist) in const [
    (1, 'Salt and Signal', 'Mira Velde'),
    (23, 'White Room', 'Mira Velde'),
    (22, 'Signal Fires', 'Halcyon Pier'),
    (21, 'Long Division', 'The Quiet Engines'),
    (20, 'Two Lamps', 'Lantern Coast'),
    (19, 'Weather Report', 'Tessel Grey'),
    (18, 'Ferry Songs', 'Oda Brink'),
    (17, 'Grey Weather', 'Tessel Grey'),
    (16, 'Northbound Light', 'Tessel Grey'),
  ])
    PlayedRow(
      albumRow('$id', title, artist: artist, cover: id - 1, isPlaying: id == 1),
      detail: null,
    ),
];

/// The singles as the approved page has them, each with a cover of its own.
final approvedSingles = [
  for (final (index, (title, played)) in const [
    ('Tin Lantern', '5:31 PM'),
    ('North Window', '5:27 PM'),
    ('Harbour Bells', 'yesterday'),
    ('Small Hours', 'Monday'),
    ('Moth Waltz', 'last week'),
  ].indexed)
    PlayedRow(
      trackRow('single ${index + 1}', title, cover: 36 + 3 * index),
      detail: played,
    ),
];

/// The tracks as the approved page has them, and two from days before.
final approvedTracks = [
  for (final (index, (title, played)) in const [
    ('Night Drive', 'Playing'),
    ('Salt Line', '5:59 PM'),
    ('Velvet Notes', '5:55 PM'),
    ('Soft Moon', '5:52 PM'),
    ('Hollow Road', '5:48 PM'),
    ('Second Sky', '5:43 PM'),
    ('Amber Garden', '5:38 PM'),
    ('Distant Tide', '5:35 PM'),
    ('Paper Boats', 'yesterday'),
    ('Low Lights', 'last week'),
  ].indexed)
    PlayedRow(
      trackRow(
        'track ${index + 1}',
        title,
        cover: 0,
        album: 'Salt and Signal',
        isPlaying: index == 0,
      ),
      detail: played,
    ),
];

/// What the approved page has of [kind].
List<PlayedRow> approvedRows(MediaKind kind) => switch (kind) {
  .artists => approvedArtists,
  .albums => approvedAlbums,
  .singles => approvedSingles,
  .tracks => approvedTracks,
};

/// The lists of the page of short sections, but for those in [other].
List<PlayedList> approvedLists([List<PlayedList> other = const []]) => [
  for (final kind in MediaKind.values)
    other.where((list) => list.kind == kind).firstOrNull ??
        playedList(
          kind,
          rows: approvedRows(
            kind,
          ).take(RecentlyPlayedOverview.sectionLength(kind)).toList(),
        ),
];

RecentlyPlayedState _on(Size window, RecentlyPlayedState state) =>
    RecentlyPlayedState(
      isDownloadedOnly: state.isDownloadedOnly,
      lists: state.lists,
      alwaysShowsRowMenu: window == compactWindow,
      canPlay: state.canPlay,
      playOffReason: state.playOffReason,
      isBusy: state.isBusy,
      syncLine: state.syncLine,
      canRefresh: state.canRefresh,
    );

/// Draws the page of [place] as [drawInSampleFrame] does, on a phone, where
/// '...' always shows, or a computer, where it waits for the pointer.
Future<void> drawPlayed(
  WidgetTester tester,
  RecentlyPlayedState state, {
  RecentlyPlayedPagePlace place = overview,
  required String name,
  List<Size> windows = const [compactWindow, wideWindow],
  double textScale = 1,
  bool isOffline = false,
  bool isQueueOpen = false,
  Future<void> Function(Size window)? prepare,
  required void Function(Size window) expectDrawn,
}) => _draw(
  tester,
  RecentlyPlayedPage(place: place),
  state,
  place: place,
  name: name,
  windows: windows,
  textScale: textScale,
  isOffline: isOffline,
  isQueueOpen: isQueueOpen,
  prepare: prepare,
  expectDrawn: expectDrawn,
);

/// Draws the section on Home, with the margins it has there.
Future<void> drawPlayedOnHome(
  WidgetTester tester, {
  required void Function(Size window) expectDrawn,
}) => _draw(
  tester,
  const _AsOnHome(),
  playedState([playedList(.albums, rows: approvedAlbums)], canPlay: false),
  place: const RecentlyPlayedOnHome(),
  name: 'section',
  windows: const [compactWindow, wideWindow],
  expectDrawn: expectDrawn,
);

class _AsOnHome extends StatelessWidget {
  const _AsOnHome();

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (_, room) => Align(
      alignment: .topLeft,
      child: Padding(
        padding: room.maxWidth >= 1000
            ? const EdgeInsets.only(left: 64, top: 90)
            : const EdgeInsets.fromLTRB(18, 40, 18, 0),
        child: SizedBox(
          width: room.maxWidth >= 1000 ? 788 : null,
          child: const RecentlyPlayedSection(place: RecentlyPlayedOnHome()),
        ),
      ),
    ),
  );
}

Future<void> _draw(
  WidgetTester tester,
  Widget page,
  RecentlyPlayedState state, {
  required RecentlyPlayedPlace place,
  required String name,
  required List<Size> windows,
  double textScale = 1,
  bool isOffline = false,
  bool isQueueOpen = false,
  Future<void> Function(Size window)? prepare,
  required void Function(Size window) expectDrawn,
}) async {
  for (final window in windows) {
    await drawInSampleFrame(
      tester,
      page,
      page: 'recently_played',
      name: name,
      tab: .home,
      overrides: playedFakes(place, _on(window, state)),
      windows: [window],
      textScale: textScale,
      isOffline: isOffline,
      isQueueOpen: isQueueOpen,
      covers: _coversOf(state),
      prepare: (window) async {
        await prepare?.call(window);
        // Scrolling brings rows whose covers were not there before.
        await untilEveryPicture(tester);
      },
      expectDrawn: expectDrawn,
    );
  }
}

Set<int> _coversOf(RecentlyPlayedState state) => {
  // That of the track that plays.
  0,
  for (final list in state.lists)
    for (final PlayedRow(:LibraryRow item) in list.rows) ?item.coverArtId,
};

/// The lines of text [piece] shows, from its top, each where it stands in the
/// window.
List<({String text, Rect rect})> linesInWindow(
  WidgetTester tester,
  Finder piece,
) {
  final corner = tester.getTopLeft(piece);
  return [
    for (final (:text, :rect) in linesOf(tester, piece))
      (text: text, rect: rect.shift(corner)),
  ]..sort((a, b) => a.rect.top.compareTo(b.rect.top));
}

/// Puts a mouse over the row or cover of the item [id], until the end of the
/// test.
Future<void> hoverPlayed(WidgetTester tester, MediaKind kind, String id) async {
  final mouse = await mouseAt(tester, onPlayedRow(tester, kind, id));
  addTearDown(mouse.removePointer);
  await tester.pump();
}
