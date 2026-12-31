import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/ui/row_download.dart';
import 'package:frontend/ui/common/row_action.dart';
import 'package:frontend/ui/common/track_row.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/mouse.dart';
import '../../helpers/pressables.dart' show pressKey;
import 'track_row_stage.dart';

TrackRow _row(
  RowReports reports, {
  String title = 'Dune',
  RowDownload download = const NotDownloaded(),
  String? unsupportedCodec,
}) => TrackRow(
  id: 't7',
  cover: const SizedBox.expand(),
  title: title,
  length: const Duration(minutes: 3, seconds: 21),
  download: download,
  unsupportedCodec: unsupportedCodec,
  actions: [
    reports.action('Play next'),
    reports.action('Queue', sign: .add),
  ],
  onTap: reports.tap,
  onMore: reports.more,
  onDownload: reports.download,
);

/// All the row has typed but its actions.
String _wordsOf(WidgetTester tester) =>
    typedOnRow(tester).replaceFirst('PLAY NEXT + QUEUE ', '');

void main() {
  setUpAll(loadAppFonts);

  _mouseTests();
  _keyboardTest();
  _explanationTest();
  _queueRowTests();
  _measuringTest();
}

void _mouseTests() {
  testWidgets('a wide row with a cover has the same words at rest and under '
      'the mouse from 430 to 660 pixels, and its Download can be clicked', (
    tester,
  ) async {
    final mouse = await mouseAt(tester, belowRow);
    addTearDown(mouse.removePointer);
    for (var width = 430.0; width <= 660; width += 10) {
      final reports = RowReports();
      await showRowIn(tester, _row(reports), width: width, screenWidth: 1280);
      final atRest = _wordsOf(tester);
      expect(atRest, stringContainsInOrder(['Dune', 'Download', '3:21']));

      await mouse.moveTo(rowPlace(tester).center);
      await tester.pump();
      expect(typedOnRow(tester), contains('PLAY NEXT + QUEUE'));
      expect(_wordsOf(tester), atRest, reason: '$width pixels wide');
      await tapWords(tester, 'Download');
      expect(reports.all, ['download t7'], reason: '$width pixels wide');
      await mouse.moveTo(belowRow);
      await tester.pump();
    }
  });

  testWidgets('"Download again" can be clicked in every wide row with a cover, '
      'and a long title gives way to it', (tester) async {
    final mouse = await mouseAt(tester, belowRow);
    addTearDown(mouse.removePointer);
    for (var width = 430.0; width <= 1180; width += 50) {
      final reports = RowReports();
      await showRowIn(
        tester,
        _row(
          reports,
          title: 'Symphony No. 5 in C Minor, Op. 67 (Live, 1977), Second Take',
          download: const DownloadDamaged(),
        ),
        width: width,
        screenWidth: 1280,
      );
      await mouse.moveTo(rowPlace(tester).center);
      await tester.pump();
      expect(tester.takeException(), isNull, reason: '$width pixels wide');
      for (final word in ['Download again', 'PLAY NEXT', 'QUEUE']) {
        await tapWords(tester, word);
      }
      expect(reports.all, [
        'download t7',
        'Play next',
        'Queue',
      ], reason: '$width pixels wide');
      await mouse.moveTo(belowRow);
      await tester.pump();
    }
  });
}

void _keyboardTest() {
  testWidgets('a wide row with a cover has the same words while the keyboard '
      'is on it', (tester) async {
    for (final width in [494.0, 660.0]) {
      await showRowIn(
        tester,
        _row(RowReports()),
        width: width,
        screenWidth: 1280,
      );
      final atRest = _wordsOf(tester);

      await pressKey(tester, LogicalKeyboardKey.tab);
      expect(typedOnRow(tester), contains('PLAY NEXT + QUEUE'));
      expect(_wordsOf(tester), atRest, reason: '$width pixels wide');
      await dropFocus(tester);
    }
  });
}

