import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/duplicates/duplicates.dart';
import 'package:frontend/features/duplicates/duplicates_viewmodel.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/app/sync_line.dart';
import 'package:frontend/models/audio_preview.dart';
import 'package:frontend/models/duplicate_pair_status.dart';
import 'package:frontend/models/duplicates_header.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/ui/design/box.dart';

import '../../../helpers/fake_covers.dart';
import '../../../helpers/osml_app.dart';
import '../../../helpers/pump_app.dart';
import '../../../helpers/test_offline.dart';
import '../../../ui/common/cover_stage.dart' show CoverScope;
import '../../../ui/design/print_piece.dart' show linesOf, targetsOf;
import '../fake_duplicates_commands.dart';

export '../../../ui/design/page_stage.dart' show compactWindow, wideWindow;
export '../fake_duplicates_commands.dart';

/// The two copies of the approved pages.
DuplicateCopy approvedCopy(
  String id, {
  required String format,
  required String bitrate,
  required String added,
  String title = 'Glass Harbour',
  String artist = 'Halcyon Pier',
  String? fileProblem,
}) => DuplicateCopy(
  id: id,
  title: title,
  artist: artist,
  format: format,
  facts: [
    DuplicateFact(label: 'Format', value: format, isDifferent: true),
    DuplicateFact(label: 'Bitrate', value: bitrate, isDifferent: true),
    const DuplicateFact(
      label: 'Sample rate',
      value: '44.1 kHz',
      isDifferent: false,
    ),
    const DuplicateFact(label: 'Duration', value: '3:47', isDifferent: false),
    const DuplicateFact(
      label: 'Album',
      value: 'Glass Harbour',
      isDifferent: false,
    ),
    DuplicateFact(label: 'Added', value: added, isDifferent: true),
  ],
  fileProblem: fileProblem,
);

final copyA = approvedCopy(
  'a',
  format: 'FLAC',
  bitrate: '900 kbps',
  added: '3 Dec 2026',
);

final copyB = approvedCopy(
  'b',
  format: 'MP3',
  bitrate: '320 kbps',
  added: '1 Dec 2026',
);

DuplicatePair approvedPair({
  String id = 'a|b',
  DuplicateCopy? a,
  DuplicateCopy? b,
}) => DuplicatePair(
  id: id,
  badge: 'Very likely same recording',
  a: a ?? copyA,
  b: b ?? copyB,
);

/// The page with [pair], or with [status] in its place.
DuplicatesState duplicatesState({
  SyncLine syncLine = const NoSyncLine(),
  LoadStatus summaryStatus = const ReadyStatus(),
  DuplicatesHeader? header = const DuplicatesHeader(),
  DuplicatePairStatus filter = .open,
  int? openCount = 2,
  int? dismissedCount = 0,
  LoadStatus status = const ReadyStatus(),
  DuplicatePair? pair,
  bool hasPair = true,
  int? position = 1,
  bool canGoPrevious = false,
  bool canGoNext = true,
  LoadStatus moreStatus = const ReadyStatus(),
  bool isOffline = false,
}) => DuplicatesState(
  syncLine: syncLine,
  summaryStatus: summaryStatus,
  header: header,
  filter: filter,
  openCount: openCount,
  dismissedCount: dismissedCount,
  status: status,
  pair: hasPair && status is ReadyStatus ? pair ?? approvedPair() : null,
  position: hasPair && status is ReadyStatus ? position : null,
  canGoPrevious: canGoPrevious,
  canGoNext: canGoNext,
  moreStatus: moreStatus,
  isOffline: isOffline,
  areDeletionsKnown: true,
);

/// The number of the album 'Glass Harbour' among the approved covers.
const copyCover = 10;

/// The tracks of the copies where a test gives none, the same each time, as
/// the library hands them out.
final _trackA = libraryCopy('a');
final _trackB = libraryCopy('b', size: 9100000);

/// A copy as the library on this device has it, with the cover of the
/// approved pages.
TrackUI libraryCopy(String id, {int? size = 27000000, int? bitDepth = 16}) =>
    TrackUI(
      uuidId: id,
      createdAt: 0,
      lastUpdated: 0,
      revision: 1,
      title: 'Glass Harbour',
      artist: 'Halcyon Pier',
      album: 'Glass Harbour',
      year: 2018,
      duration: 227,
      bitrateKbps: null,
      sampleRateHz: null,
      channels: null,
      bitDepth: bitDepth,
      masterSizeBytes: size,
      hasAlbumArt: true,
      coverArtId: copyCover,
    );

