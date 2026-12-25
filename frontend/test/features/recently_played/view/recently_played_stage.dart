import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/recently_played/recently_played.dart';
import 'package:frontend/features/recently_played/recently_played_viewmodel.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/app/sync_line.dart';
import 'package:frontend/models/media_kind.dart';
import 'package:frontend/models/ui/library_row.dart';
import 'package:frontend/ui/design/page_frame_scope.dart';

import '../../../helpers/fake_covers.dart';
import '../../../helpers/osml_app.dart';
import '../../../helpers/pump_app.dart';
import '../../../helpers/sample_bell.dart';
import '../../../helpers/test_offline.dart';
import '../../../ui/common/cover_stage.dart' show CoverScope;
import '../../artist/view/artist_page_stage.dart' show trackRow;
import '../../library/view/library_page_stage.dart' show albumRow, artistRow;
import '../fake_recently_played_commands.dart';

export '../../../ui/design/page_stage.dart' show compactWindow, wideWindow;
export '../../artist/view/artist_page_stage.dart' show trackRow;
export '../../library/view/library_page_stage.dart' show albumRow, artistRow;

const overview = RecentlyPlayedOverview();

/// The page of everything of [kind].
RecentlyPlayedFullList fullListOf(MediaKind kind) =>
    RecentlyPlayedFullList(kind);

/// Two rows of each kind, whose ids sort the other way round. An artist and an
/// album have the same id, and a single is a track too.
Map<MediaKind, List<PlayedRow>> get twoOfEach => {
  .artists: [
    PlayedRow(artistRow('b', 'Ann'), detail: '9 plays'),
    PlayedRow(artistRow('a', 'Bo'), detail: '1 play'),
  ],
  .albums: [
    PlayedRow(albumRow('b', 'Air', artist: 'Cy'), detail: null),
    PlayedRow(albumRow('a', 'Birch', artist: 'Dee'), detail: null),
  ],
  .singles: [
    PlayedRow(trackRow('t2', 'Hail'), detail: '5:59 PM'),
    PlayedRow(trackRow('t1', 'Ivy'), detail: 'last month'),
  ],
  .tracks: [
    PlayedRow(trackRow('t3', 'Moss', album: 'Air'), detail: '6:01 PM'),
    PlayedRow(trackRow('t2', 'Hail'), detail: '5:59 PM'),
  ],
};

/// [count] rows of [kind], '`<prefix>` 1' with the id 'row 1' and so on.
List<PlayedRow> manyRows(MediaKind kind, int count, {String prefix = 'Name'}) =>
    [
      for (var number = 1; number <= count; number++)
        PlayedRow(_rowOf(kind, 'row $number', '$prefix $number'), detail: null),
    ];

LibraryRow _rowOf(MediaKind kind, String id, String name) => switch (kind) {
  .artists => artistRow(id, name),
  .albums => albumRow(id, name),
  .singles || .tracks => trackRow(id, name),
};

PlayedList playedList(
  MediaKind kind, {
  LoadStatus status = const ReadyStatus(),
  List<PlayedRow>? rows,
  ErrorStatus? failedUpdate,
  LoadStatus moreStatus = const ReadyStatus(),
}) => PlayedList(
  kind: kind,
  status: status,
  rows: rows ?? (status is ReadyStatus ? twoOfEach[kind]! : const []),
  failedUpdate: failedUpdate,
  moreStatus: moreStatus,
);

/// A place with [lists] and everything there is but for what is given.
RecentlyPlayedState playedState(
  List<PlayedList> lists, {
  bool isDownloadedOnly = false,
  bool alwaysShowsRowMenu = false,
  bool canPlay = true,
  String? playOffReason,
  bool isBusy = false,
  SyncLine syncLine = const NoSyncLine(),
  bool canRefresh = true,
}) => RecentlyPlayedState(
  isDownloadedOnly: isDownloadedOnly,
  lists: lists,
  alwaysShowsRowMenu: alwaysShowsRowMenu,
  canPlay: canPlay,
  playOffReason: playOffReason,
  isBusy: isBusy,
  syncLine: syncLine,
  canRefresh: canRefresh,
);

