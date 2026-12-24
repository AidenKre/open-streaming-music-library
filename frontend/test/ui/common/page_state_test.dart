import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/ui/common/crossed_cover_place.dart';
import 'package:frontend/ui/common/page_state.dart';
import 'package:frontend/ui/common/page_state_buttons.dart';
import 'package:frontend/ui/design/button.dart';
import 'package:frontend/ui/design/focus_ring.dart';
import 'package:frontend/ui/design/progress_bar.dart';
import 'package:frontend/ui/design/shimmer.dart';
import 'package:frontend/ui/design/sign.dart';
import 'package:frontend/ui/design/smudge.dart';
import 'package:frontend/ui/design/tokens.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/painted_pixels.dart';
import '../../helpers/pressables.dart';
import '../../helpers/typed_parts.dart';
import '../design/page_stage.dart';
import '../design/print_piece.dart';
import 'page_state_stage.dart';

void main() {
  setUpAll(loadAppFonts);

  _actionTests();
  _orderTests();
  _numberTests();
  _sentenceTests();
  _reasonTests();
  _cutTitleTests();
  _wrappedTitleTests();
  _cardTests();
  _shapeTests();
  _smudgeTests();
}

const _failure = "Couldn't reach the server";

void _actionTests() {
  for (final (name, canRetry, isFirstPrimary, statusWith)
      in <(String, bool, bool, LoadStatus Function(List<PageAction>))>[
        (
          'an empty page with a message',
          false,
          true,
          (actions) => EmptyStatus(message: 'No singles', actions: actions),
        ),
        (
          "the panel 'No music yet'",
          false,
          true,
          (actions) => EmptyStatus(actions: actions),
        ),
        (
          'an error that trying again cannot help',
          false,
          false,
          (actions) =>
              ErrorStatus(message: _failure, canRetry: false, actions: actions),
        ),
        (
          'an error that can be tried again',
          true,
          true,
          (actions) =>
              ErrorStatus(message: _failure, canRetry: true, actions: actions),
        ),
      ]) {
    testWidgets('$name has a button for each of its actions, in their order, '
        'and reports each press on one once', (tester) async {
      final stage = PageStateStage(tester);
      // Not in the order in which they are declared.
      final actions = PageAction.values.reversed.toList();
      await stage.show(statusWith(actions));

      final expected = <({String label, OsmlSign? sign})>[
        if (canRetry) (label: 'Try again', sign: null),
        for (final action in actions) drawnAs(action),
      ];
      final buttons = tester.widgetList<Button>(buttonsFinder).toList();
      expect([
        for (final Button(:label, :sign) in buttons) (label: label, sign: sign),
      ], expected);
      expect(
        [for (final button in buttons) button.kind],
        [
          isFirstPrimary ? ButtonKind.primary : ButtonKind.outlined,
          for (var i = 1; i < buttons.length; i++) ButtonKind.outlined,
        ],
      );

      for (final (:label, sign: _) in expected) {
        await pressButton(tester, label);
      }
      final each = [if (canRetry) tryAgain, ...actions];
      expect(stage.reports, each);

      await pressButton(tester, expected.last.label);
      await pressButton(tester, expected.last.label);
      expect(stage.reports, [...each, each.last, each.last]);
    });
  }
}

void _orderTests() {
  testWidgets('two buttons stand side by side until the sides of the wider one '
      'are as narrow as they get, and no label breaks', (tester) async {
    const actions = [PageAction.playOffline, PageAction.browseServer];
    double? narrowestSide;
    var isStacked = false;
    for (var width = 340.0; !isStacked; width--) {
      await pumpPiece(
        tester,
        StateButtons(actionButtons(actions, onAction: (_) {}), minHeight: 44),
        width: width,
      );
      final [left, right] = [
        for (final action in actions)
          tester.getRect(buttonCalled(drawnAs(action).label)),
      ];
      isStacked = right.top >= left.bottom;

      final lines = linesOf(tester, find.byType(StateButtons));
      expect(lines, hasLength(2), reason: 'at $width');
      if (!isStacked) {
        narrowestSide = (right.width - lines.last.rect.width) / 2;
      }
    }
    expect(narrowestSide, closeTo(6, 1));
  });

  testWidgets(
    'buttons that have a line each stand in their order from the top',
    (tester) async {
      setTextScale(tester, 1.3);
      final stage = PageStateStage(tester);
      for (final (status, first, second) in const [
        (
          ErrorStatus(
            message: _failure,
            canRetry: true,
            actions: [.playOffline],
          ),
          'Try again',
          'Play offline',
        ),
        (
          EmptyStatus(actions: [.playOffline, .shuffleDownloaded]),
          'Play offline',
          'Shuffle downloaded',
        ),
      ]) {
        await stage.show(status);

        expect(
          tester.getRect(buttonCalled(first)).bottom,
          lessThanOrEqualTo(tester.getRect(buttonCalled(second)).top),
          reason: '$first above $second',
        );
      }
    },
  );
}

