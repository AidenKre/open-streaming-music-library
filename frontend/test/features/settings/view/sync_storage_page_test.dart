import 'package:flutter/widgets.dart' show Rect;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/settings/settings_viewmodel.dart';
import 'package:frontend/models/downloads_usage.dart';
import 'package:frontend/ui/design/progress_bar.dart';

import '../../../helpers/app_fonts.dart';
import '../../../ui/design/buttons.dart' show buttonNamed;
import 'sync_storage_stage.dart';

void main() {
  setUpAll(loadAppFonts);

  _commandTests();
  _detailsTests();
  _columnTests();
  _absenceTests();
  _storageTests();
  _earlierSignInTests();
}

void _commandTests() {
  for (final width in [390.0, 1280.0]) {
    testWidgets('at ${width.round()} px every button sends the command of its '
        'own part, once', (tester) async {
      final commands = await showSyncStorage(
        tester,
        syncStorageState(parts: troubledParts(open: {.history})),
        width: width,
      );
      for (final (button, call) in [
        ('Close History sync', 'toggle history'),
        ('Open Sign-in storage', 'toggle signIn'),
        ('Open Uploads', 'toggle uploads'),
        ('Open Storage cleanup', 'toggle cleanup'),
        ('Retry the history sync', 'retry'),
        ("Keep the server's version", 'keep mine'),
        ('Open Downloaded', 'open downloaded'),
      ]) {
        commands.calls.clear();
        await tester.tap(find.bySemanticsLabel(button));
        await tester.pump();
        expect(commands.calls, [call]);
      }
    });
  }
}

void _detailsTests() {
  testWidgets('only an open part shows its lines, right under it, with both '
      'copies of a conflict', (tester) async {
    await showSyncStorage(
      tester,
      syncStorageState(parts: troubledParts(open: {.history})),
      width: 390,
    );
    final words = wordsOn(tester);
    for (final text in const [
      'Waiting to upload 1,203',
      'Listens waiting to be saved 4',
      'Last sync failed',
      'A listen could not be saved',
      'about the last 5 seconds',
      'This device',
      'play · track · Ember — Ann',
      'Occurred: 3 Dec 2026, 6:04 PM',
      '30.5 s played · track length: unknown',
      'Server',
      'Occurred: 3 Dec 2026, 6:05 PM',
      'unknown time played · track length: 100 s',
    ]) {
      expect(words, contains(text));
    }
    expect(words, isNot(contains('Stored in')));
    expect(words, isNot(contains('Files still to delete')));
    expect(
      words.indexOf('Waiting to upload'),
      lessThan(words.indexOf('Sign-in storage')),
    );
  });

  testWidgets('Retry that is off says why and does nothing', (tester) async {
    final commands = await showSyncStorage(
      tester,
      syncStorageState(
        parts: [
          SyncPartState(
            .history,
            isOpen: true,
            details: SyncPartDetails(
              offersRetry: true,
              retryOffReason: 'Unavailable while offline',
            ),
          ),
        ],
      ),
      width: 390,
    );
    expect(wordsOn(tester), contains('Unavailable while offline'));
    await tester.tap(buttonNamed('Retry'), warnIfMissed: false);
    expect(commands.calls, isEmpty);
  });

  testWidgets('a library that could not be synced says why above the last '
      'syncs, also when there are none', (tester) async {
    for (final syncs in [approvedRecentSyncs, <LabelledFacts>[]]) {
      await showSyncStorage(
        tester,
        syncStorageState(
          recentSyncs: syncs,
          libraryProblem: 'The music folder is missing.',
        ),
        width: 390,
      );
      expect(
        wordsOn(tester),
        matches(RegExp('RECENT SYNC .*The music folder is missing.')),
      );
    }
  });

  testWidgets('a part that is not known has no button to open it', (
    tester,
  ) async {
    await showSyncStorage(
      tester,
      syncStorageState(
        parts: [for (final part in SyncPart.values) SyncPartState(part)],
      ),
      width: 390,
    );
    expect(wordsOn(tester), contains('Storage cleanup'));
    expect(buttonNamed('Open'), findsNothing);
  });
}

