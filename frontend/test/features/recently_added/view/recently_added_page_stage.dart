import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/recently_added/recently_added.dart';
import 'package:frontend/features/recently_added/recently_added_viewmodel.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/app/sync_line.dart';
import 'package:frontend/models/library_sort.dart';
import 'package:frontend/models/media_kind.dart';
import 'package:frontend/models/ui/collection_download.dart';
import 'package:frontend/models/ui/library_row.dart';
import 'package:frontend/models/ui/row_download.dart';
import 'package:frontend/ui/design/page_frame_scope.dart';

import '../../../helpers/fake_covers.dart';
import '../../../helpers/osml_app.dart';
import '../../../helpers/pump_app.dart';
import '../../../helpers/sample_bell.dart';
import '../../../helpers/test_offline.dart';
import '../../../ui/common/cover_stage.dart' show CoverScope;
import '../../../ui/design/print_piece.dart' show linesOf, targetsOf;
import '../fake_recently_added_commands.dart';

export '../../../ui/design/page_stage.dart' show compactWindow, wideWindow;

/// The page as `OpenRecentlyAdded` opens it.
const RecentlyAddedPageKey shownPage = (tab: null, downloadedOnly: false);

RecentlyAddedRow<LibraryArtistRow> artistRow(
  String id,
  String name, {
  int? cover,
  String when = 'last month',
  bool canPlay = true,
  bool isPlaying = false,
}) => RecentlyAddedRow(
  LibraryArtistRow(
    id: id,
    coverArtId: cover,
    canPlay: canPlay,
    isPlaying: isPlaying,
    download: const CollectionNotDownloaded(),
    savedCounts: (saved: 0, total: 9),
    name: name,
    facts: null,
  ),
  when: when,
);

RecentlyAddedRow<LibraryAlbumRow> albumRow(
  String id,
  String title, {
  int? cover,
  String? artist = 'Ann',
  int? year = 2020,
  int? tracks = 9,
  String when = 'yesterday',
  bool canPlay = true,
  bool isPlaying = false,
  bool isSaved = false,
}) => RecentlyAddedRow(
  LibraryAlbumRow(
    id: id,
    coverArtId: cover,
    canPlay: canPlay,
    isPlaying: isPlaying,
    download: isSaved
        ? const CollectionDownloaded()
        : const CollectionNotDownloaded(),
    savedCounts: tracks == null
        ? null
        : (saved: isSaved ? tracks : 0, total: tracks),
    title: title,
    artist: artist,
    year: year,
  ),
  when: when,
);

/// A track, or without an [album] a single.
RecentlyAddedRow<LibraryTrackRow> trackRow(
  String id,
  String title, {
  int? cover,
  String? artist = 'Ann',
  String? album,
  String when = 'today',
  bool canPlay = true,
  bool isPlaying = false,
  bool isSaved = false,
  bool offersDownload = false,
}) => RecentlyAddedRow(
  LibraryTrackRow(
    id: id,
    coverArtId: cover,
    canPlay: canPlay,
    isPlaying: isPlaying,
    title: title,
    artist: artist,
    album: album,
    year: 2021,
    length: const Duration(minutes: 3, seconds: 7),
    download: isSaved
        ? const DownloadSaved(quality: 'Original')
        : const NotDownloaded(),
    offersDownload: offersDownload,
    unsupportedCodec: null,
    isConverting: false,
  ),
  when: when,
);

/// Rows whose ids sort the other way round than they stand. The single 's2' is
/// one of the tracks too.
final twoArtists = [artistRow('b', 'Bo'), artistRow('a', 'Cy')];
final twoAlbums = [albumRow('d', 'Air'), albumRow('c', 'Birch')];
final twoSingles = [trackRow('s2', 'Hail'), trackRow('s1', 'Ivy')];
final twoTracks = [
  trackRow('t1', 'Moss', album: 'Air'),
  trackRow('s2', 'Hail'),
];

RecentlyAddedOverview overviewOf({
  List<RecentlyAddedRow<LibraryArtistRow>>? artists,
  List<RecentlyAddedRow<LibraryAlbumRow>>? albums,
  List<RecentlyAddedRow<LibraryTrackRow>>? singles,
  List<RecentlyAddedRow<LibraryTrackRow>>? tracks,
}) => RecentlyAddedOverview(
  artists: artists ?? twoArtists,
  albums: albums ?? twoAlbums,
  singles: singles ?? twoSingles,
  tracks: tracks ?? twoTracks,
);

RecentlyAddedList listOf(
  MediaKind kind, {
  LibrarySort sort = LibrarySort.dateAdded,
  List<RecentlyAddedRow<LibraryRow>>? rows,
}) => RecentlyAddedList(
  kind: kind,
  sort: sort,
  rows:
      rows ??
      switch (kind) {
        .artists => twoArtists,
        .albums => twoAlbums,
        .singles => twoSingles,
        .tracks => twoTracks,
      },
);