/// All that is said on the page, in letters and to a screen reader.
Iterable<String> _said(WidgetTester tester) => [
  ...linesOnPage(tester),
  for (final node in tester.semantics.simulatedAccessibilityTraversal())
    '${node.label} ${node.value}',
];

final _progress = find.byType(ProgressBar);

void _numberTests() {
  testWidgets('a page that loads shows no number and no percent while one of '
      'the two numbers is not known', (tester) async {
    final stage = PageStateStage(tester);
    for (final status in const [
      LoadingStatus(),
      LoadingStatus(done: 1204),
      LoadingStatus(done: 0),
      LoadingStatus(total: 48213),
    ]) {
      await stage.show(status);

      final reason = '${status.fields}';
      expect(linesOnPage(tester), contains('Loading…'), reason: reason);
      expect(
        _said(tester).where((words) => words.contains(RegExp('[0-9%]'))),
        isEmpty,
        reason: reason,
      );
      expect(
        tester.widget<ProgressBar>(_progress).value,
        isNull,
        reason: reason,
      );
    }
  });

  testWidgets('a page that loads counts up to a known total, with a comma '
      'between thousands', (tester) async {
    final stage = PageStateStage(tester);
    for (final (done, total, words, part) in [
      (1204, 48213, '1,204 of 48,213 tracks', 0.025),
      (0, 999, '0 of 999 tracks', 0.0),
      (1000, 1234567, '1,000 of 1,234,567 tracks', 0.0008),
    ]) {
      await stage.show(LoadingStatus(done: done, total: total));

      expect(linesOnPage(tester), contains(words));
      expect(
        tester.widget<ProgressBar>(_progress).value,
        closeTo(part, 0.0001),
        reason: words,
      );
    }

    await stage.show(const LoadingStatus(done: 0, total: 0));
    expect(tester.takeException(), isNull);
    expect(linesOnPage(tester), contains('0 of 0 tracks'));
    expect(tester.widget<ProgressBar>(_progress).value, isNull);
  });
}

/// What an empty page without a message says where it offers [action].
String? _sentenceFor(PageAction action) => switch (action) {
  .uploadFiles => 'Upload files to fill your library.',
  .browseServer => 'Nothing is downloaded to this device yet.',
  .playOffline || .shuffleDownloaded || .retrySync => null,
};

/// The text of the page as if it had one line.
String _textOf(WidgetTester tester) => linesOnPage(tester).join(' ');

void _sentenceTests() {
  testWidgets('without a message an empty page says NO MUSIC YET and what goes '
      'with the first of its actions that has a sentence; with one it says '
      'that alone', (tester) async {
    const message = 'No singles';
    final sentences = {
      message,
      ...PageAction.values.map(_sentenceFor).nonNulls,
    };
    final stage = PageStateStage(tester);
    for (final (status, sentence) in [
      for (final action in PageAction.values)
        (EmptyStatus(actions: [action]), _sentenceFor(action)),
      (const EmptyStatus(), null),
      (
        const EmptyStatus(actions: [.retrySync, .browseServer, .uploadFiles]),
        _sentenceFor(.browseServer),
      ),
      (const EmptyStatus(message: message, actions: [.uploadFiles]), message),
    ]) {
      await stage.show(status);

      final reason = '${status.fields}';
      final text = _textOf(tester);
      expect(
        text.contains('NO MUSIC YET'),
        status.message == null,
        reason: reason,
      );
      expect(sentences.where(text.contains), [?sentence], reason: reason);
    }
  });

  testWidgets('an error says that downloaded music still plays only where it '
      'offers to play it', (tester) async {
    for (final (size, sentence) in [
      (compactWindow, 'Downloaded music still plays.'),
      (wideWindow, 'Your downloaded music still plays offline.'),
    ]) {
      final stage = PageStateStage(tester, size: size);
      for (final (actions, says) in const [
        ([PageAction.playOffline], true),
        ([PageAction.shuffleDownloaded], false),
        (<PageAction>[], false),
      ]) {
        await stage.show(
          ErrorStatus(message: _failure, canRetry: true, actions: actions),
        );
        final text = _textOf(tester);
        expect(text, contains(_failure));
        expect(text.contains(sentence), says, reason: '$size, $actions');
        expect(text.contains('still plays'), says, reason: '$size, $actions');
      }
    }
  });
}

