import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/ui/row_download.dart';
import 'package:frontend/ui/common/track_row.dart';
import 'package:frontend/ui/design/tokens.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/mouse.dart';
import '../../helpers/typed_parts.dart';
import 'track_row_stage.dart';

/// Each thing a row can show beside its title: one row that has only that, and
/// how it is typed.
final _fields = <String, ({TrackRow row, String typed})>{
  'number': (row: _row(number: 7), typed: '07'),
  'artist': (row: _row(artist: 'Mira Velde'), typed: 'Mira Velde'),
  'album': (row: _row(album: 'Paper Hearts'), typed: 'Paper Hearts'),
  'length': (
    row: _row(length: const Duration(minutes: 3, seconds: 9)),
    typed: '3:09',
  ),
  'detail': (row: _row(detail: 'last week'), typed: 'last week'),
  'place after the current track': (row: _row(isNext: true), typed: 'NEXT'),
  'download that waits': (
    row: _row(download: const DownloadWaiting()),
    typed: 'Waiting',
  ),
  // As a double, 0.29 times 100 is a little less than 29.
  'download that runs': (
    row: _row(download: const DownloadRunning(progress: 0.29)),
    typed: 'Downloading 29%',
  ),
  'download': (
    row: _row(download: const DownloadSaved(quality: '192 kbps')),
    typed: 'Saved',
  ),
  'damaged download': (
    row: _row(download: const DownloadDamaged()),
    typed: 'Damaged',
  ),
  'conversion': (row: _row(isConverting: true), typed: 'Converting'),
  'codec that does not play here': (
    row: _row(unsupportedCodec: 'FLAC'),
    typed: 'Unsupported codec',
  ),
};

TrackRow _row({
  int? number,
  Widget? cover,
  String? artist,
  String? album,
  Duration? length,
  String? detail,
  bool isPlaying = false,
  bool isNext = false,
  RowDownload download = const NotDownloaded(),
  bool isConverting = false,
  String? unsupportedCodec,
}) => TrackRow(
  id: 't7',
  number: number,
  cover: cover,
  title: 'Salt Line',
  artist: artist,
  album: album,
  columns: {if (artist != null) .artist, if (album != null) .album, .state},
  length: length,
  detail: detail,
  isPlaying: isPlaying,
  isNext: isNext,
  download: download,
  isConverting: isConverting,
  unsupportedCodec: unsupportedCodec,
  onTap: (_) {},
);

void main() {
  setUpAll(loadAppFonts);

  for (final screen in RowScreen.values) {
    _fieldTests(screen);
    _unknownTests(screen);
    _savedTests(screen);
    _coverTests(screen);
    _codecTests(screen);
  }
  _choiceTests();
  _weightTests();
  _lineTests();
}

void _fieldTests(RowScreen screen) {
  for (final MapEntry(key: name, value: (:row, :typed)) in _fields.entries) {
    testWidgets('a row shows and speaks its $name, ${screen.name}', (
      tester,
    ) async {
      await showRow(tester, row, screen: screen);

      expect(typedOnRow(tester), contains('Salt Line'));
      expect(typedOnRow(tester), contains(typed));
      expect(spokenLabels(tester), hasLength(1));
      final spoken = spokenRow(tester, 'Salt Line').label.toLowerCase();
      for (final word in typed.toLowerCase().split(' · ')) {
        // A screen reader may say the number without its zero.
        expect(spoken, contains(word.replaceFirst(RegExp('^0'), '')));
      }
    });
  }
}

void _unknownTests(RowScreen screen) {
  testWidgets('a row leaves out all that is not known, ${screen.name}', (
    tester,
  ) async {
    await showRow(tester, _row(), screen: screen);
    expect(typedOnRow(tester), 'Salt Line');
    expect(spokenRow(tester, 'Salt Line').label.trim(), 'Salt Line');

    for (final (download, word) in const [
      (DownloadRunning(progress: null), 'Downloading'),
      (DownloadSaved(quality: null), 'Saved'),
    ]) {
      await showRow(tester, _row(download: download), screen: screen);
      final spoken = spokenRow(tester, 'Salt Line').label;
      for (final text in [typedOnRow(tester), spoken]) {
        expect(text, contains(word));
        expect(text, isNot(matches(RegExp('[0-9%·]|null'))));
      }
    }
  });
}