/// [playedList] of each kind, but for those in [other].
List<PlayedList> fourLists([List<PlayedList> other = const []]) => [
  for (final kind in MediaKind.values)
    other.where((list) => list.kind == kind).firstOrNull ?? playedList(kind),
];

/// Every list of [place] in the same [status] without rows.
RecentlyPlayedState withoutRows(
  RecentlyPlayedPlace place,
  LoadStatus status, {
  bool isDownloadedOnly = false,
}) => playedState(
  [for (final kind in place.kinds) playedList(kind, status: status)],
  isDownloadedOnly: isDownloadedOnly,
  canPlay: false,
);

/// Gives [place] the [state] and has its commands recorded in [commands].
List<Override> playedFakes(
  RecentlyPlayedPlace place,
  RecentlyPlayedState state, {
  RecentlyPlayedCommands? commands,
}) => [
  recentlyPlayedStateProvider(place).overrideWithBuild((_, _) => state),
  recentlyPlayedCommandsProvider(
    place,
  ).overrideWithValue(commands ?? FakeRecentlyPlayedCommands()),
];

/// Shows the page of [place] in [window], in the dark theme and with covers
/// that never arrive, and returns what records its commands.
Future<FakeRecentlyPlayedCommands> showPlayed(
  WidgetTester tester,
  RecentlyPlayedPagePlace place,
  RecentlyPlayedState state, {
  required Size window,
}) async {
  final commands = FakeRecentlyPlayedCommands();
  await showOnPlayedStage(
    tester,
    RecentlyPlayedPage(place: place),
    window: window,
    overrides: playedFakes(place, state, commands: commands),
  );
  return commands;
}

/// Shows [child] as large as [window], in the place of the page.
Future<void> showOnPlayedStage(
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

/// Gives the page of [place] on the screen another [state].
Future<void> changePlayed(
  WidgetTester tester,
  RecentlyPlayedPlace place,
  RecentlyPlayedState state,
) async {
  ProviderScope.containerOf(
    tester.element(find.byType(RecentlyPlayedPage)),
  ).read(recentlyPlayedStateProvider(place).notifier).state = state;
  await tester.pump();
  await tester.pump();
}

/// The row or cover of the item [id] in the list of [kind].
Finder playedRowOf(MediaKind kind, String id) =>
    find.byKey(RecentlyPlayedPage.rowKey(kind, id));

/// What of [part] is in the row or cover of the item [id].
Finder inPlayedRow(MediaKind kind, String id, Finder part) =>
    find.descendant(of: playedRowOf(kind, id), matching: part);

/// In the row or cover of the item [id], where it has no button.
Offset onPlayedRow(WidgetTester tester, MediaKind kind, String id) {
  final row = tester.getRect(playedRowOf(kind, id));
  return kind == .tracks
      ? row.topLeft + const Offset(125, 14)
      : row.topCenter + const Offset(0, 35);
}

/// What a screen reader calls [label], where a press meets it.
Finder spokenPart(String label) =>
    find.bySemanticsLabel(label).hitTestable().first;

/// Brings the part called [label] onto the screen and presses it.
Future<void> pressPart(WidgetTester tester, String label) async {
  await tester.ensureVisible(find.bySemanticsLabel(label).first);
  await tester.pump();
  await tester.tap(spokenPart(label));
  await tester.pump();
}

ScrollPosition playedScroll(WidgetTester tester) => tester
    .stateList<ScrollableState>(find.byType(Scrollable))
    .map((scrollable) => scrollable.position)
    .firstWhere((position) => position.axis == .vertical);

Future<void> scrollPlayedTo(WidgetTester tester, double offset) async {
  playedScroll(tester).jumpTo(offset);
  await tester.pump();
  await tester.pump();
}

/// How far the page scrolls is only known once its last row is laid out.
Future<void> scrollPlayedToEnd(WidgetTester tester) async {
  while (playedScroll(tester).extentAfter > 0.5) {
    await scrollPlayedTo(tester, playedScroll(tester).maxScrollExtent);
  }
}

/// What the page sent, without the places of menus and the requests for more
/// rows.
List<String> sentBy(FakeRecentlyPlayedCommands commands) => [
  for (final call in commands.calls)
    if (call != 'load more') call.split(' Rect.').first,
];