void _columnTests() {
  testWidgets('a wide page has the storage and the albums right of the parts '
      'and the last syncs, a narrow one has all below each other', (
    tester,
  ) async {
    Rect lineOf(String text) => syncStorageLines(
      tester,
    ).firstWhere((line) => line.text.startsWith(text)).rect;

    await showSyncStorage(tester, syncStorageState(), width: 390);
    final tops = [
      for (final text in const [
        'History sync',
        'Storage cleanup',
        'Downloaded files that',
        'STORAGE',
        'RECENT SYNC',
        'DOWNLOADED, BY',
      ])
        lineOf(text).top,
    ];
    expect(tops, [...tops]..sort());
    expect(tops.toSet(), hasLength(tops.length));

    await showSyncStorage(tester, syncStorageState(), width: 1280);
    expect(
      lineOf('RECENT SYNC').top,
      greaterThan(lineOf('Downloaded files that').top),
    );
    expect(lineOf('STORAGE').top, lessThan(lineOf('Sign-in storage').top));
    expect(
      lineOf('DOWNLOADED, BY').top,
      greaterThan(lineOf('On this device').top),
    );
    expect(lineOf('STORAGE').left, greaterThan(700));
    expect(lineOf('DOWNLOADED, BY').left, lineOf('STORAGE').left);
  });
}

void _absenceTests() {
  testWidgets('without a time of a sync and without downloads their headings '
      'go too, and five albums say nothing of more', (tester) async {
    await showSyncStorage(
      tester,
      syncStorageState(recentSyncs: [], albums: () => null),
      width: 390,
    );
    var words = wordsOn(tester);
    expect(words, contains('STORAGE'));
    expect(words, isNot(contains('RECENT SYNC')));
    expect(words, isNot(contains('BY ALBUM')));
    expect(words, isNot(contains('Largest first')));
    expect(words, isNot(contains('Open Downloaded')));

    for (final (more, line) in const [
      (0, null),
      (1, '1 more album'),
      (1200, '1,200 more albums'),
    ]) {
      await showSyncStorage(
        tester,
        syncStorageState(
          albums: () => LargestAlbums(approvedAlbums.albums, moreCount: more),
        ),
        width: 390,
      );
      words = wordsOn(tester);
      expect(words, contains('Ferry Songs 4 tracks · 20 MB'));
      expect(words, contains('Open Downloaded'));
      expect(
        words,
        line == null ? isNot(contains('more album')) : contains(line),
      );
    }
  });
}

void _storageTests() {
  testWidgets('the storage leaves out what is not known: the total with the '
      'bar, the size, the quality, and all of the downloads', (tester) async {
    DownloadsUsage usage(int tracks, int? bytes, String? quality) =>
        DownloadsUsage(trackCount: tracks, bytes: bytes, quality: quality);
    const server = 'Server music.example.net';
    for (final (DownloadsUsage? usage, int? volume, String shown, double? share)
        in [
          (
            approvedUsage,
            32000000000,
            'On this device 352 MB of 32 GB 70 tracks downloaded at 192 kbps '
                '$server Downloads 70 tracks',
            0.011,
          ),
          (
            approvedUsage,
            null,
            'On this device 352 MB 70 tracks downloaded at 192 kbps '
                '$server Downloads 70 tracks',
            null,
          ),
          (
            usage(70, null, '192'),
            32000000000,
            'On this device 70 tracks downloaded at 192 kbps '
                '$server Downloads 70 tracks',
            null,
          ),
          (
            usage(1, 5000000, null),
            32000000000,
            'On this device 5.0 MB of 32 GB 1 track downloaded '
                '$server Downloads 1 track',
            0.00015625,
          ),
          (
            usage(0, 0, null),
            32000000000,
            'On this device 0 bytes of 32 GB $server Downloads 0 tracks',
            0,
          ),
          (null, 32000000000, server, null),
        ]) {
      await showSyncStorage(
        tester,
        syncStorageState(
          usage: usage,
          volumeBytes: volume,
          recentSyncs: [],
          albums: () => null,
        ),
        width: 390,
      );
      expect(wordsOn(tester), endsWith('STORAGE $shown'));
      final bars = find.byType(ProgressBar);
      expect([
        for (final bar in tester.widgetList<ProgressBar>(bars)) bar.value,
      ], share == null ? isEmpty : [share]);
    }
  });
}

void _earlierSignInTests() {
  testWidgets('the page says what stays on this device, and nothing of an '
      'earlier sign-in or of Disconnect', (tester) async {
    await showSyncStorage(
      tester,
      syncStorageState(parts: fineParts(open: SyncPart.values.toSet())),
      width: 390,
    );
    final words = wordsOn(tester);

    expect(words, contains(cleanupSentence));
    expect(words, isNot(contains('earlier sign-in')));
    expect(words, isNot(contains('Disconnect')));
  });
}
