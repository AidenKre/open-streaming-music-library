import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/settings/settings.dart';
import 'package:frontend/features/settings/settings_viewmodel.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/navigation.dart';
import 'package:frontend/models/downloads_usage.dart';

import '../../../helpers/app_fonts.dart';
import '../../../ui/shell/sample_app_frame.dart';
import 'sync_storage_stage.dart';

void main() {
  setUpAll(loadAppFonts);

  _approvedTests();
  _stateTests();
}

/// Draws the page with [state] at both sizes of the approved pages, as
/// `sync_storage_<name>_<width>w_1x.png`, scrolled down by [scrolledBy].
Future<void> _draw(
  WidgetTester tester,
  SyncStorageState state, {
  required String name,
  double scrolledBy = 0,
  required void Function(Size window) expectDrawn,
}) => drawInSampleFrame(
  tester,
  const SyncStoragePage(),
  page: 'sync_storage',
  name: name,
  overrides: syncStorageFakes(state),
  prepare: (_) async {
    // A wide frame marks Settings then, and a compact one no tab.
    ProviderScope.containerOf(
        tester.element(find.byType(SyncStoragePage)),
      ).read(navigationCommandsProvider)
      ..open(const OpenSettings(), tab: .library)
      ..open(const OpenSyncDiagnostics());
    await tester.pump();
    if (scrolledBy > 0) {
      await tester.drag(find.byType(Scrollable).first, Offset(0, -scrolledBy));
      await tester.pump();
    }
  },
  expectDrawn: expectDrawn,
);

// Compact, the two sentences stand between the parts and Storage, which the
// approved picture does not have.
const _phoneTexts = {
  'History sync': Offset(18, 145),
  'Sign-in storage': Offset(18, 211),
  'storage.': Offset(18, 250),
  'Uploads': Offset(18, 295),
  '1 ready for review': Offset(18, 334),
  'Storage cleanup': Offset(18, 379),
};

const _phoneButtons = {
  'Open History sync': Rect.fromLTWH(300, 142, 76, 44),
  'Open Sign-in storage': Rect.fromLTWH(300, 208, 76, 44),
  'Open Uploads': Rect.fromLTWH(300, 292, 76, 44),
  'Open Storage cleanup': Rect.fromLTWH(300, 376, 76, 44),
};

const _wideTexts = {
  'History sync': Offset(48, 193),
  'Up to date': Offset(48, 214),
  'Sign-in storage': Offset(48, 257),
  'Uploads': Offset(48, 321),
  'Storage cleanup': Offset(48, 385),
  'local reset removes them.': Offset(50, 479),
  uploadsSentence: Offset(50, 518),
  'RECENT SYNC': Offset(50, 552),
  'Library': Offset(50, 594),
  '3 Dec 2026, 6:04 PM  ·  219 tracks': Offset(394, 594),
  'Listening history': Offset(50, 638),
  'Downloads checked': Offset(50, 682),
  'STORAGE': Offset(782, 190),
  'On this device': Offset(784, 234),
  '352 MB of 32 GB': Offset(1081, 236),
  '70 tracks downloaded at 192 kbps': Offset(784, 288),
  'Server': Offset(784, 330),
  'music.example.net': Offset(1063, 330),
  'Downloads': Offset(784, 374),
  '70 tracks': Offset(1135, 374),
  'DOWNLOADED, BY ALBUM': Offset(782, 420),
  'Largest first': Offset(1112, 420),
  'Low Tide Hymns': Offset(784, 458),
  '4 tracks  ·  25 MB': Offset(1054, 458),
  'Salt and Signal': Offset(784, 502),
  'Ferry Songs': Offset(784, 634),
  '18 more albums': Offset(786, 672),
};

const _wideButtons = {
  'Open History sync': Rect.fromLTWH(632.4, 190, 67.6, 44),
  'Open Sign-in storage': Rect.fromLTWH(632.4, 254, 67.6, 44),
  'Open Uploads': Rect.fromLTWH(632.4, 318, 67.6, 44),
  'Open Storage cleanup': Rect.fromLTWH(632.4, 382, 67.6, 44),
};

void _approvedTests() {
  testWidgets('the page stands where the approved ones have it', (
    tester,
  ) async {
    await _draw(
      tester,
      syncStorageState(),
      name: 'ready',
      expectDrawn: (window) {
        final isWide = window.width == 1280;
        expectTextsAt(tester, isWide ? _wideTexts : _phoneTexts);
        expectButtonsAt(tester, isWide ? _wideButtons : _phoneButtons);
      },
    );
  });
}

/// The top of each of [texts], once.
List<double> _tops(WidgetTester tester, List<String> texts) => [
  for (final text in texts) linesReading(tester, text).first.top,
];

void _stateTests() {
  testWidgets('the end of the page has the last syncs and the albums', (
    tester,
  ) async {
    await _draw(
      tester,
      syncStorageState(),
      name: 'end',
      scrolledBy: 900,
      expectDrawn: (window) => expect(
        _tops(tester, ['Downloads checked', 'Ferry Songs', '18 more albums']),
        everyElement(inInclusiveRange(0, window.height)),
      ),
    );
  });

  testWidgets('each part has its problem, with one sync, two albums and no '
      'total', (tester) async {
    await _draw(
      tester,
      syncStorageState(
        parts: troubledParts(),
        recentSyncs: approvedRecentSyncs.sublist(0, 1),
        libraryProblem: "Couldn't sync your library.",
        usage: const DownloadsUsage(
          trackCount: 6,
          bytes: 31000000,
          quality: null,
        ),
        volumeBytes: null,
        albums: () => twoAlbums,
      ),
      name: 'problems',
      expectDrawn: (_) {
        expect(
          linesReading(tester, '1 conflict needs your choice'),
          isNotEmpty,
        );
        expect(linesReading(tester, 'Listening history'), isEmpty);
      },
    );
  });

  testWidgets('the history sync is open with its problems and a conflict', (
    tester,
  ) async {
    await _draw(
      tester,
      syncStorageState(parts: troubledParts(open: {.history})),
      name: 'history_open',
      expectDrawn: (_) {
        final tops = _tops(tester, [
          'History sync',
          'Waiting to upload',
          'Last sync failed',
        ]);
        expect(tops, [...tops]..sort());
      },
    );
  });

  testWidgets('the other parts are open with their problems', (tester) async {
    await _draw(
      tester,
      syncStorageState(
        parts: troubledParts(open: {.signIn, .uploads, .cleanup}),
      ),
      name: 'others_open',
      expectDrawn: (_) =>
          expect(linesReading(tester, 'Need your attention'), isNotEmpty),
    );
  });

  testWidgets('all parts are open without a problem, before the first sync and '
      'without downloads', (tester) async {
    await _draw(
      tester,
      syncStorageState(
        parts: fineParts(open: {...SyncPart.values}),
        recentSyncs: [],
        usage: const DownloadsUsage(trackCount: 0, bytes: 0, quality: null),
        albums: () => null,
      ),
      name: 'fine_open',
      expectDrawn: (_) {
        expect(linesReading(tester, 'Secure storage'), isNotEmpty);
        expect(linesReading(tester, 'RECENT SYNC'), isEmpty);
      },
    );
  });
}
