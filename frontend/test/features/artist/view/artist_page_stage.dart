import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/artist/artist.dart';
import 'package:frontend/features/artist/artist_viewmodel.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/app/sync_line.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/models/library_sort.dart';
import 'package:frontend/models/ui/artist_facts.dart';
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
import '../fake_artist_commands.dart';

export '../../../ui/design/page_stage.dart' show compactWindow, wideWindow;

/// The artist whose page the tests show.
const shownArtist = ArtistScope(artistId: 1);

LibraryAlbumRow albumRow(
  String id,
  String title, {
  int? cover,
  int? year = 2020,
  int? tracks = 9,
  bool canPlay = true,
  bool isPlaying = false,
  bool isSaved = false,
}) => LibraryAlbumRow(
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
  artist: 'Mira Velde',
  year: year,
);

/// A track, or without an [album] a single.
LibraryTrackRow trackRow(
  String id,
  String title, {
  int? cover,
  String artist = 'Mira Velde',
  String? album,
  int? year = 2021,
  Duration? length = const Duration(minutes: 3, seconds: 7),
  bool canPlay = true,
  bool isPlaying = false,
  bool isSaved = false,
  bool offersDownload = false,
}) => LibraryTrackRow(
  id: id,
  coverArtId: cover,
  canPlay: canPlay,
  isPlaying: isPlaying,
  title: title,
  artist: artist,
  album: album,
  year: year,
  length: length,
  download: isSaved
      ? const DownloadSaved(quality: 'Original')
      : const NotDownloaded(),
  offersDownload: offersDownload,
  unsupportedCodec: null,
  isConverting: false,
);

/// Rows whose ids sort the other way round than they stand.
final twoAlbums = [albumRow('b', 'Air'), albumRow('a', 'Birch')];
final twoSingles = [trackRow('s2', 'Hail'), trackRow('s1', 'Ivy')];
final twoTracks = [
  trackRow('t2', 'Moss', album: 'Air'),
  trackRow('t1', 'Reed', album: 'Birch'),
];

ArtistHeader artistHeader({
  int albums = 5,
  int singles = 7,
  int tracks = 56,
  double? seconds = 12120,
}) => ArtistHeader(
  name: 'Mira Velde',
  coverArtId: null,
  facts: ArtistFacts(
    albumCount: albums,
    singleCount: singles,
    trackCount: tracks,
    duration: seconds,
    coverArtIds: const [],
  ),
);

ArtistOverview overviewOf({
  List<LibraryAlbumRow>? albums,
  List<LibraryTrackRow>? singles,
  List<LibraryTrackRow>? tracks,
}) => ArtistOverview(
  albums: albums ?? twoAlbums,
  singles: singles ?? twoSingles,
  tracks: tracks ?? twoTracks,
);

ArtistFullList fullList(
  ArtistSection section, {
  LibrarySort? sort,
  List<LibraryRow>? rows,
  LoadStatus moreStatus = const ReadyStatus(),
}) => ArtistFullList(
  section: section,
  sort: sort ?? section.firstSort,
  rows:
      rows ??
      switch (section) {
        .albums => twoAlbums,
        .singles => twoSingles,
        .tracks => twoTracks,
      },
  moreStatus: moreStatus,
);

/// The page of an artist with everything there is but for what is given.
ArtistState artistState({
  LoadStatus status = const ReadyStatus(),
  String tabName = 'Library',
  SyncLine syncLine = const NoSyncLine(),
  ArtistHeader? header,
  ArtistContent? content,
  bool isOffline = false,
  bool alwaysShowsRowMenu = false,
  bool canPlay = true,
  String? playOffReason,
  bool isPlaybackOn = false,
  bool isBusy = false,
}) => ArtistState(
  status: status,
  tabName: tabName,
  syncLine: syncLine,
  header: header ?? artistHeader(),
  content: content ?? overviewOf(),
  isOffline: isOffline,
  alwaysShowsRowMenu: alwaysShowsRowMenu,
  canPlay: canPlay,
  playOffReason: playOffReason,
  isPlaybackOn: isPlaybackOn,
  isBusy: isBusy,
);

