import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/ui/row_download.dart';
import 'package:frontend/ui/common/playing_bars.dart';
import 'package:frontend/ui/common/track_row.dart';
import 'package:frontend/ui/design/layout.dart';
import 'package:frontend/ui/design/tick_box.dart';
import 'package:frontend/ui/design/tokens.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/mouse.dart';
import '../../helpers/osml_app.dart';
import '../../helpers/typed_parts.dart';
import '../design/print_piece.dart';
import 'track_row_stage.dart';

/// Shows [row] in a column [width] pixels wide on a screen of [screenWidth].
Future<void> _showIn(
  WidgetTester tester,
  TrackRow row, {
  required double width,
  required double screenWidth,
}) async {
  tester.view.physicalSize = Size(screenWidth, 400);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    osmlApp(
      OsmlTokens.dark,
      OsmlLayoutBuilder(
        builder: (_, _) => Align(
          alignment: Alignment.topLeft,
          child: SizedBox(width: width, child: row),
        ),
      ),
    ),
  );
}

/// A damaged download with everything else a row can say, all of it long.
TrackRow _fullRow({required bool hasCover, required int? number}) {
  final reports = RowReports();
  return TrackRow(
    id: 't7',
    number: number,
    cover: hasCover ? const SizedBox() : null,
    title: 'Salt Line of a very long evening somewhere',
    artist: 'The Quiet Engines',
    album: 'Salt and Signal',
    length: const Duration(hours: 1),
    detail: 'last week',
    isNext: true,
    download: const DownloadDamaged(),
    isConverting: true,
    unsupportedCodec: 'Opus',
    actions: [
      reports.action('Play next'),
      reports.action('Queue', sign: .add),
    ],
    onTap: reports.tap,
    onMore: reports.more,
    onDownload: reports.download,
  );
}

/// What may stand before the title.
const _leads = [
  (hasCover: false, number: null),
  (hasCover: false, number: 7),
  (hasCover: false, number: 123),
  (hasCover: true, number: null),
  (hasCover: true, number: 7),
  (hasCover: true, number: 123),
];

/// Below every row.
const _aside = Offset(0, 399);

void main() {
  setUpAll(loadAppFonts);

  _fullRowTests();
  _damagedTests();
  _damagedMarksTests();
  _coverDownloadTests();
  _playingDamagedTests();
  _playingSavedTests();
  _titleTests();
}

void _fullRowTests() {
  for (final (screenWidth, width) in [
    (320.0, 320.0),
    (640.0, 640.0),
    // Beside the docked queue, and in it.
    (840.0, 494.0),
    (1280.0, 320.0),
  ]) {
    testWidgets('a row that says all it can fits in ${width.round()} of '
        '${screenWidth.round()} pixels, also under a mouse', (tester) async {
      final mouse = await mouseAt(tester, _aside);
      addTearDown(mouse.removePointer);
      for (final textScale in [1.0, 1.3]) {
        setTextScale(tester, textScale);
        for (final (:hasCover, :number) in _leads) {
          final row = _fullRow(hasCover: hasCover, number: number);
          await _showIn(tester, row, width: width, screenWidth: screenWidth);
          await mouse.moveTo(rowPlace(tester).center);
          await tester.pump();
          await tester.pump();
          expect(
            tester.takeException(),
            isNull,
            reason: 'cover: $hasCover, number: $number, $textScale',
          );
          await mouse.moveTo(_aside);
          await tester.pump();
        }
      }
    });
  }
}

TrackRow _damagedRow({String? unsupportedCodec}) => TrackRow(
  id: 't7',
  number: 7,
  title: 'Salt Line',
  length: const Duration(minutes: 3, seconds: 21),
  download: const DownloadDamaged(),
  unsupportedCodec: unsupportedCodec,
  onTap: (_) {},
  onMore: (_, _) {},
  onDownload: (_) {},
);

void _damagedTests() {
  testWidgets('a damaged download without room for both words is told by '
      '"Download again" alone', (tester) async {
    await _showIn(tester, _damagedRow(), width: 758, screenWidth: 1280);
    expect(typedOnRow(tester), contains('Damaged v_ Download again'));

    await _showIn(tester, _damagedRow(), width: 494, screenWidth: 840);
    expect(typedOnRow(tester), '07 Salt Line Download again 3:21 [...]');
    expect(spokenRow(tester, 'Salt Line').label, contains('Damaged'));
  });

  testWidgets('a damaged download has both words uncut where they fit, in '
      'larger text too', (tester) async {
    setTextScale(tester, 1.3);
    await _showIn(tester, _damagedRow(), width: 758, screenWidth: 1280);
    expect(typedOnRow(tester), contains('Damaged v_ Download again'));
  });
}

void _damagedMarksTests() {
  testWidgets('a damaged download without room for all its words leaves out '
      '"Damaged" alone', (tester) async {
    await _showIn(
      tester,
      _damagedRow(unsupportedCodec: 'Opus'),
      width: 758,
      screenWidth: 1280,
    );
    expect(
      typedOnRow(tester),
      '07 Salt Line Unsupported codec Download again 3:21 [...]',
    );
  });

  testWidgets('a damaged track that is playing keeps its bars and "PLAYING" '
      'in a narrow row', (tester) async {
    final row = TrackRow(
      id: 't7',
      title: 'Salt Line',
      length: const Duration(minutes: 3, seconds: 21),
      isPlaying: true,
      download: const DownloadDamaged(),
      onTap: (_) {},
      onMore: (_, _) {},
      onDownload: (_) {},
    );
    await _showIn(tester, row, width: 494, screenWidth: 840);
    expect(find.byType(PlayingBars), findsOneWidget);
    expect(typedOnRow(tester), contains('PLAYING'));
  });
}

