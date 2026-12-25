import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/settings/settings.dart';
import 'package:frontend/features/settings/settings_viewmodel.dart';
import 'package:frontend/models/downloads_usage.dart';

import '../../../helpers/osml_app.dart';
import '../../../helpers/pump_app.dart';
import '../../../ui/design/print_piece.dart' show linesOf;
import '../fake_sync_storage_commands.dart';

/// The downloads of the approved pages.
const approvedUsage = DownloadsUsage(
  trackCount: 70,
  bytes: 352000000,
  quality: '192',
);

const cleanupSentence =
    'Downloaded files that could not be deleted yet are retried automatically; '
    'a local reset removes them.';
const uploadsSentence =
    'Uploads from an earlier sign-in are never sent; Disconnect clears them.';

final _details = <SyncPart, SyncPartDetails>{
  .history: SyncPartDetails(
    lines: [
      LabelledFacts('Waiting to upload', const ['0']),
      LabelledFacts('Held back', const ['0']),
    ],
    explanations: const [
      'Listening time is saved as you play. If the app is closed '
          'unexpectedly, about the last 5 seconds of playback may not be '
          'counted (more if the system suspended the app).',
    ],
    offersRetry: true,
  ),
  .signIn: SyncPartDetails(
    lines: [
      LabelledFacts('Stored in', const ['Secure storage']),
    ],
  ),
  .uploads: SyncPartDetails(
    lines: [
      LabelledFacts('Waiting to send', const ['3']),
      LabelledFacts('Need your attention', const ['0']),
      LabelledFacts('Uploads being prepared', const ['0']),
      LabelledFacts('Uploads waiting for their folder', const ['0']),
      LabelledFacts('From an earlier sign-in', const ['0']),
    ],
  ),
  .cleanup: SyncPartDetails(
    lines: [
      LabelledFacts('Files still to delete', const ['0']),
    ],
  ),
};

/// The parts of the approved pages, those in [open] with their details.
List<SyncPartState> fineParts({Set<SyncPart> open = const {}}) => [
  for (final (part, summary) in const <(SyncPart, List<String>)>[
    (.history, ['Up to date']),
    (.signIn, ['Sign-in is stored in secure storage.']),
    (.uploads, ['2 uploading', '1 waiting', '1 ready for review']),
    (.cleanup, ['Nothing pending']),
  ])
    SyncPartState(
      part,
      summary: summary,
      details: _details[part],
      isOpen: open.contains(part),
    ),
];

final _troubled = <SyncPart, SyncPartDetails>{
  .history: SyncPartDetails(
    lines: [
      LabelledFacts('Waiting to upload', const ['1,203']),
      LabelledFacts('Held back', const ['2']),
      LabelledFacts('Listens waiting to be saved', const ['4']),
    ],
    failures: const ['Last sync failed', 'A listen could not be saved'],
    explanations: _details[SyncPart.history]!.explanations,
    conflicts: [
      ConflictState(
        eventUuid: 'mine',
        onThisDevice: EventCopy(
          event: const ['play', 'track', 'Ember — Ann'],
          occurredAt: '3 Dec 2026, 6:04 PM',
          lengths: const ['30.5 s played', 'track length: unknown'],
        ),
        onServer: EventCopy(
          event: const ['play', 'track', 'Ember — Ann'],
          occurredAt: '3 Dec 2026, 6:05 PM',
          lengths: const ['unknown time played', 'track length: 100 s'],
        ),
      ),
    ],
    offersRetry: true,
  ),
  .signIn: SyncPartDetails(
    lines: [
      LabelledFacts('Stored in', const ['An owner-only file']),
      LabelledFacts('Reason', const ['error -34018']),
    ],
  ),
  .uploads: SyncPartDetails(
    lines: [
      LabelledFacts('Waiting to send', const ['3']),
      LabelledFacts('Need your attention', const ['2']),
      LabelledFacts('Uploads being prepared', const ['5']),
      LabelledFacts('Uploads waiting for their folder', const ['1']),
      LabelledFacts('From an earlier sign-in', const ['4']),
    ],
  ),
  .cleanup: SyncPartDetails(
    lines: [
      LabelledFacts('Files still to delete', const ['3']),
    ],
  ),
};