/// The page while there is nothing of the artist to show.
ArtistState withoutArtist(LoadStatus status) => ArtistState(
  status: status,
  tabName: 'Library',
  syncLine: const NoSyncLine(),
  header: null,
  content: overviewOf(albums: [], singles: [], tracks: []),
  isOffline: false,
  alwaysShowsRowMenu: false,
  canPlay: false,
  playOffReason: null,
  isPlaybackOn: false,
  isBusy: false,
);

/// Gives the page [state] and has its commands recorded in [commands].
List<Override> artistFakes(ArtistState state, {ArtistCommands? commands}) => [
  artistStateProvider(shownArtist).overrideWithBuild((_, _) => state),
  artistCommandsProvider(
    shownArtist,
  ).overrideWithValue(commands ?? FakeArtistCommands()),
];

/// Shows the page in [window], in the dark theme and with covers that never
/// arrive, and returns what records its commands.
Future<FakeArtistCommands> showArtist(
  WidgetTester tester,
  ArtistState state, {
  required Size window,
}) async {
  final commands = FakeArtistCommands();
  await showOnArtistStage(
    tester,
    const ArtistPage(artist: shownArtist),
    window: window,
    overrides: artistFakes(state, commands: commands),
  );
  return commands;
}

/// Shows [child] as large as [window], in the place of the page.
Future<void> showOnArtistStage(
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
        // The frame of the app is what turns Escape into a way back.
        child: CallbackShortcuts(
          bindings: {
            const SingleActivator(LogicalKeyboardKey.escape): () => tester
                .state<NavigatorState>(find.byType(Navigator))
                .maybePop()
                .ignore(),
          },
          child: osmlApp(.dark, page),
        ),
      ),
    ),
  );
  await tester.pump();
}

/// Gives the page on the screen another [state].
Future<void> changeArtist(WidgetTester tester, ArtistState state) async {
  giveArtist(tester, state);
  await tester.pump();
  await tester.pump();
}

void giveArtist(WidgetTester tester, ArtistState state) =>
    ProviderScope.containerOf(
      tester.element(find.byType(ArtistPage)),
    ).read(artistStateProvider(shownArtist).notifier).state = state;

/// The row or card of the item [id] in [section].
Finder artistRowOf(ArtistSection section, String id) =>
    find.byKey(ArtistPage.rowKey(section, id));

final _page = find.byType(ArtistPage);

/// The places of the lines on the page that read [text], from the top.
List<Rect> linesOfPage(WidgetTester tester, String text) => [
  for (final line in linesOf(tester, _page))
    if (line.text == text) line.rect,
];

/// All lines of the page.
List<String> wordsOfPage(WidgetTester tester) => [
  for (final line in linesOf(tester, _page)) line.text,
];

/// Where the buttons in sight that are spoken as [name] take a press.
List<Rect> buttonsOfPage(WidgetTester tester, String name) => [
  for (final target in targetsOf(tester, _page))
    if (target.name == 'button $name') target.rect,
];

/// Presses the button that is spoken as [name], also one that is off.
Future<void> pressOnPage(WidgetTester tester, String name) async {
  await tester.tapAt(buttonsOfPage(tester, name).first.center);
  await tester.pump();
}

ScrollPosition artistScroll(WidgetTester tester) => tester
    .stateList<ScrollableState>(find.byType(Scrollable))
    .map((scrollable) => scrollable.position)
    // The shelves scroll sideways.
    .firstWhere((position) => position.axis == .vertical);

Future<void> scrollArtistTo(WidgetTester tester, double offset) async {
  artistScroll(tester).jumpTo(offset);
  await tester.pump();
  await tester.pump();
}