/// The page with everything there is but for what is given.
RecentlyAddedState addedState({
  LoadStatus status = const ReadyStatus(),
  RecentlyAddedContent? content,
  LoadStatus moreStatus = const ReadyStatus(),
  int? count = 23,
  bool isDownloadedOnly = false,
  bool canPlay = true,
  String? playOffReason,
  bool isBusy = false,
  SyncLine syncLine = const NoSyncLine(),
  bool canRefresh = true,
}) => RecentlyAddedState(
  status: status,
  content: content ?? overviewOf(),
  moreStatus: moreStatus,
  count: count,
  isDownloadedOnly: isDownloadedOnly,
  canPlay: canPlay,
  playOffReason: playOffReason,
  isBusy: isBusy,
  syncLine: syncLine,
  canRefresh: canRefresh,
);

/// The page on All, or on [tab], while it has no rows.
RecentlyAddedState withoutRows(
  LoadStatus status, {
  MediaKind? tab,
  bool isDownloadedOnly = false,
}) => addedState(
  status: status,
  content: tab == null
      ? overviewOf(artists: [], albums: [], singles: [], tracks: [])
      : listOf(tab, rows: []),
  count: status is EmptyStatus ? 0 : null,
  isDownloadedOnly: isDownloadedOnly,
  canPlay: false,
);

/// Gives the page [state] and has its commands recorded in [commands].
List<Override> addedFakes(
  RecentlyAddedState state, {
  RecentlyAddedCommands? commands,
}) => [
  recentlyAddedStateProvider(shownPage).overrideWithBuild((_, _) => state),
  recentlyAddedCommandsProvider(
    shownPage,
  ).overrideWithValue(commands ?? FakeRecentlyAddedCommands()),
];

/// Shows the page in [window], in the dark theme and with covers that never
/// arrive, and returns what records its commands.
Future<FakeRecentlyAddedCommands> showAdded(
  WidgetTester tester,
  RecentlyAddedState state, {
  required Size window,
}) async {
  final commands = FakeRecentlyAddedCommands();
  await showOnAddedStage(
    tester,
    const RecentlyAddedPage(),
    window: window,
    overrides: addedFakes(state, commands: commands),
  );
  return commands;
}

/// Gives the page on the screen another [state].
Future<void> changeAdded(WidgetTester tester, RecentlyAddedState state) async {
  ProviderScope.containerOf(
    tester.element(find.byType(RecentlyAddedPage)),
  ).read(recentlyAddedStateProvider(shownPage).notifier).state = state;
  await tester.pump();
  await tester.pump();
}

/// Shows [child] as large as [window], in the place of the page.
Future<void> showOnAddedStage(
  WidgetTester tester,
  Widget child, {
  required Size window,
  List<Override> overrides = const [],
}) async {
  await pumpApp(
    tester,
    PageFrameScope(
      bell: window.width < 1000 ? const SampleBell(count: 3) : null,
      child: child,
    ),
    surface: window,
    overrides: overrides,
    wrap: (page, overrides) => ProviderScope(
      key: UniqueKey(),
      overrides: overrides,
      child: CoverScope(
        covers: FakeCovers(),
        offline: TestOffline(false),
        child: osmlApp(.dark, page),
      ),
    ),
  );
  await tester.pump();
}

/// The row, card or tile of the item [id] in the list of [kind].
Finder addedRowOf(MediaKind kind, String id) =>
    find.byKey(RecentlyAddedPage.rowKey(kind, id));

final _app = find.byType(WidgetsApp);

/// The places of the lines that read [text], from the top.
List<Rect> linesReading(WidgetTester tester, String text) => [
  for (final line in linesOf(tester, _app))
    if (line.text == text) line.rect,
];

/// What [part] types, each line on its own.
List<String> wordsIn(WidgetTester tester, Finder part) => [
  for (final line in linesOf(tester, part)) line.text,
];

/// Where the buttons in sight that are spoken as [name] take a press.
List<Rect> buttonsReading(WidgetTester tester, String name) => [
  for (final target in targetsOf(tester, _app))
    if (target.name == 'button $name') target.rect,
];

/// Presses the button that is spoken as [name], also one that is off.
Future<void> pressButton(WidgetTester tester, String name) async {
  await tester.tapAt(buttonsReading(tester, name).first.center);
  await tester.pump();
}

/// Scrolls the page to [offset].
Future<void> scrollAddedTo(WidgetTester tester, double offset) async {
  tester
      .stateList<ScrollableState>(find.byType(Scrollable))
      .map((scrollable) => scrollable.position)
      // The tabs and the shelves scroll sideways.
      .firstWhere((position) => position.axis == .vertical)
      .jumpTo(offset);
  await tester.pump();
  await tester.pump();
}
