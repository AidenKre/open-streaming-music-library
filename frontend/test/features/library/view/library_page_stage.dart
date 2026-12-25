import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/library/library.dart';
import 'package:frontend/features/library/library_viewmodel.dart';
import 'package:frontend/features/library/view/library_row_parts.dart';
import 'package:frontend/features/library/viewmodel/library_sorts.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/app/sync_line.dart';
import 'package:frontend/models/library_shuffle.dart';
import 'package:frontend/models/library_sort.dart';
import 'package:frontend/models/media_kind.dart';
import 'package:frontend/models/picked_items.dart';
import 'package:frontend/models/ui/artist_facts.dart';
import 'package:frontend/models/ui/collection_download.dart';
import 'package:frontend/models/ui/library_row.dart';
import 'package:frontend/ui/common/play_shuffle_row.dart';
import 'package:frontend/ui/design/layout.dart';
import 'package:frontend/ui/design/page_frame_scope.dart';
import 'package:frontend/ui/design/page_spec.dart';
import 'package:frontend/ui/design/page_template.dart';

import '../../../helpers/fake_covers.dart';
import '../../../helpers/osml_app.dart';
import '../../../helpers/pump_app.dart';
import '../../../helpers/sample_bell.dart';
import '../../../helpers/test_offline.dart';
import '../../../ui/common/cover_stage.dart' show CoverScope;
import '../fake_library_commands.dart';

export '../../../ui/design/choosing.dart' show focusedLabel;
export '../../../ui/design/page_stage.dart' show compactWindow, wideWindow;

/// The numbers of the approved pages.
const approvedCounts = {
  MediaKind.artists: 6,
  MediaKind.albums: 23,
  MediaKind.singles: 7,
  MediaKind.tracks: 219,
};

ArtistFacts factsOf({
  int albums = 1,
  int singles = 0,
  int tracks = 8,
  double? seconds = 1800,
  List<int> covers = const [],
}) => ArtistFacts(
  albumCount: albums,
  singleCount: singles,
  trackCount: tracks,
  duration: seconds,
  coverArtIds: covers,
);

/// An artist who can play, with nothing on this device.
LibraryArtistRow artistRow(
  String id,
  String name, {
  int? cover,
  bool canPlay = true,
  bool isPlaying = false,
  CollectionDownload? download = const CollectionNotDownloaded(),
  ArtistFacts? facts,
}) => LibraryArtistRow(
  id: id,
  coverArtId: cover,
  canPlay: canPlay,
  isPlaying: isPlaying,
  download: download,
  savedCounts: null,
  name: name,
  facts: facts,
);

/// An album that can play, with nothing on this device.
LibraryAlbumRow albumRow(
  String id,
  String title, {
  String? artist = 'Mira Velde',
  int? cover,
  bool canPlay = true,
  bool isPlaying = false,
  CollectionDownload? download = const CollectionNotDownloaded(),
}) => LibraryAlbumRow(
  id: id,
  coverArtId: cover,
  canPlay: canPlay,
  isPlaying: isPlaying,
  download: download,
  savedCounts: null,
  title: title,
  artist: artist,
  year: 2020,
);

/// Three artists whose ids sort the other way round.
final threeArtists = [
  artistRow('c', 'Ann', facts: factsOf()),
  artistRow('b', 'Bo', facts: factsOf()),
  artistRow('a', 'Cy', facts: factsOf()),
];

/// Three albums whose ids sort the other way round.
final threeAlbums = [
  albumRow('c', 'Air'),
  albumRow('b', 'Birch'),
  albumRow('a', 'Cedar'),
];

/// [count] rows of [tab], 'Name 1' with the id 'row 1' and so on.
List<LibraryRow> manyRows(MediaKind tab, int count) => [
  for (var number = 1; number <= count; number++)
    tab == .artists
        ? artistRow('row $number', 'Name $number', facts: factsOf())
        : albumRow('row $number', 'Name $number'),
];

/// The page on [tab] in its first order, with everything there is but for what
/// is given.
LibraryState libraryState({
  MediaKind tab = .artists,
  LibrarySort? sort,
  String searchText = '',
  bool isDownloadedOnly = false,
  Map<MediaKind, int> counts = approvedCounts,
  LoadStatus status = const ReadyStatus(),
  List<LibraryRow>? rows,
  LoadStatus moreStatus = const ReadyStatus(),
  bool alwaysShowsRowMenu = true,
  bool canPlay = true,
  String? playOffReason,
  bool isBusy = false,
  LibraryShuffle? shuffleLibrary = const LibraryShuffle(
    label: 'Shuffle library',
  ),
  SyncLine syncLine = const NoSyncLine(),
  bool canRefresh = true,
}) => LibraryState(
  tab: tab,
  sorts: tab.sorts,
  sort: sort ?? tab.firstSort,
  searchText: searchText,
  filter: .ofDownloadedOnly(isDownloadedOnly),
  counts: counts,
  status: status,
  rows:
      rows ??
      switch (tab) {
        .artists => threeArtists,
        .albums => threeAlbums,
        .singles || .tracks => const [],
      },
  moreStatus: moreStatus,
  alwaysShowsRowMenu: alwaysShowsRowMenu,
  canPlay: canPlay,
  playOffReason: playOffReason,
  isBusy: isBusy,
  shuffleLibrary: shuffleLibrary,
  syncLine: syncLine,
  canRefresh: canRefresh,
  mode: const BrowseMode(),
  selectedIds: const {},
  picked: PickedItems(counts: const {}, trackCount: 0, downloadedCount: 0),
  deleteDownloadsLabel: null,
  offersPickAction: false,
  pickedSize: null,
  badges: const {},
  onDeviceIds: const {},
  openings: 0,
);