void _explanationTest() {
  testWidgets('in a narrow wide row with a cover "Unsupported codec" stands '
      'under the title, also under the mouse, which has it explained', (
    tester,
  ) async {
    await showRowIn(
      tester,
      _row(RowReports(), unsupportedCodec: 'Opus'),
      width: 494,
      screenWidth: 1280,
    );
    final atRest = placeOf(tester, 'Unsupp');
    expect(atRest.top, greaterThan(placeOf(tester, 'Dune').center.dy));
    final explanation = find.textContaining(
      'can’t play Opus',
      findRichText: true,
    );
    expect(explanation, findsNothing);

    final mouse = await mouseAt(tester, rowPlace(tester).center);
    addTearDown(mouse.removePointer);
    await tester.pump();
    expect(typedOnRow(tester), contains('PLAY NEXT + QUEUE'));
    expect(placeOf(tester, 'Unsupp').topLeft, atRest.topLeft);

    await mouse.moveTo(atRest.centerLeft + const Offset(10, 0));
    await tester.pump();
    await tester.pump(const Duration(seconds: 2));
    expect(explanation, findsWidgets);
  });
}

/// A track in a queue as wide as the docked one.
TrackRow _queueRow(RowReports reports, {required bool offersDownload}) =>
    TrackRow(
      id: 't7',
      number: 7,
      cover: const SizedBox.expand(),
      title: 'Dune',
      artist: 'The Quiet Engines',
      album: 'Salt and Signal',
      length: const Duration(minutes: 3, seconds: 21),
      unsupportedCodec: 'Opus',
      onTap: reports.tap,
      onDownload: offersDownload ? reports.download : null,
    );

void _queueRowTests() {
  for (final offersDownload in [true, false]) {
    testWidgets('a row of 320 pixels with a number and a cover, '
        '${offersDownload ? 'with' : 'without'} Download, says "Unsupported '
        'codec" whole and before the length, and explains it there', (
      tester,
    ) async {
      final row = _queueRow(RowReports(), offersDownload: offersDownload);
      await showRowIn(tester, row, width: 320, screenWidth: 1280);
      final words = placeOf(tester, 'Unsupported codec');
      expect(typedOnRow(tester), contains('3:21'));
      final length = placeOf(tester, '3:21');
      expect(words.right, lessThan(length.left));

      final explanation = find.textContaining(
        'can’t play Opus',
        findRichText: true,
      );
      final mouse = await mouseAt(tester, belowRow);
      addTearDown(mouse.removePointer);
      Future<void> restOn(Offset place) async {
        await mouse.moveTo(place);
        await tester.pump();
        await tester.pump(const Duration(seconds: 2));
      }

      await restOn(placeOf(tester, 'Dune').center);
      expect(explanation, findsNothing);
      await restOn(words.center);
      expect(explanation, findsWidgets);
    });
  }
}

/// An action that notes in [reads] each time its label is asked for.
class _WatchedAction extends RowAction {
  const _WatchedAction(this.reads, {required super.label})
    : super(onTap: _nothing);

  final List<String> reads;

  @override
  String get label {
    reads.add(super.label);
    return super.label;
  }

  static void _nothing() {}
}

void _measuringTest() {
  testWidgets('a track row with room for all it says beside its actions asks '
      'for their labels to draw them, and not to measure them', (tester) async {
    for (final cover in [const SizedBox.expand(), null]) {
      final reads = <String>[];
      await showRowIn(
        tester,
        TrackRow(
          id: 't7',
          cover: cover,
          title: 'Dune',
          length: const Duration(minutes: 3, seconds: 21),
          download: const DownloadSaved(quality: null),
          actions: [
            _WatchedAction(reads, label: 'Play next'),
            _WatchedAction(reads, label: 'Queue'),
          ],
          onTap: (_) {},
        ),
        width: 1180,
        screenWidth: 1280,
      );
      expect(reads, ['Play next', 'Queue'], reason: 'with the cover $cover');
    }
  });
}