/// Every part with a problem, those in [open] with their details.
List<SyncPartState> troubledParts({Set<SyncPart> open = const {}}) => [
  for (final (part, summary) in const <(SyncPart, List<String>)>[
    (.history, ['1 conflict needs your choice']),
    (
      .signIn,
      [
        'Sign-in is stored in an owner-only file because secure storage is '
            'unavailable (error -34018).',
      ],
    ),
    (.uploads, ['2 uploads need your attention']),
    (.cleanup, ['Storage cleanup pending (3)']),
  ])
    SyncPartState(
      part,
      summary: summary,
      details: _troubled[part],
      isOpen: open.contains(part),
    ),
];

final approvedRecentSyncs = [
  LabelledFacts('Library', const ['3 Dec 2026, 6:04 PM', '219 tracks']),
  LabelledFacts('Listening history', const ['3 Dec 2026, 6:04 PM', '8 sent']),
  LabelledFacts('Downloads checked', const [
    '3 Dec 2026, 5:58 PM',
    '3 changed',
  ]),
];

final approvedAlbums = LargestAlbums([
  LabelledFacts('Low Tide Hymns', const ['4 tracks', '25 MB']),
  LabelledFacts('Salt and Signal', const ['4 tracks', '22 MB']),
  LabelledFacts('White Room', const ['3 tracks', '21 MB']),
  LabelledFacts('Hollow Season', const ['3 tracks', '20 MB']),
  LabelledFacts('Ferry Songs', const ['4 tracks', '20 MB']),
], moreCount: 18);

final twoAlbums = LargestAlbums([
  LabelledFacts('Low Tide Hymns', const ['4 tracks', '25 MB']),
  LabelledFacts('Unknown album', const ['2 tracks']),
], moreCount: 0);

/// The page as approved, but for what is given.
SyncStorageState syncStorageState({
  List<SyncPartState>? parts,
  List<LabelledFacts>? recentSyncs,
  String? libraryProblem,
  DownloadsUsage? usage = approvedUsage,
  int? volumeBytes = 32000000000,
  String? serverName = 'music.example.net',
  LargestAlbums? Function()? albums,
}) => SyncStorageState(
  parts: parts ?? fineParts(),
  recentSyncs: recentSyncs ?? approvedRecentSyncs,
  libraryProblem: libraryProblem,
  usage: usage,
  volumeBytes: volumeBytes,
  serverName: serverName,
  largestAlbums: albums == null ? approvedAlbums : albums(),
);

/// Gives the page [state] and has its commands recorded in [commands].
List<Override> syncStorageFakes(
  SyncStorageState state, {
  SyncStorageCommands? commands,
}) => [
  syncStorageStateProvider.overrideWithBuild((_, _) => state),
  syncStorageCommandsProvider.overrideWithValue(
    commands ?? FakeSyncStorageCommands(),
  ),
];

/// Shows the page alone with [state], in a window [width] wide and as high as
/// all of it needs. Returns what records its commands.
Future<FakeSyncStorageCommands> showSyncStorage(
  WidgetTester tester,
  SyncStorageState state, {
  required double width,
}) async {
  final commands = FakeSyncStorageCommands();
  await pumpApp(
    tester,
    const SyncStoragePage(),
    surface: Size(width, 2600),
    overrides: syncStorageFakes(state, commands: commands),
    wrap: (page, overrides) => ProviderScope(
      key: UniqueKey(),
      overrides: overrides,
      child: osmlApp(.dark, page),
    ),
  );
  await tester.pump();
  return commands;
}

/// The lines of text of the page, from the corner of it.
List<({String text, Rect rect})> syncStorageLines(WidgetTester tester) =>
    linesOf(tester, find.byType(SyncStoragePage));

/// All that the page says, in one line and with one space between two words.
String wordsOn(WidgetTester tester) => syncStorageLines(
  tester,
).map((line) => line.text).join(' ').replaceAll(RegExp(' +'), ' ');