void _reasonTests() {
  testWidgets('an error says why below its title where that is known, in lines '
      '20 pixels apart that make its card higher', (tester) async {
    const reason =
        'The server at music.example.net did not respond before the time for '
        'it was over (timeout after 30 s).';
    for (final size in [compactWindow, wideWindow]) {
      final stage = PageStateStage(tester, size: size);
      Future<Rect> cardWith(String? reason) async {
        await stage.show(
          ErrorStatus(
            message: _failure,
            reason: reason,
            canRetry: true,
            actions: const [.playOffline],
          ),
        );
        return stage.card;
      }

      final without = await cardWith(null);
      final wordsWithout = linesOnPage(tester);
      final card = await cardWith(reason);

      final lines = linesOf(tester, pageFinder);
      final words = [for (final line in lines) line.text];
      final first = words.indexOf(_failure) + 1;
      final last = words.indexWhere((text) => text.contains('still plays'));
      expect(words.sublist(first, last).join(' '), reason);
      expect([...words]..removeRange(first, last), wordsWithout);

      final said = lines.sublist(first, last);
      expect(said.length, greaterThan(1), reason: '$size');
      expect(said.first.rect.top, greaterThan(lines[first - 1].rect.bottom));
      for (var i = 1; i < said.length; i++) {
        expect(said[i].rect.top - said[i - 1].rect.top, closeTo(20, 0.5));
      }
      expect(
        card.height - without.height,
        closeTo(20 * said.length, 1),
        reason: '$size',
      );
      expect(
        tester
            .renderObject<RenderParagraph>(find.text(reason))
            .text
            .style!
            .color,
        OsmlTokens.dark.color(.text),
      );
    }
  });
}

/// The texts of the page that end in '…' for want of room.
Iterable<String> _cutTexts(WidgetTester tester) => tester
    .renderObjectList<RenderParagraph>(
      find.descendant(of: pageFinder, matching: find.byType(RichText)),
    )
    .where(
      (letters) =>
          letters.text.toPlainText().endsWith('…') ||
          (letters.overflow == TextOverflow.ellipsis &&
              letters.didExceedMaxLines),
    )
    .map((letters) => letters.text.toPlainText());

/// How often a screen reader comes to the whole long title.
int _timesSpoken(WidgetTester tester) =>
    longErrorTitle.allMatches(spokenLabels(tester).join('\n')).length;

/// Whether the page looks otherwise 4.5 s from now, when a line that rested has
/// begun to scroll.
Future<bool> _moves(WidgetTester tester, PageStateStage stage) async {
  await tester.pump();
  final before = (await stage.pixels).bytesIn(stage.window);
  await tester.pump(const Duration(milliseconds: 4500));
  final after = (await stage.pixels).bytesIn(stage.window);
  return !listEquals(before, after);
}

