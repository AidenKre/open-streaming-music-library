import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/ui/row_download.dart';
import 'package:frontend/ui/common/track_row.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/mouse.dart';
import '../../helpers/pressables.dart' show pressKey;
import '../../helpers/typed_parts.dart';
import 'track_row_stage.dart';

/// A row of the album page.
TrackRow _row(
  RowReports reports, {
  String? artist,
  String? album,
  RowDownload download = const NotDownloaded(),
}) => TrackRow(
  id: 't3',
  number: 3,
  title: 'Velvet Notes',
  artist: artist,
  album: album,
  columns: {if (artist != null) .artist, if (album != null) .album, .state},
  length: const Duration(minutes: 2, seconds: 43),
  download: download,
  actions: [
    reports.action('Play next'),
    reports.action('Queue', sign: .add),
  ],
  onTap: reports.tap,
  onMore: reports.more,
  onDownload: reports.download,
);

/// The same row in a list that also names the artist and the album.
TrackRow _namedRow(RowReports reports) =>
    _row(reports, artist: 'Mira Velde', album: 'Salt and Signal');

/// Rows in which the actions have no room after Download, and what they type
/// while those are shown: that of an album beside the docked queue, where they
/// take the place of the title, and one with names, where they take that of the
/// album.
const _narrow = {
  'beside the docked queue': (
    row: _row,
    width: 494.0,
    screenWidth: 840.0,
    typed: '03 PLAY NEXT + QUEUE v_ Download 2:43 [...]',
  ),
  'with an artist and an album': (
    row: _namedRow,
    width: 758.0,
    screenWidth: 1280.0,
    typed:
        '03 Velvet Notes Mira Velde PLAY NEXT + QUEUE v_ Download 2:43 '
        '[...]',
  ),
};

void main() {
  setUpAll(loadAppFonts);

  _mouseTests();
  _keyboardTests();
  _everyWidthTests();
  _coveredStateTest();
  _coveredNameTest();
}

/// Clicks with [mouse] on [place], where it comes to first.
Future<void> _click(
  WidgetTester tester,
  TestGesture mouse,
  Offset place,
) async {
  await mouse.moveTo(place);
  await tester.pump();
  await mouse.down(place);
  await mouse.up();
  await tester.pump();
}

void _mouseTests() {
  for (final MapEntry(key: kind, value: (:row, :width, :screenWidth, :typed))
      in _narrow.entries) {
    testWidgets('a click where Download stands at rest downloads, though the '
        'mouse has brought the actions, in a row $kind', (tester) async {
      final reports = RowReports();
      await showRowIn(
        tester,
        row(reports),
        width: width,
        screenWidth: screenWidth,
      );
      final atRest = placeOf(tester, 'v_ Download');
      final mouse = await mouseAt(tester, belowRow);
      addTearDown(mouse.removePointer);

      await _click(tester, mouse, atRest.center);
      expect(reports.all, ['download t3']);
      expect(typedOnRow(tester), typed);
      expect(placeOf(tester, 'v_ Download'), atRest);
      expect(placeOf(tester, 'QUEUE').right, lessThan(atRest.left));
    });
  }
}

void _keyboardTests() {
  for (final MapEntry(key: kind, value: (:row, :width, :screenWidth, :typed))
      in _narrow.entries) {
    testWidgets('while the keyboard is on the row a press where Download '
        'stands at rest downloads, and the keyboard comes to each button from '
        'left to right, in a row $kind', (tester) async {
      final reports = RowReports();
      await showRowIn(
        tester,
        row(reports),
        width: width,
        screenWidth: screenWidth,
      );
      final atRest = placeOf(tester, 'Download').center;

      await pressKey(tester, LogicalKeyboardKey.tab);
      expect(typedOnRow(tester), typed);
      for (var stop = 0; stop < 4; stop++) {
        await pressKey(tester, LogicalKeyboardKey.tab);
        await pressKey(tester, LogicalKeyboardKey.enter);
      }
      expect(reports.all, ['Play next', 'Queue', 'download t3', 'more t3']);

      // A touch leaves the actions on the row until the keyboard goes.
      final finger = await tester.startGesture(atRest);
      await finger.up();
      expect(reports.all.skip(4), ['download t3']);
    });
  }
}

/// As much of 'Download' as the narrowest row with an artist has room for.
const _download = 'Downl';

void _everyWidthTests() {
  for (final (download, label) in const [
    (NotDownloaded(), 'Download'),
    (DownloadDamaged(), 'Download again'),
  ]) {
    testWidgets('"$label" keeps its place under a mouse, and each button can '
        'be clicked, however wide the row is, at both text sizes', (
      tester,
    ) async {
      final mouse = await mouseAt(tester, belowRow);
      addTearDown(mouse.removePointer);
      for (final (textScale, artist) in [
        (1.0, null),
        (1.0, 'Mira Velde'),
        (1.3, null),
        (1.3, 'Mira Velde'),
      ]) {
        setTextScale(tester, textScale);
        for (var width = 460.0; width <= 1180; width += 40) {
          final reports = RowReports();
          final row = _row(reports, artist: artist, download: download);
          await showRowIn(tester, row, width: width, screenWidth: 1280);
          await _expectButtonsWork(
            tester,
            mouse,
            reports,
            reason: '$width pixels wide at $textScale, by $artist',
          );
        }
      }
    });
  }
}

/// Clicks each button of the row under [mouse], and takes the mouse away again.
Future<void> _expectButtonsWork(
  WidgetTester tester,
  TestGesture mouse,
  RowReports reports, {
  required String reason,
}) async {
  final atRest = placeOf(tester, _download);
  await mouse.moveTo(rowPlace(tester).center);
  await tester.pump();
  expect(placeOf(tester, _download), atRest, reason: reason);
  for (final word in [_download, 'PLAY NEXT', 'QUEUE', '[...]']) {
    await _click(tester, mouse, placeOf(tester, word).center);
  }
  expect(reports.all, [
    'download t3',
    'Play next',
    'Queue',
    'more t3',
  ], reason: reason);
  await mouse.moveTo(belowRow);
  await tester.pump();
}

void _coveredStateTest() {
  testWidgets('a state with nothing to press gives way to the actions, which '
      'then stand at the end of the row', (tester) async {
    await showRowIn(
      tester,
      _row(RowReports(), download: const DownloadSaved(quality: null)),
      width: 494,
      screenWidth: 840,
    );
    expect(typedOnRow(tester), '03 Velvet Notes [√] Saved 2:43 [...]');

    final mouse = await mouseAt(tester, rowPlace(tester).center);
    addTearDown(mouse.removePointer);
    await tester.pump();
    expect(typedOnRow(tester), '03 Velvet Notes PLAY NEXT + QUEUE 2:43 [...]');
  });
}

void _coveredNameTest() {
  testWidgets('a name that the actions reach is cut where enough of it stays, '
      'and else gives way whole', (tester) async {
    final mouse = await mouseAt(tester, belowRow);
    addTearDown(mouse.removePointer);
    for (final (width, underMouse) in [
      (640.0, isNot(contains('Mi'))),
      (700.0, contains('Mira')),
    ]) {
      await showRowIn(
        tester,
        _namedRow(RowReports()),
        width: width,
        screenWidth: 1280,
      );
      expect(typedOnRow(tester), contains('Mira'));

      await mouse.moveTo(rowPlace(tester).center);
      await tester.pump();
      expect(typedOnRow(tester), contains('PLAY NEXT + QUEUE'));
      expect(typedOnRow(tester), underMouse, reason: '$width pixels wide');
      await mouse.moveTo(belowRow);
      await tester.pump();
    }
  });
}