/// The Play and Shuffle of the page. The cards of the artists have a smaller
/// pair of their own.
final pagePlayRow = find.byWidgetPredicate(
  (widget) => widget is PlayShuffleRow && widget.size == .album,
  description: 'Play and Shuffle of the page',
);

/// The page without a row on [tab].
LibraryState withoutRows(
  LoadStatus status, {
  MediaKind tab = .artists,
  String searchText = '',
  bool isDownloadedOnly = false,
  Map<MediaKind, int> counts = const {},
}) => libraryState(
  tab: tab,
  status: status,
  rows: const [],
  searchText: searchText,
  isDownloadedOnly: isDownloadedOnly,
  counts: counts,
  canPlay: false,
);

/// The numbers of a search that finds nothing.
const noCounts = {
  MediaKind.artists: 0,
  MediaKind.albums: 0,
  MediaKind.singles: 0,
  MediaKind.tracks: 0,
};

/// Gives the page [state] and has its commands recorded in [commands].
List<Override> libraryFakes(
  LibraryState state, {
  LibraryCommands? commands,
}) => [
  libraryStateProvider.overrideWithBuild((_, _) => state),
  libraryCommandsProvider.overrideWithValue(commands ?? FakeLibraryCommands()),
];

/// Shows the page alone in [window], in the dark theme and with covers that
/// never arrive, and returns what records its commands.
Future<FakeLibraryCommands> showLibrary(
  WidgetTester tester,
  LibraryState state, {
  required Size window,
  bool hasBell = true,
}) async {
  final commands = FakeLibraryCommands();
  await _show(
    tester,
    const LibraryPage(),
    window: window,
    hasBell: hasBell,
    overrides: libraryFakes(state, commands: commands),
  );
  return commands;
}

/// Shows what the page draws from [spec] in the place of the page.
Future<void> showLibraryTemplate(
  WidgetTester tester,
  PageSpec spec, {
  required Size window,
}) => _show(tester, PageTemplate(spec), window: window, hasBell: true);

/// Shows [part] at the top left of [window], as wide as that but for a margin
/// of 16 pixels. Another one takes the place of the one before in a window of
/// the same size.
Future<void> showLibraryPart(
  WidgetTester tester,
  Widget part, {
  required Size window,
}) => _show(
  tester,
  Align(
    alignment: .topLeft,
    child: OsmlLayoutBuilder(
      builder: (_, _) =>
          Padding(padding: const EdgeInsets.all(16), child: part),
    ),
  ),
  window: window,
  isKept: true,
);

/// Shows [sliver] alone on a page as large as [window]. Another one takes the
/// place of the one before, in a window of any size.
Future<void> showLibrarySliver(
  WidgetTester tester,
  Widget sliver, {
  required Size window,
}) => _show(
  tester,
  // As in the page, all of it has the layout of the window.
  OsmlLayoutBuilder(builder: (_, _) => CustomScrollView(slivers: [sliver])),
  window: window,
  isKept: true,
);

Future<void> _show(
  WidgetTester tester,
  Widget child, {
  required Size window,
  bool hasBell = false,
  bool isKept = false,
  List<Override> overrides = const [],
}) async {
  final isWide = window.width >= 1000;
  await pumpApp(
    tester,
    PageFrameScope(
      bell: hasBell && !isWide ? const SampleBell(count: 3) : null,
      child: child,
    ),
    surface: window,
    overrides: overrides,
    wrap: (page, overrides) => ProviderScope(
      key: isKept ? const ValueKey('part') : UniqueKey(),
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

/// Gives the page on the screen another [state].
Future<void> changeLibrary(WidgetTester tester, LibraryState state) async {
  ProviderScope.containerOf(
    tester.element(find.byType(LibraryPage)),
  ).read(libraryStateProvider.notifier).state = state;
  await tester.pump();
  await tester.pump();
}

/// The row or card of the item [id].
Finder libraryRowOf(String id) => find.byKey(libraryRowKey(id));

/// What of [part] is in the row or card of the item [id].
Finder inLibraryRow(String id, Finder part) =>
    find.descendant(of: libraryRowOf(id), matching: part);

/// What a screen reader calls [label], where a press meets it.
Finder spokenPart(String label) =>
    find.bySemanticsLabel(label).hitTestable().first;

ScrollPosition libraryScroll(WidgetTester tester) => tester
    .stateList<ScrollableState>(find.byType(Scrollable))
    .map((scrollable) => scrollable.position)
    // The tabs and the search field scroll sideways.
    .firstWhere((position) => position.axis == .vertical);

Future<void> scrollLibraryTo(WidgetTester tester, double offset) async {
  libraryScroll(tester).jumpTo(offset);
  await tester.pump();
  await tester.pump();
}

/// How far the page scrolls is only known once its last row is laid out.
Future<void> scrollLibraryToEnd(WidgetTester tester) async {
  while (libraryScroll(tester).extentAfter > 0.5) {
    await scrollLibraryTo(tester, libraryScroll(tester).maxScrollExtent);
  }
}

/// What the page sent, without the places of menus and the requests for more
/// rows.
List<String> sentBy(FakeLibraryCommands commands) => [
  for (final call in commands.calls)
    if (call != 'load more') call.split(' Rect.').first,
];