void _savedTests(RowScreen screen) {
  testWidgets('a saved track is typed as its row has room for, not at all '
      'while it plays, and spoken with its quality, ${screen.name}', (
    tester,
  ) async {
    const download = DownloadSaved(quality: '192 kbps');
    for (final (cover, typed) in [
      (null, screen == .wide ? '[√] Saved · 192 kbps' : 'Saved'),
      (const SizedBox.expand(), screen == .wide ? 'Downloaded' : 'Saved'),
    ]) {
      await showRow(
        tester,
        _row(cover: cover, download: download),
        screen: screen,
      );
      expect(typedOnRow(tester), 'Salt Line $typed');
      expect(
        spokenRow(tester, 'Salt Line').label,
        contains('Saved · 192 kbps'),
      );

      await showRow(
        tester,
        _row(cover: cover, isPlaying: true, download: download),
        screen: screen,
      );
      expect(typedOnRow(tester), isNot(matches('Saved|Downloaded|192')));
      expect(
        spokenRow(tester, 'Salt Line').label,
        contains('Saved · 192 kbps'),
      );
    }
  });
}

void _coverTests(RowScreen screen) {
  testWidgets('a cover fills a square on the row beside the number, and is not '
      'spoken, ${screen.name}', (tester) async {
    const picture = ValueKey('picture');
    await showRow(
      tester,
      _row(
        number: 7,
        // Wider than high, as a picture may be by itself.
        cover: Semantics(
          label: 'A pale moon',
          image: true,
          child: const SizedBox(key: picture, width: 90, height: 30),
        ),
      ),
      screen: screen,
    );

    final cover = tester.getRect(find.byKey(picture));
    expect(cover.width, inInclusiveRange(30, 48));
    expect(cover.height, cover.width);
    expect(rowPlace(tester).expandToInclude(cover), rowPlace(tester));
    expect(placeOf(tester, '7').right, lessThan(cover.left));
    expect(placeOf(tester, 'Salt Line').left, greaterThan(cover.right));
    expect(spokenLabels(tester).join(), isNot(contains('A pale moon')));
  });
}

void _codecTests(RowScreen screen) {
  testWidgets('a codec that does not play here is explained under a mouse and '
      'by a screen reader, ${screen.name}', (tester) async {
    await _expectCodecExplained(tester, screen, cover: null);
  });

  testWidgets('a codec that does not play here is explained in a row with a '
      'cover too, ${screen.name}', (tester) async {
    await _expectCodecExplained(tester, screen, cover: const SizedBox.expand());
  });
}

Future<void> _expectCodecExplained(
  WidgetTester tester,
  RowScreen screen, {
  required Widget? cover,
}) async {
  const explanation =
      'This device can’t play Opus. Online it streams transcoded; offline it '
      'is skipped.';
  await showRow(
    tester,
    _row(cover: cover, unsupportedCodec: 'Opus'),
    screen: screen,
  );
  final shown = find.textContaining(explanation, findRichText: true);
  expect(shown, findsNothing);
  final spoken = [
    for (final node in tester.semantics.simulatedAccessibilityTraversal())
      if (node.getSemanticsData() case final data)
        '${data.label} ${data.tooltip} ${data.hint} ${data.value}',
  ];
  expect(spoken.join(), contains(explanation));

  final mouse = await mouseAt(
    tester,
    placeOf(tester, 'Unsupported codec').center,
  );
  addTearDown(mouse.removePointer);
  await tester.pump();
  await tester.pump(const Duration(seconds: 2));
  expect(shown, findsWidgets);
}

void _choiceTests() {
  testWidgets('a compact row names the album only where it has no artist, a '
      'wide one names both', (tester) async {
    final row = _row(artist: 'Mira Velde', album: 'Paper Hearts');
    await showRow(tester, row, screen: .compact);
    expect(typedOnRow(tester), 'Salt Line Mira Velde');

    await showRow(tester, row);
    expect(typedOnRow(tester), contains('Mira Velde'));
    expect(typedOnRow(tester), contains('Paper Hearts'));
  });

  testWidgets('the row that is playing is spoken as such and never as the '
      'next', (tester) async {
    await showRow(tester, _row(isPlaying: true, isNext: true));

    expect(typedOnRow(tester).toUpperCase(), isNot(contains('NEXT')));
    final spoken = spokenRow(tester, 'Salt Line').label.toLowerCase();
    expect(spoken, contains('playing'));
    expect(spoken, isNot(contains('next')));
  });
}

