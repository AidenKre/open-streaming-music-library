import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/downloads/downloads.dart';
import 'package:frontend/features/downloads/downloads_viewmodel.dart';
import 'package:frontend/models/downloads_usage.dart';
import 'package:frontend/ui/design/sheet.dart';

import '../../../helpers/app_fonts.dart';
import '../../../ui/design/buttons.dart' show buttonNamed;
import '../../../ui/shell/sample_app_frame.dart';
import 'changed_downloads_samples.dart';
import 'downloads_page_stage.dart';
import 'downloads_render_stage.dart';

/// The parts of the page about changed and damaged downloads and the room that
/// the downloads take, in the frame of the app.
void main() {
  setUpAll(loadAppFonts);

  _changedTests();
  _damagedTests();
  _usageTests();
}

/// Draws the sheet of the changed downloads over the page.
Future<void> _drawSheet(
  WidgetTester tester,
  List<ChangedDownloadRow> changed, {
  required String name,
  Future<void> Function()? prepare,
  required void Function(Size window) expectDrawn,
}) => drawDownloads(
  tester,
  downloadsState(
    active: approvedActive,
    queued: approvedQueued,
    finished: approvedFinished,
    changed: changed,
    usage: approvedUsage,
    volumeBytes: approvedVolumeBytes,
  ),
  name: name,
  prepare: () async {
    await tester.tap(buttonNamed('Review'));
    await tester.pumpAndSettle();
    await prepare?.call();
  },
  expectDrawn: expectDrawn,
);

void _changedTests() {
  testWidgets('the buttons of the changed downloads stand on the sheet where '
      'the approved pages have them', (tester) async {
    await _drawSheet(
      tester,
      approvedChanged,
      name: 'changed',
      expectDrawn: (window) => window == compactWindow
          ? _expectCompactSheet(tester)
          : _expectWideSheet(tester),
    );
  });

  testWidgets('the sheet says all that is known of a change, and which '
      'download is under way', (tester) async {
    await _drawSheet(
      tester,
      oddChanged,
      name: 'changed_details',
      expectDrawn: (_) =>
          expect(find.textContaining('Now: FLAC, 960 kbps'), findsOneWidget),
    );
  });

  testWidgets('the sheet after the last changed download is gone', (
    tester,
  ) async {
    await _drawSheet(
      tester,
      approvedChanged,
      name: 'changed_none',
      prepare: () async {
        ProviderScope.containerOf(
          tester.element(find.byType(DownloadsPage)),
        ).read(downloadsStateProvider.notifier).state = downloadsState();
        await tester.pumpAndSettle();
      },
      expectDrawn: (_) =>
          expect(find.text('Nothing to review').hitTestable(), findsOneWidget),
    );
  });
}

/// Checks that the buttons stand on the sheet where the approved page has them,
/// whose sheet is at [approved]. In the app it is in the middle of the room
/// above the bars and not of the window.
void _expectOnSheet(
  WidgetTester tester,
  Map<String, Rect> buttons, {
  required Rect approved,
}) {
  final sheet = tester.getRect(find.byType(Sheet));
  expect(sheet.left, closeTo(approved.left, 1));
  expect(sheet.width, closeTo(approved.width, 1));
  expectButtonsAt(tester, {
    for (final MapEntry(key: name, value: at) in buttons.entries)
      name: at.shift(sheet.topLeft - approved.topLeft),
  });
}

void _expectCompactSheet(WidgetTester tester) {
  for (final line in ['DOWNLOADS CHANGED', 'ON\u00A0THE\u00A0SERVER']) {
    expect(linesReading(tester, line), hasLength(1));
  }
  _expectOnSheet(tester, const {
    'Re-download Soft Moon': Rect.fromLTWH(80, 262, 131.4, 44),
    'Dismiss Soft Moon': Rect.fromLTWH(219.4, 262, 93.8, 44),
    // The approved sheet is higher than the room above the bars allows.
    'Re-download all': Rect.fromLTWH(28, 596 - 20, 334, 48),
    'Dismiss all': Rect.fromLTWH(28, 652 - 20, 334, 48),
  }, approved: const Rect.fromLTWH(10, 80, 370, 640));
}

void _expectWideSheet(WidgetTester tester) => _expectOnSheet(tester, const {
  'Re-download Soft Moon': Rect.fromLTWH(732.8, 254, 133.4, 44),
  'Dismiss Soft Moon': Rect.fromLTWH(874.2, 254, 95.8, 44),
  'Dismiss all': Rect.fromLTWH(627.6, 472, 147.4, 48),
  'Re-download all': Rect.fromLTWH(789, 472, 185, 48),
}, approved: const Rect.fromLTWH(270, 150, 740, 410));

void _damagedTests() {
  for (final isOffline in [false, true]) {
    final where = isOffline ? 'offline' : 'online';
    testWidgets('the damaged downloads stand above the lists, $where', (
      tester,
    ) async {
      await drawDownloads(
        tester,
        fullDownloads(isOffline: isOffline),
        name: 'damaged_$where',
        expectDrawn: (window) => expect(
          tester.getRect(downloadRow('Slow Light')).bottom,
          lessThan(window.height - 160),
        ),
      );
    });
  }

  testWidgets('a damaged download that is being downloaded again', (
    tester,
  ) async {
    await drawDownloads(
      tester,
      downloadsState(
        active: approvedActive.take(1).toList(),
        damaged: [
          damagedRow(
            'd7',
            'Slow Light',
            isRedownloading: true,
            offersRedownload: false,
          ),
          damagedRow('d3', 'Low Bridge'),
        ],
      ),
      name: 'damaged_under_way',
      expectDrawn: (_) =>
          expect(find.textContaining('Re-downloading…'), findsOneWidget),
    );
  });
}

void _usageTests() {
  for (final (name, usage, volumeBytes, compact, wide) in const [
    (
      'usage',
      approvedUsage,
      approvedVolumeBytes,
      '70 tracks  ·  352 MB of 32 GB on this device',
      '352 MB of 32 GB',
    ),
    (
      'usage_without_total',
      approvedUsage,
      null,
      '70 tracks  ·  352 MB on this device',
      '352 MB',
    ),
    (
      'usage_without_size',
      DownloadsUsage(trackCount: 70, bytes: null, quality: '192'),
      approvedVolumeBytes,
      '70 tracks on this device',
      '70 tracks downloaded at 192 kbps',
    ),
  ]) {
    testWidgets('the room that the downloads take, $name', (tester) async {
      await drawDownloads(
        tester,
        downloadsState(
          active: approvedActive,
          queued: approvedQueued,
          finished: approvedFinished,
          usage: usage,
          volumeBytes: volumeBytes,
        ),
        name: name,
        expectDrawn: (window) {
          final isWide = window == wideWindow;
          expect(linesReading(tester, isWide ? wide : compact), hasLength(1));
          expectButtonsAt(tester, {
            'Download music': isWide
                ? const Rect.fromLTWH(1026, 130, 190, 44)
                : const Rect.fromLTWH(14, 136, 362, 44),
          });
        },
      );
    });
  }
}