/// What can be done with the copies 'a' and 'b'. The preview is on [previewed].
CopyActionsState copyState({
  String? previewed,
  PreviewStatus status = .playing,
  Duration position = const Duration(seconds: 91),
  TrackUI? trackA,
  TrackUI? trackB,
  bool hasTrackB = true,
  bool canPreview = true,
  bool offersDelete = true,
  bool canDelete = true,
  String? deleteStatus,
}) {
  CopyActions actions(String id, TrackUI? track) => CopyActions(
    track: track,
    preview: previewed == id
        ? PreviewState(
            source: LibraryTrackPreview(id),
            status: status,
            duration: const Duration(seconds: 227),
            position: position,
          )
        : const PreviewState(),
    canPreview: canPreview,
  );
  return CopyActionsState(
    copies: {
      'a': actions('a', trackA ?? _trackA),
      'b': actions('b', hasTrackB ? trackB ?? _trackB : null),
    },
    offersDelete: offersDelete,
    canDelete: canDelete,
    deleteStatus: deleteStatus,
  );
}

/// Gives the page these states and has its commands recorded in [commands].
List<Override> duplicatesFakes(
  DuplicatesState state,
  CopyActionsState copies, {
  FakeDuplicatesCommands? commands,
}) {
  final recorder = commands ?? FakeDuplicatesCommands();
  return [
    duplicatesStateProvider.overrideWithBuild((_, _) => state),
    duplicatesCommandsProvider.overrideWithValue(recorder),
    copyActionsStateProvider.overrideWithBuild((_, _) => copies),
    copyActionsCommandsProvider.overrideWithValue(recorder),
  ];
}

/// Shows the page alone in a window [width] wide, high enough for all of it
/// unless [height] is given.
Future<FakeDuplicatesCommands> showDuplicates(
  WidgetTester tester, {
  DuplicatesState? state,
  CopyActionsState? copies,
  required double width,
  double height = 2400,
}) async {
  final commands = FakeDuplicatesCommands();
  await pumpOverStates(
    tester,
    const DuplicatesPage(),
    surface: Size(width, height),
    overrides: duplicatesFakes(
      state ?? duplicatesState(),
      copies ?? copyState(),
      commands: commands,
    ),
  );
  return commands;
}

/// Shows [child] in a window of [surface] size over [overrides].
Future<void> pumpOverStates(
  WidgetTester tester,
  Widget child, {
  required Size surface,
  required List<Override> overrides,
}) async {
  await pumpApp(
    tester,
    child,
    surface: surface,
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

ProviderContainer _containerOf(WidgetTester tester) =>
    ProviderScope.containerOf(tester.element(find.byType(DuplicatesPage)));

/// Gives the page on the screen another [state].
Future<void> changeDuplicates(
  WidgetTester tester,
  DuplicatesState state,
) async {
  _containerOf(tester).read(duplicatesStateProvider.notifier).state = state;
  await tester.pump();
}

/// Gives the page on the screen another state of its copies.
Future<void> changeCopies(WidgetTester tester, CopyActionsState copies) async {
  _containerOf(tester).read(copyActionsStateProvider.notifier).state = copies;
  await tester.pump();
}

/// The places of the targets named [name], such as 'button Refresh', from the
/// left and then from the top.
List<Rect> placesOf(WidgetTester tester, String name) =>
    [
      for (final target in targetsOf(tester, find.byType(DuplicatesPage)))
        if (target.name == name) target.rect,
    ]..sort(
      (a, b) =>
          a.left == b.left ? a.top.compareTo(b.top) : a.left.compareTo(b.left),
    );

/// The names of all that can be pressed or dragged.
List<String> targetNames(WidgetTester tester) => [
  for (final target in targetsOf(tester, find.byType(DuplicatesPage)))
    target.name,
];

/// The lines of text of the page that read [text], from the corner of it. The
/// room around a dot is one space.
List<Rect> linesReading(WidgetTester tester, String text) => [
  for (final line in linesOf(tester, find.byType(DuplicatesPage)))
    if (line.text.replaceAll(RegExp(' +'), ' ') == text) line.rect,
];

/// The panels of the copies, A first.
Finder get copyPanels => find.descendant(
  of: find.byType(DuplicatesPage),
  matching: find.byWidgetPredicate((part) => part is Box && part.filled),
);
