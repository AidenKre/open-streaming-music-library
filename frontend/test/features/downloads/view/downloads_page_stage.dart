import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/downloads/downloads.dart';
import 'package:frontend/features/downloads/downloads_viewmodel.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/downloads_usage.dart';
import 'package:frontend/ui/common/job_row.dart';
import 'package:frontend/ui/design/touch_target.dart';

import '../../../helpers/fake_covers.dart';
import '../../../helpers/osml_app.dart';
import '../../../helpers/pump_app.dart';
import '../../../helpers/test_offline.dart';
import '../../../ui/common/cover_stage.dart' show CoverScope;
import '../../../ui/design/buttons.dart' show buttonNamed;
import '../../../ui/design/print_piece.dart' show linesOf;
import '../fake_downloads_commands.dart';

export '../../../ui/design/page_stage.dart' show compactWindow, wideWindow;

/// A sentence of the server that has more words than any row has room for.
const longSentence =
    "The server doesn't have permission to read this music. The server's "
    'admin needs to fix it.';

const generalSentence = "Couldn't download this track.";

/// Cover 4 is that of the album of the approved tracks by Lantern Coast.
ActiveDownloadRow activeRow(
  String id,
  String title, {
  String? artist = 'Lantern Coast',
  String quality = '192 kbps',
  double? progress,
  int? bytes,
}) => ActiveDownloadRow(
  id: id,
  title: title,
  artist: artist,
  coverArtId: 4,
  quality: quality,
  unplayableCodec: null,
  progress: progress,
  expectedBytes: bytes,
);

QueuedTrackRow queuedRow(
  String id,
  String title, {
  String quality = '192 kbps',
  String? codec,
  int? bytes,
}) => QueuedTrackRow(
  id: id,
  title: title,
  artist: 'Lantern Coast',
  coverArtId: 4,
  quality: quality,
  unplayableCodec: codec,
  expectedBytes: bytes,
);

SavedDownloadRow savedRow(
  String id,
  String title, {
  String? artist = 'Mira Velde',
  int cover = 0,
  String? codec,
  required int bytes,
}) => SavedDownloadRow(
  id: id,
  title: title,
  artist: artist,
  coverArtId: cover,
  quality: '192 kbps',
  unplayableCodec: codec,
  bytes: bytes,
);

FailedDownloadRow failedRow({
  String message = generalSentence,
  bool offersTryAgain = true,
}) => FailedDownloadRow(
  id: 'p8',
  title: 'Winter Road',
  artist: 'Lantern Coast',
  coverArtId: 4,
  quality: '192 kbps',
  unplayableCodec: null,
  message: message,
  offersTryAgain: offersTryAgain,
);

// The rows of the approved pages.
final approvedActive = [
  activeRow('p2', 'Hollow Season', progress: 0.6, bytes: 5640000),
  activeRow('p3', 'Orchard Rain', progress: 0.9, bytes: 6288000),
  activeRow('p4', 'Still Shore', progress: 0.25, bytes: 4656000),
];
final approvedQueued = <QueuedDownloadRow>[
  const QueuedAlbumRow(
    albumId: 2,
    title: 'Paper Hearts',
    coverArtId: 1,
    queuedCount: 6,
    trackCount: 9,
    quality: '192 kbps',
    unplayableCodec: null,
    expectedBytes: 32088000,
  ),
  queuedRow('p5', 'Open Signal', bytes: 5928000),
  queuedRow('p7', 'Late Moon', bytes: 4392000),
];
final approvedSaved = [
  savedRow('s4', 'Soft Moon', bytes: 5184000),
  savedRow('s6', 'Second Sky', bytes: 6984000),
  savedRow('s7', 'Amber Garden', bytes: 4920000),
  savedRow('h3', 'Slow Light', cover: 1, bytes: 4800000),
  savedRow('h6', 'Lantern Gate', cover: 1, bytes: 4536000),
  savedRow('h9', 'Low Bridge', cover: 1, bytes: 4272000),
];
final approvedFinished = <FinishedDownloadRow>[
  ...approvedSaved.take(3),
  failedRow(),
  ...approvedSaved.skip(3),
];