void _cutTitleTests() {
  const status = ErrorStatus(
    message: longErrorTitle,
    canRetry: true,
    actions: [.playOffline],
  );

  for (final size in [compactWindow, wideWindow]) {
    testWidgets('a title too long for its card is cut, and scrolls only while '
        'the card or a button in it has the focus, at ${size.width}', (
      tester,
    ) async {
      final stage = PageStateStage(tester, size: size, allowsMotion: true);
      await stage.show(status);

      Future<void> expectCut() async {
        expect(_cutTexts(tester), hasLength(1));
        expect(await _moves(tester, stage), isFalse);
        expect(_timesSpoken(tester), 1);
      }

      await expectCut();
      for (final place in ['the card', 'Try again', 'Play offline']) {
        await pressKey(tester, LogicalKeyboardKey.tab);
        expect(_cutTexts(tester), isEmpty, reason: place);
        expect(await _moves(tester, stage), isTrue, reason: place);
        expect(_timesSpoken(tester), 1, reason: place);
      }
      primaryFocus!.unfocus();
      await tester.pump();
      await expectCut();
      expect(stage.reports, isEmpty);
    });
  }

  testWidgets('a title too long wraps where motion is not allowed, so that all '
      'of it can be read', (tester) async {
    setTextScale(tester, 1.3);
    final stage = PageStateStage(tester, size: const Size(320, 844));
    const reason = 'It is damaged.';
    await stage.show(
      const ErrorStatus(
        message: longErrorTitle,
        reason: reason,
        canRetry: true,
      ),
    );

    final card = await stage.card;
    final reasonTop = lineOnPage(tester, reason).top;
    final title = [
      for (final line in linesOf(tester, pageFinder))
        if (longErrorTitle.contains(line.text)) line,
    ];
    expect(title.map((line) => line.text).join(' '), longErrorTitle);
    for (final (:text, :rect) in title) {
      expect(rect.left, greaterThan(card.left), reason: text);
      expect(rect.right, lessThan(card.right), reason: text);
      expect(rect.bottom, lessThanOrEqualTo(reasonTop + 0.1), reason: text);
    }
    expect(_cutTexts(tester), isEmpty);
    expect(_timesSpoken(tester), 1);
    expect(tester.takeException(), isNull);

    await pressKey(tester, LogicalKeyboardKey.tab);
    expect(await _moves(tester, stage), isFalse);
  });
}

void _wrappedTitleTests() {
  for (final size in [const Size(320, 844), wideWindow]) {
    testWidgets('a title that wraps keeps clear of the button below it, at '
        '${size.width}', (tester) async {
      setTextScale(tester, 1.3);
      final stage = PageStateStage(tester, size: size);
      await stage.show(
        const ErrorStatus(message: longErrorTitle, canRetry: true),
      );

      final lastLine = linesOf(
        tester,
        pageFinder,
      ).lastWhere((line) => longErrorTitle.endsWith(line.text));
      final button = tester.getRect(buttonCalled('Try again'));
      expect(button.top - lastLine.rect.bottom, inInclusiveRange(10, 20));
    });
  }
}

final _shownRings = find.byWidgetPredicate(
  (widget) => widget is FocusRing && widget.isShown,
);

void _cardTests() {
  testWidgets('the card of an error without buttons takes the focus by Tab, '
      'with a ring, and by a press on its paper', (tester) async {
    final stage = PageStateStage(tester, allowsMotion: true);
    const status = ErrorStatus(message: longErrorTitle, canRetry: false);
    await stage.show(status);
    final card = await stage.card;

    await pressKey(tester, LogicalKeyboardKey.tab);
    final ring = tester.getRect(_shownRings);
    expect(ring.center.dx, closeTo(card.center.dx, 6));
    expect(ring.width, closeTo(card.width, 16));

    // The focus stays where it is, and only its ring goes.
    await tester.tapAt(card.centerLeft + const Offset(10, 0));
    await tester.pump();
    expect(_shownRings, findsNothing);
    expect(_cutTexts(tester), isEmpty);

    primaryFocus!.unfocus();
    await tester.pump();
    expect(_cutTexts(tester), hasLength(1));
    await tester.tapAt(card.centerLeft + const Offset(10, 0));
    await tester.pump();
    expect(_cutTexts(tester), isEmpty);
    expect(await _moves(tester, stage), isTrue);
  });

  testWidgets('the ring is round the card of an error or round the one of its '
      'buttons that has the focus, never both', (tester) async {
    final stage = PageStateStage(tester);
    await stage.show(const ErrorStatus(message: _failure, canRetry: true));
    final card = await stage.card;

    await pressKey(tester, LogicalKeyboardKey.tab);
    expect(_shownRings, findsOneWidget);
    expect(tester.getRect(_shownRings).width, closeTo(card.width, 16));

    await pressKey(tester, LogicalKeyboardKey.tab);
    expect(_shownRings, findsOneWidget);
    final ring = tester.getRect(_shownRings);
    expect(ring.width, lessThan(card.width - 20));
    final button = tester.getRect(buttonCalled('Try again')).inflate(10);
    expect(button.expandToInclude(ring), button);
  });

  testWidgets('the card of an error lets nothing behind it show through, is '
      '600 pixels wide at most and has 16 beside it on compact', (
    tester,
  ) async {
    const behind = Color(0xFF00FF00);
    for (final (size, left, right) in [
      (compactWindow, 16.0, 374.0),
      (const Size(700, 800), 50.0, 650.0),
      (wideWindow, 340.0, 940.0),
    ]) {
      final stage = PageStateStage(tester, size: size, ground: behind);
      await stage.show(const ErrorStatus(message: _failure, canRetry: true));

      final card = await stage.card;
      expect(card.left, closeTo(left, 3), reason: '$size');
      expect(card.right, closeTo(right, 3), reason: '$size');
      // The torn edges and the tape at the corners are left out.
      final inside = Rect.fromLTRB(
        card.left + 6,
        card.top + 40,
        card.right - 6,
        card.bottom - 10,
      );
      expect((await stage.pixels).coloursIn(inside), isNot(contains(behind)));
    }
  });
}