void _weightTests() {
  testWidgets('in a queue the title of the next track is heavier than the '
      'others', (tester) async {
    Future<int> weightOfTitle({required bool isNext}) async {
      await showRow(
        tester,
        _row(number: 1, cover: const SizedBox.expand(), isNext: isNext),
      );
      final title = find.descendant(
        of: find.byType(TrackRow),
        matching: find.text('Salt Line', findRichText: true),
      );
      return tester.widget<RichText>(title).text.style!.fontWeight!.value;
    }

    expect(
      await weightOfTitle(isNext: true),
      greaterThan(await weightOfTitle(isNext: false)),
    );
  });
}

void _lineTests() {
  for (final (screen, hasCover, lines) in [
    (RowScreen.compact, false, 2),
    (RowScreen.compact, true, 2),
    (RowScreen.wide, false, 1),
  ]) {
    testWidgets('a ${screen.name} row ${hasCover ? 'with' : 'without'} a cover '
        'has $lines line${lines == 1 ? '' : 's'}', (tester) async {
      await showRow(
        tester,
        _row(
          cover: hasCover ? const SizedBox.expand() : null,
          artist: 'Mira Velde',
          detail: 'last week',
          length: const Duration(minutes: 3, seconds: 21),
        ),
        screen: screen,
      );

      final title = placeOf(tester, 'Salt Line');
      final artist = placeOf(tester, 'Mira Velde');
      if (lines == 2) {
        expect(artist.center.dy, greaterThan(title.center.dy + 12));
        expect(artist.left, closeTo(title.left, 1));
      } else {
        expect(artist.center.dy, closeTo(title.center.dy, 3));
        expect(artist.left, greaterThan(title.right));
      }
      final detail = placeOf(tester, 'last week');
      final length = placeOf(tester, '3:21');
      expect(detail.right, lessThan(length.left));
      expect(detail.center.dy, closeTo(length.center.dy, 3));
    });
  }

  testWidgets('a wide row with a cover is on one line in a list with a column '
      'of names, else on two', (tester) async {
    for (final (columns, lines) in [
      (const {TrackColumn.artist, TrackColumn.state}, 1),
      (const {TrackColumn.state}, 2),
    ]) {
      await showRow(
        tester,
        TrackRow(
          id: 't7',
          cover: const SizedBox.expand(),
          title: 'Salt Line',
          artist: 'Mira Velde',
          columns: columns,
          onTap: (_) {},
        ),
        screen: RowScreen.wide,
      );
      final title = placeOf(tester, 'Salt Line');
      final artist = placeOf(tester, 'Mira Velde');
      if (lines == 1) {
        expect(artist.center.dy, closeTo(title.center.dy, 3));
        expect(artist.left, greaterThan(title.right));
      } else {
        expect(artist.center.dy, greaterThan(title.center.dy + 12));
        expect(artist.left, closeTo(title.left, 1));
      }
    }
  });

  testWidgets('a rule runs below a ruled row on a wide layout only', (
    tester,
  ) async {
    Future<double> inkBelow(RowScreen screen, {required bool ruled}) async {
      await showRow(
        tester,
        TrackRow(id: 't7', title: 'Salt Line', ruled: ruled, onTap: (_) {}),
        screen: screen,
      );
      final row = rowPlace(tester);
      final edge = Rect.fromLTRB(
        row.left + 150,
        row.bottom - 7,
        row.right - 60,
        row.bottom + 7,
      );
      final pixels = await paintedScreen(tester);
      return pixels.inkOn(OsmlTokens.dark.color(.background), edge);
    }

    expect(await inkBelow(.wide, ruled: true), greaterThan(0));
    expect(await inkBelow(.wide, ruled: false), 0);
    expect(await inkBelow(.compact, ruled: true), 0);
  });
}