/// The page with these lists, or with the message of an empty one.
DownloadsState downloadsState({
  bool isOffline = false,
  bool isWaitingForServer = false,
  List<ActiveDownloadRow> active = const [],
  List<QueuedDownloadRow> queued = const [],
  List<FinishedDownloadRow> finished = const [],
  List<ChangedDownloadRow> changed = const [],
  List<DamagedDownloadRow> damaged = const [],
  DownloadsUsage? usage,
  int? volumeBytes,
}) => DownloadsState(
  status: active.isEmpty && queued.isEmpty && finished.isEmpty
      ? const EmptyStatus(message: noDownloadsMessage)
      : const ReadyStatus(),
  isOffline: isOffline,
  isWaitingForServer: isWaitingForServer,
  quality: '192 kbps',
  active: active,
  queued: queued,
  finished: finished,
  changed: changed,
  damaged: damaged,
  usage: usage,
  volumeBytes: volumeBytes,
);

/// The state of the approved pages.
final approvedDownloads = downloadsState(
  active: approvedActive,
  queued: approvedQueued,
  finished: approvedFinished,
);

/// [approvedDownloads] as they are offline, where nothing can be tried again.
final offlineDownloads = downloadsState(
  isOffline: true,
  active: approvedActive,
  queued: approvedQueued,
  finished: [...approvedSaved.take(3), failedRow(offersTryAgain: false)],
);

/// Gives the page [state] and has its commands recorded in [commands].
List<Override> downloadsFakes(
  DownloadsState state, {
  DownloadsCommands? commands,
}) => [
  downloadsStateProvider.overrideWithBuild((_, _) => state),
  downloadsCommandsProvider.overrideWithValue(
    commands ?? FakeDownloadsCommands(),
  ),
];

/// Shows the page alone, in a window [width] wide and as high as all its rows
/// need, over [overrides].
Future<void> pumpDownloads(
  WidgetTester tester, {
  required double width,
  required List<Override> overrides,
}) => pumpApp(
  tester,
  const DownloadsPage(),
  surface: Size(width, 2400),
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

/// Shows the page in [state], and returns what records its commands.
Future<FakeDownloadsCommands> showDownloads(
  WidgetTester tester,
  DownloadsState state, {
  required double width,
}) async {
  final commands = FakeDownloadsCommands();
  await pumpDownloads(
    tester,
    width: width,
    overrides: downloadsFakes(state, commands: commands),
  );
  await tester.pump();
  return commands;
}

/// Gives the page on the screen another [state].
Future<void> changeDownloads(WidgetTester tester, DownloadsState state) async {
  ProviderScope.containerOf(
    tester.element(find.byType(DownloadsPage)),
  ).read(downloadsStateProvider.notifier).state = state;
  await tester.pump();
}

/// Gives the [button] the keyboard focus.
Future<void> focusButton(WidgetTester tester, Finder button) async {
  final target = find.descendant(
    of: button,
    matching: find.byType(TouchTarget),
  );
  Focus.of(tester.element(target)).requestFocus();
  await tester.pump();
  expect(focusedIn(button), findsOneWidget);
}

/// [whole], if the keyboard focus is on a part of it.
Finder focusedIn(Finder whole) => find.ancestor(
  of: find.byElementPredicate(
    (element) => element == FocusManager.instance.primaryFocus?.context,
  ),
  matching: whole,
);

/// The lines of text of the page, from the corner of it.
List<({String text, Rect rect})> downloadsLines(WidgetTester tester) =>
    linesOf(tester, find.byType(DownloadsPage));

/// The headings of the lists on the page.
List<String> headingsOn(WidgetTester tester) => [
  for (final line in downloadsLines(tester))
    if (const {'ACTIVE', 'QUEUED', 'FINISHED'}.contains(line.text)) line.text,
];

/// The line under the title, its facts one space apart from their dots.
String numbersOn(WidgetTester tester) => downloadsLines(tester)
    .map((line) => line.text)
    .singleWhere(RegExp(r'^\d+ active').hasMatch)
    .replaceAll(RegExp(' +'), ' ');

/// The row of the download called [title].
Finder downloadRow(String title) => find.byWidgetPredicate(
  (widget) => widget is JobRow && widget.title == title,
  description: 'the row of $title',
);

/// The button [label] in the row of the download called [title].
Finder downloadButton(String title, String label) =>
    find.descendant(of: downloadRow(title), matching: buttonNamed(label));
