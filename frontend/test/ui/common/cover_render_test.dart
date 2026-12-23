import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/common/cover.dart';
import 'package:frontend/ui/design/shimmer.dart';
import 'package:frontend/ui/design/tokens.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/fake_covers.dart';
import '../../helpers/osml_app.dart';
import '../../helpers/osml_themes.dart';
import '../../helpers/render_capture.dart';
import '../../helpers/test_offline.dart';
import '../design/approved_places.dart' show approvedLetterTolerance;
import '../design/covered_page_sample.dart' show SampleAlbum, sampleCover;
import '../design/motion_stage.dart' show runFor;
import '../design/print_piece.dart' show linesOf;
import 'approved_covers.dart';
import 'cover_stage.dart';

/// The times the approved frames are drawn at, by the name of the picture.
const _frames = {
  't00': Duration.zero,
  't13': Duration(milliseconds: 1300),
  't26': Duration(milliseconds: 2600),
  't39': Duration(milliseconds: 3900),
};

void main() {
  setUpAll(loadAppFonts);

  _pictureTests();
  _placeholderTests();
  _loadingTests();
  _sheetTests();
}

void _pictureTests() {
  for (final page in approvedPictures) {
    for (final theme in osmlThemes.keys) {
      testWidgets('the covers of the ${page.page} page at '
          '${page.screen.width.round()} show their pictures where the approved '
          'ones stand, $theme', (tester) async {
        await _draw(
          tester,
          page.covers,
          page: page.page,
          state: theme,
          theme: theme,
          screen: page.screen,
        );
      });
    }
  }
}

void _placeholderTests() {
  for (final page in approvedPlaceholders) {
    for (final theme in osmlThemes.keys) {
      testWidgets('the words of missing covers at ${page.screen.width.round()} '
          'stand where the approved ones do and fit at both text sizes, '
          '$theme', (tester) async {
        for (final textScale in [1.0, 1.3]) {
          await _draw(
            tester,
            page.covers,
            page: page.page,
            state: theme,
            theme: theme,
            screen: page.screen,
            textScale: textScale,
            expectDrawn: () => _expectWords(tester, page, textScale),
          );
        }
      });
    }
  }
}

/// Checks that the words of each cover of [page] are inside its place and, at
/// the text size of the approved page, where they stand there.
void _expectWords(WidgetTester tester, DrawnCovers page, double textScale) {
  for (final (index, drawn) in page.covers.indexed) {
    final line = linesOf(tester, _at(index)).single;
    final letters = line.rect.shift(drawn.at.topLeft);
    expect(line.text, 'No cover');
    expect(
      drawn.at.expandToInclude(letters),
      drawn.at,
      reason: 'cover $index at $textScale',
    );
    if (textScale > 1) continue;
    expect(
      letters.topLeft,
      offsetMoreOrLessEquals(
        page.words[index],
        epsilon: approvedLetterTolerance,
      ),
    );
  }
}

void _loadingTests() {
  for (final page in approvedLoading) {
    for (final theme in osmlThemes.keys) {
      testWidgets('covers that load at ${page.screen.width.round()} shimmer at '
          'every time of the approved frames, $theme', (tester) async {
        for (final MapEntry(key: name, value: time) in _frames.entries) {
          await _draw(
            tester,
            page.covers,
            page: page.page,
            state: '${theme}_$name',
            theme: theme,
            screen: page.screen,
            time: time,
          );
        }
      });
    }
  }
}

void _sheetTests() {
  for (final theme in osmlThemes.keys) {
    testWidgets('every look of a cover, square and round, and its placeholder '
        'at 48, 100 and 300 pixels, at both text sizes, $theme', (
      tester,
    ) async {
      for (final textScale in [1.0, 1.3]) {
        await _draw(
          tester,
          coverSheet,
          page: 'sheet',
          state: theme,
          theme: theme,
          screen: const Size(390, 844),
          textScale: textScale,
        );
      }
    });
  }
}

/// Draws [covers] on the ground of [theme] as they are [time] after they came
/// up, and checks what is to be seen of each.
Future<void> _draw(
  WidgetTester tester,
  List<DrawnCover> covers, {
  required String page,
  required String state,
  required String theme,
  required Size screen,
  double textScale = 1,
  Duration time = Duration.zero,
  VoidCallback? expectDrawn,
}) async {
  final cache = FakeCovers(
    ready: {
      for (final album in SampleAlbum.values)
        coverIdOf(album): sampleCover(album),
    },
  );
  final offline = TestOffline(false);
  await captureRenders(
    tester,
    page: 'cover_$page',
    state: state,
    widths: [screen.width],
    height: screen.height,
    textScales: [textScale],
    builder: (_) => CoverScope(
      covers: cache,
      offline: offline,
      motion: true,
      child: _onPage(osmlThemes[theme]!, covers),
    ),
    beforeCapture: (tester) async {
      await runFor(tester, time);

      expect(tester.takeException(), isNull);
      for (final (index, drawn) in covers.indexed) {
        expect(lookOf(tester, _at(index)), {drawn.look}, reason: '$index');
        expect(tester.getRect(_at(index)), drawn.at, reason: '$index');
      }
      expectDrawn?.call();
    },
  );
}

/// The [Cover] at [index].
Finder _at(int index) => find.descendant(
  of: find.byKey(ValueKey(index)),
  matching: find.byType(Cover),
);

Widget _onPage(OsmlTokens tokens, List<DrawnCover> covers) => onGround(
  tokens,
  ShimmerGroup(
    child: Stack(
      children: [
        for (final (index, (:at, :cover, look: _)) in covers.indexed)
          Positioned.fromRect(key: ValueKey(index), rect: at, child: cover),
      ],
    ),
  ),
);