void _coverDownloadTests() {
  testWidgets('a wide row with a cover leaves Download out where there is '
      'little room, and keeps the rest', (tester) async {
    final row = TrackRow(
      id: 't7',
      cover: const SizedBox(),
      title: 'Salt Line',
      length: const Duration(minutes: 3, seconds: 21),
      onTap: (_) {},
      onMore: (_, _) {},
      onDownload: (_) {},
    );
    await _showIn(tester, row, width: 494, screenWidth: 840);
    expect(typedOnRow(tester), 'Salt Line v_ Download 3:21 ...');
    expect(spokenLabels(tester), contains('Download'));

    // As wide as the docked queue.
    await _showIn(tester, row, width: 320, screenWidth: 1280);
    expect(typedOnRow(tester), 'Salt Line 3:21 ...');
    expect(spokenLabels(tester), isNot(contains('Download')));
  });

  testWidgets('a wide row with a cover never cuts its length for Download, '
      'at both text sizes', (tester) async {
    final row = TrackRow(
      id: 't7',
      cover: const SizedBox(),
      title: 'Salt Line',
      length: const Duration(minutes: 3, seconds: 21),
      download: const DownloadDamaged(),
      onTap: (_) {},
      onDownload: (_) {},
    );
    for (final textScale in [1.0, 1.3]) {
      setTextScale(tester, textScale);
      for (var width = 400.0; width <= 700; width += 20) {
        await _showIn(tester, row, width: width, screenWidth: 1280);
        expect(
          typedOnRow(tester),
          endsWith('Damaged · 3:21'),
          reason: '$width pixels wide, at $textScale',
        );
      }
    }
  });
}

void _playingDamagedTests() {
  for (final (cover, typed) in const [
    (null, 'Salt Line PLAYING · Damaged v_ Download again 3:21 [...]'),
    (SizedBox(), 'Salt Line v_ Download again Damaged · Playing ...'),
  ]) {
    testWidgets('a damaged track that is playing can be downloaded again, '
        '${cover == null ? 'without' : 'with'} a cover', (tester) async {
      final reports = RowReports();
      final row = TrackRow(
        id: 't7',
        cover: cover,
        title: 'Salt Line',
        length: const Duration(minutes: 3, seconds: 21),
        isPlaying: true,
        download: const DownloadDamaged(),
        onTap: reports.tap,
        onMore: reports.more,
        onDownload: reports.download,
      );
      await _showIn(tester, row, width: 1180, screenWidth: 1280);

      expect(typedOnRow(tester), typed);
      await tapWords(tester, 'Download again');
      expect(reports.all, ['download t7']);
    });
  }
}

void _playingSavedTests() {
  for (final (width, screenWidth) in [(494.0, 840.0), (390.0, 390.0)]) {
    testWidgets('a saved track that is playing is typed as playing alone, on '
        '${width.round()} pixels', (tester) async {
      final row = TrackRow(
        id: 't7',
        number: 7,
        title: 'Salt Line',
        length: const Duration(minutes: 3, seconds: 21),
        isPlaying: true,
        download: const DownloadSaved(quality: '192 kbps'),
        onTap: (_) {},
        onMore: (_, _) {},
      );
      await _showIn(tester, row, width: width, screenWidth: screenWidth);
      expect(typedOnRow(tester).toUpperCase(), contains('PLAYING'));
      expect(typedOnRow(tester), isNot(contains('Saved')));
      expect(typedOnRow(tester), isNot(contains('[√')));
    });
  }
}

void _titleTests() {
  testWidgets(
    'a long title on one line ends before the actions, at both text sizes',
    (tester) async {
      final reports = RowReports();
      final row = TrackRow(
        id: 't7',
        number: 7,
        title: 'Velvet Notes (Extended Session Take, Remastered 2024)',
        length: const Duration(minutes: 2, seconds: 43),
        actions: [
          reports.action('Play next'),
          reports.action('Queue', sign: .add),
        ],
        onTap: reports.tap,
        onMore: reports.more,
        onDownload: reports.download,
      );
      final mouse = await mouseAt(tester, _aside);
      addTearDown(mouse.removePointer);
      for (final textScale in [1.0, 1.3]) {
        setTextScale(tester, textScale);
        await _showIn(tester, row, width: 494, screenWidth: 840);
        await mouse.moveTo(rowPlace(tester).center);
        await tester.pump();

        final shown = find.byType(TrackRow);
        final title = linesOf(
          tester,
          shown,
        ).singleWhere((line) => line.text.startsWith('Velvet'));
        expect(
          title.rect.shift(tester.getTopLeft(shown)).right,
          lessThanOrEqualTo(placeOf(tester, 'PLAY NEXT').left),
          reason: 'at $textScale',
        );
      }
    },
  );

  testWidgets('a title on one line begins at the same place with a tick box '
      'and without, at both text sizes', (tester) async {
    Future<double> leftOfTitle(TickBoxLook? tickBox) async {
      final row = TrackRow(
        id: 't7',
        number: 7,
        title: 'Salt Line',
        tickBox: tickBox,
        onTap: (_) {},
      );
      await _showIn(tester, row, width: 758, screenWidth: 1280);
      return placeOf(tester, 'Salt Line').left;
    }

    for (final textScale in [1.0, 1.3]) {
      setTextScale(tester, textScale);
      expect(
        await leftOfTitle(.empty),
        moreOrLessEquals(await leftOfTitle(null), epsilon: 0.1),
        reason: 'at $textScale',
      );
    }
  });
}