final _covers = find.byType(CoverShimmer);
final _names = find.byType(NameShimmer);
final _rows = find.byType(RowShimmer);

List<Rect> _rectsOf(WidgetTester tester, Finder parts) => [
  for (var i = 0; i < parts.evaluate().length; i++) tester.getRect(parts.at(i)),
];

/// Expects a strip of tape in the middle of the top edge of each of [covers],
/// the first rising to the right and each one after it turned clockwise by a
/// little more.
Future<void> _expectTapeInTheMiddle(
  PageStateStage stage,
  List<Rect> covers,
) async {
  final pixels = await stage.pixels;
  final ground = OsmlTokens.dark.color(.background);
  for (final (index, cover) in covers.indexed) {
    // Between the crop marks, above what shimmers on the cover.
    Rect? tapeIn(double left, double right) => pixels.boundsOf(
      Rect.fromLTRB(left, cover.top - 20, right, cover.top - 3),
      (color) => colourDistance(color, ground) > 0.05,
    );
    final middle = cover.center.dx;
    final strip = tapeIn(cover.left + 12, cover.right - 12)!;
    expect(strip.center.dx, closeTo(middle, 2), reason: 'cover $index');
    expect(strip.width, closeTo(0.4 * cover.width, 4), reason: 'cover $index');

    final aside = 0.13 * cover.width;
    final leftEnd = tapeIn(middle - aside - 4, middle - aside + 4)!;
    final rightEnd = tapeIn(middle + aside - 4, middle + aside + 4)!;
    final degrees = -3 + 1.5 * index;
    expect(
      rightEnd.top - leftEnd.top,
      closeTo(2 * aside * math.tan(degrees * math.pi / 180), 1.5),
      reason: 'cover $index',
    );
  }
}

void _shapeTests() {
  testWidgets('covers that load are one row, as many as fit the width, each '
      'with its names below it', (tester) async {
    for (final (width, count) in [
      (320.0, 2),
      (390.0, 3),
      (700.0, null),
      (1280.0, 7),
    ]) {
      final stage = PageStateStage(tester, size: Size(width, 844));
      await stage.show(
        const LoadingStatus(),
        loading: const LoadingLook(shape: .covers),
      );

      final reason = 'at $width';
      final covers = _rectsOf(tester, _covers);
      if (count != null) expect(covers, hasLength(count), reason: reason);
      expect({for (final cover in covers) cover.top}, hasLength(1));
      expect(covers.first.left, greaterThanOrEqualTo(18), reason: reason);
      expect(covers.last.right, lessThan(width - 17.9), reason: reason);
      final step = covers[1].left - covers[0].left;
      expect(covers.last.right + step, greaterThan(width - 40), reason: reason);

      final names = _rectsOf(tester, _names);
      expect(names, hasLength(covers.length), reason: reason);
      for (final (index, name) in names.indexed) {
        expect(name.left, closeTo(covers[index].left, 0.1), reason: reason);
        expect(
          name.top - covers[index].bottom,
          inInclusiveRange(0, 20),
          reason: reason,
        );
      }
      await _expectTapeInTheMiddle(stage, covers);
      expect(_rows, findsNothing);
      expect({
        for (final cover in tester.widgetList<CoverShimmer>(_covers))
          cover.seed,
      }, hasLength(covers.length));
    }
  });

  testWidgets('rows that load are five, three on a wide page, one below the '
      'other and each printed otherwise', (tester) async {
    for (final (width, count) in [(390.0, 5), (700.0, 5), (1280.0, 3)]) {
      final stage = PageStateStage(tester, size: Size(width, 844));
      await stage.show(
        const LoadingStatus(),
        loading: const LoadingLook(shape: .rows),
      );

      final rows = _rectsOf(tester, _rows);
      expect(rows, hasLength(count), reason: 'at $width');
      for (final (index, row) in rows.indexed) {
        expect(row.top - rows.first.top, closeTo(46 * index, 0.1));
      }
      expect(_covers, findsNothing);
      expect({
        for (final row in tester.widgetList<RowShimmer>(_rows)) row.seed,
      }, hasLength(count));
    }
  });

  testWidgets('the label stands above the line, and the sentence below the '
      'shimmer or, without one, below the line', (tester) async {
    const sentence = 'Covers and titles appear as they arrive.';
    final stage = PageStateStage(tester);
    for (final (shape, shimmer) in [
      (LoadingShape.none, null),
      (LoadingShape.covers, _names),
      (LoadingShape.rows, _rows),
    ]) {
      await stage.show(
        const LoadingStatus(done: 12, total: 80),
        loading: LoadingLook(
          label: 'Loading your library…',
          shape: shape,
          sentence: sentence,
        ),
      );

      final line = tester.getRect(_progress);
      double topOf(String words) => lineOnPage(tester, words).top;
      expect(topOf('Loading your library…'), lessThan(line.top));
      expect(topOf('12 of 80 tracks'), lessThan(line.top));
      final above = shimmer == null ? line : tester.getRect(shimmer.last);
      expect(above.top, greaterThanOrEqualTo(line.top), reason: shape.name);
      expect(
        topOf(sentence),
        greaterThanOrEqualTo(above.bottom - 1),
        reason: shape.name,
      );
    }
  });
}

void _smudgeTests() {
  testWidgets(
    'an empty page has two smudges on a wide layout and one on a '
    'narrower one, an error one on each side of its card on a wide layout only',
    (tester) async {
      for (final (width, empty, error) in [
        (390.0, 1, 0),
        (999.0, 1, 0),
        (1000.0, 2, 2),
        (1280.0, 2, 2),
      ]) {
        final stage = PageStateStage(tester, size: Size(width, 800));
        await stage.show(const EmptyStatus(message: 'No singles'));
        expect(find.byType(Smudge), findsNWidgets(empty), reason: 'at $width');
        await stage.show(const EmptyStatus());
        expect(find.byType(Smudge), findsNWidgets(empty), reason: 'at $width');

        await stage.show(const ErrorStatus(message: _failure, canRetry: true));
        expect(find.byType(Smudge), findsNWidgets(error), reason: 'at $width');
        if (width < 1280) continue;
        final card = await stage.card;
        final middles = [
          for (final smudge in _rectsOf(tester, find.byType(Smudge)))
            smudge.center.dx,
        ]..sort();
        expect(middles.first, lessThan(card.left));
        expect(middles.last, greaterThan(card.right));
      }
    },
  );

  testWidgets('no smudge of an empty page is behind its cover place where a '
      'docked queue narrows a wide page', (tester) async {
    final stage = PageStateStage(tester, size: wideWindow, besidePage: 440);
    await stage.show(const EmptyStatus());

    final smudges = _rectsOf(tester, find.byType(Smudge));
    expect(smudges, hasLength(2));
    final place = tester.getRect(find.byType(CrossedCoverPlace));
    expect(place.center.dx, closeTo(420, 1));
    for (final smudge in smudges) {
      expect(smudge.overlaps(place), isFalse, reason: '$smudge');
    }
  });
}
