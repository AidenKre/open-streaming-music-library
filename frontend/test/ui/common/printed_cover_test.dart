// Covers that are printed: when a print is made, how large, what stands in its
// place until then and when it fails, and what is stored.
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/services/settings_service.dart';
import 'package:frontend/ui/common/cover.dart';
import 'package:frontend/ui/common/item_cover.dart';
import 'package:frontend/ui/common/printed_cover.dart';
import 'package:frontend/ui/design/cover_print.dart';
import 'package:frontend/ui/design/tokens.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/osml_themes.dart';
import '../../helpers/run_async_until.dart';
import '../design/print_stage.dart';
import 'cover_stage.dart';

const _green = Color(0xFF00FF00);
const _blue = Color(0xFF0000FF);

/// The colours of the picture itself.
final _hasStripes = containsAll(const [Color(0xFFFF0000), _green, _blue]);

/// Inside the first cover of a stage.
final _firstCover = (coverCorner & const Size(60, 60)).deflate(5);

void main() {
  setUpAll(loadAppFonts);

  _settingTests();
  _waitingTests();
  _resizeTests();
  _leavingTests();
  _passedTests();
  _failingTests();
  _storingTests();
  _clearedTests();
  _themeTests();
  _inkTests();
}

CoverStage _stage(
  WidgetTester tester, {
  Iterable<int> ids = const [1, 2, 3, 4],
  double pixelRatio = 1,
  CoverStyle style = .asciiFullColor,
}) {
  final picture = stripes();
  return CoverStage(
    tester,
    pixelRatio: pixelRatio,
    style: style,
    ready: {for (final id in ids) id: picture},
  );
}

Future<Set<Color>> _shownColours(WidgetTester tester) async =>
    (await stagePixels(tester)).coloursIn(_firstCover);

void _settingTests() {
  for (final (stored, prints) in [(null, 1), ('plain', 0)]) {
    testWidgets('a device whose stored cover style is $stored has $prints of '
        'its covers printed in full colour', (tester) async {
      SharedPreferences.setMockInitialValues({'settings.coverStyle': ?stored});
      final stage = CoverStage(tester, style: null, ready: {1: stripes()});

      await stage.show(const [Cover(1)]);
      // Nothing is loaded in a style that may be the wrong one.
      expect(lookOf(tester), {CoverLook.shimmer});
      expect(stage.covers.loads, isEmpty);

      if (prints == 1) {
        await stage.untilPrinting(1);
        expect(stage.prints.drawings.single, printInFullColour);
        stage.prints.finish(_green);
      }
      await stage.untilLook(coverOf(1), .picture);
      expect(stage.prints.jobs, hasLength(prints));
      expect(await _shownColours(tester), prints == 1 ? {_green} : _hasStripes);
    });
  }

  testWidgets('without a cover the placeholder stands there, and nothing is '
      'loaded or printed', (tester) async {
    final stage = _stage(tester);
    await stage.show(const [Cover(null), Cover(1)]);
    await stage.untilPrinting(1);

    expect(lookOf(tester, coverOf(null)), {CoverLook.placeholder});
    expect(stage.covers.loadedIds, [1]);
    expect(stage.prints.seeds, [1]);
  });
}

void _waitingTests() {
  testWidgets('while its print is held back a cover shimmers, square or round, '
      'and the print fills its shape when it is there', (tester) async {
    for (final shape in CoverShape.values) {
      final stage = _stage(tester);
      await stage.show([Cover(1, shape: shape)]);
      await stage.untilPrinting(1);
      await tester.pump(const Duration(seconds: 5));
      expect(lookOf(tester), {CoverLook.shimmer});

      stage.prints.finish(_green);
      await stage.untilLook(coverOf(1), .picture);

      expect(await _shownColours(tester), contains(_green));
      final pixels = await stagePixels(tester);
      expect(
        pixels.coloursIn(coverCorner & const Size(6, 6)),
        shape == .square ? {_green} : isNot(contains(_green)),
      );
      imageCache.clear();
      await tester.pumpWidget(const SizedBox.shrink());
    }
  });

  testWidgets('each size on the screen gets a print with characters of its '
      'own, and all covers of a size the same masks', (tester) async {
    final stage = _stage(tester, pixelRatio: 2);
    await stage.show([
      const Cover(1),
      const Cover(2),
      const OverflowBox(
        alignment: Alignment.topLeft,
        minWidth: 354,
        maxWidth: 354,
        minHeight: 354,
        maxHeight: 354,
        child: Cover(1),
      ),
    ], size: 40);
    for (var print = 1; print <= 3; print++) {
      await stage.untilPrinting(print);
      stage.prints.finish(_green);
    }
    await stage.untilLook(find.byType(Cover), .picture);

    final jobs = stage.prints.jobs;
    expect(
      [for (final job in jobs) (job.seed, job.size)],
      unorderedEquals([
        (1, (width: 80, columns: 17)),
        (2, (width: 80, columns: 17)),
        (1, (width: 720, columns: 94)),
      ]),
    );
    final small = [
      for (final job in jobs)
        if (job.size.width == 80) job.masks,
    ];
    final large = jobs.firstWhere((job) => job.size.width == 720).masks;
    expect(small.last, same(small.first));
    expect(large.height, greaterThan(small.first.height));
  });

  testWidgets('a cover that gets another id while it is printed never shows '
      'the old print', (tester) async {
    final stage = _stage(tester);
    await stage.show(const [Cover(1)]);
    await stage.untilPrinting(1);
    await stage.show(const [Cover(2)]);

    stage.prints.finish(_blue);
    await stage.untilPrinting(2);
    expect(lookOf(tester), {CoverLook.shimmer});
    stage.prints.finish(_green);
    await stage.untilLook(coverOf(2), .picture);

    expect(stage.prints.seeds, [1, 2]);
    expect(await _shownColours(tester), {_green});
  });
}

void _resizeTests() {
  testWidgets(
    'a printed cover that gets another size keeps its print until the '
    'new one is there, also for what holds it, and one with another id or '
    'style does not',
    (tester) async {
      final stage = _stage(tester);
      final held = ShownPrint();
      addTearDown(held.dispose);
      Widget cover(int? id) => ShownPrintScope(shown: held, child: Cover(id));
      Future<int> untilWide(int width) async {
        await runAsyncUntil(
          tester,
          () => held.value?.width == width,
          reason: 'a print $width wide',
        );
        return pictureIn(tester)!.width;
      }

      await stage.show([cover(1)], size: 64);
      await stage.untilPrinting(1);
      stage.prints.finish(_green);
      expect(await untilWide(64), 64);

      await stage.show([cover(1)], size: 80);
      await stage.untilPrinting(2);
      expect(lookOf(tester), {CoverLook.picture});
      expect((pictureIn(tester)!.width, held.value?.width), (64, 64));
      stage.prints.finish(_blue);
      expect(await untilWide(80), 80);

      final restyled = _stage(tester, style: .asciiThemeInks);
      await restyled.show([cover(1)], size: 80);
      await tester.pump();
      expect(lookOf(tester), {CoverLook.shimmer});
      expect(held.value, isNull);
      await restyled.untilPrinting(1);
      restyled.prints.finish(_green);
      expect(await untilWide(80), 80);

      await restyled.show([cover(2)], size: 80);
      expect(lookOf(tester), {CoverLook.shimmer});
      expect(held.value, isNull);
      await restyled.untilPrinting(2);
      restyled.prints.finish(_blue);
      expect(await untilWide(80), 80);

      await restyled.show([cover(null)], size: 80);
      expect(lookOf(tester), {CoverLook.placeholder});
      expect(held.value, isNull);
      await restyled.show([cover(2)], size: 80);
      expect(await untilWide(80), 80);

      restyled.covers.ready.remove(2);
      final loads = restyled.covers.loads.length;
      await restyled.show([cover(2)], size: 100);
      await runAsyncUntil(
        tester,
        () => restyled.covers.loads.length > loads,
        reason: 'the picture for the larger print to load',
      );
      expect(held.value?.width, 80);
      await restyled.fail(2);
      await restyled.untilLook(coverOf(2), .placeholder);
      expect(held.value, isNull);
    },
  );
}

void _leavingTests() {
  testWidgets('a print that ends after its cover has gone and the pictures in '
      'memory were dropped is let go without an error', (tester) async {
    final stage = _stage(tester);
    await stage.show(const [Cover(1)]);
    await stage.untilPrinting(1);
    // As when the device runs short of memory.
    imageCache
      ..clear()
      ..clearLiveImages();
    await stage.show(const []);

    stage.prints.finish(_green);
    await runAsyncUntil(
      tester,
      () => stage.covers.drawn.isNotEmpty,
      reason: 'the print to be stored',
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('a cover that left the screen before its print began gets none, '
      'until it is shown again', (tester) async {
    final stage = _stage(tester);
    await stage.show(const [Cover(1), Cover(2), Cover(3)]);
    await stage.untilPrinting(1);

    await stage.show(const [Cover(1), Cover(3)]);
    stage.prints.finish(_green);
    await stage.untilPrinting(2);
    stage.prints.finish(_green);
    await stage.untilLook(coverOf(3), .picture);
    expect(stage.prints.seeds, [1, 3]);

    await stage.show(const [Cover(2)]);
    await stage.untilPrinting(3);
    stage.prints.finish(_green);
    await stage.untilLook(coverOf(2), .picture);
    expect(stage.prints.seeds, [1, 3, 2]);
  });

  testWidgets('a cover that is in two places and leaves one is still printed', (
    tester,
  ) async {
    final stage = _stage(tester);
    await stage.show(const [Cover(1), Cover(2), Cover(2)]);
    await stage.untilPrinting(1);
    await stage.show(const [Cover(1), Cover(2)]);

    stage.prints.finish(_green);
    await stage.untilPrinting(2);
    stage.prints.finish(_green);
    await stage.untilLook(coverOf(2), .picture);
    expect(stage.prints.seeds, [1, 2]);
  });
}

void _passedTests() {
  testWidgets('of the printed covers on a page that is flung only those are '
      'loaded where it starts and where it stops, once each', (tester) async {
    final stage = _stage(tester, ids: const []);
    final page = ScrollController();
    addTearDown(page.dispose);
    await stage.show([
      ListView.builder(
        controller: page,
        itemExtent: 100,
        itemBuilder: (_, index) => Center(
          child: SizedBox.square(
            dimension: 64,
            child: ItemCover(child: Cover(index)),
          ),
        ),
      ),
    ], size: 400);
    List<int> loaded() => stage.covers.loadedIds;
    await runAsyncUntil(
      tester,
      () => loaded().contains(3),
      reason: 'the covers in sight to load',
    );
    final atStart = [...loaded()];

    page
        .animateTo(
          20000,
          duration: const Duration(seconds: 1),
          curve: Curves.linear,
        )
        .ignore();
    await tester.pump();
    for (var frame = 1; frame < 20; frame++) {
      await tester.pump(const Duration(milliseconds: 50));
      expect(loaded(), atStart, reason: 'at ${page.offset}');
    }
    expect(page.offset, greaterThan(15000));
    await tester.pump(const Duration(milliseconds: 100));
    await runAsyncUntil(
      tester,
      () => loaded().contains(203),
      reason: 'the covers where the page stops to load',
    );

    final atEnd = loaded().skip(atStart.length);
    // The covers of the last frame before the stop, from 187 on, are still
    // there when the page stands.
    expect(atEnd, everyElement(greaterThan(186)));
    expect(atEnd, containsAll([200, 201, 202, 203]));
    expect(loaded().toSet(), hasLength(loaded().length));
  });
}

void _failingTests() {
  testWidgets('a print that fails leaves the plain picture, and is tried again '
      'only when the cover is shown anew', (tester) async {
    final stage = _stage(tester);
    Future<void> show({required bool ticking}) =>
        stage.show([TickerMode(enabled: ticking, child: const Cover(1))]);
    await show(ticking: true);
    await stage.untilPrinting(1);
    stage.prints.fail();
    await stage.untilLook(coverOf(1), .picture);
    expect(await _shownColours(tester), _hasStripes);

    // As a tab does that is left and opened again.
    await show(ticking: false);
    await show(ticking: true);
    await stage.reconnect();
    // Its print would come before that of the next one.
    await stage.show([
      const TickerMode(enabled: true, child: Cover(1)),
      const Cover(2),
    ]);
    await stage.untilPrinting(2);
    expect(stage.prints.seeds, [1, 2]);
    stage.prints.finish(_blue);

    await stage.show(const []);
    await stage.show(const [Cover(1)]);
    await stage.untilPrinting(3);
    stage.prints.finish(_green);
    await stage.untilLook(coverOf(1), .picture);
    expect(await _shownColours(tester), {_green});
  });

  testWidgets('after a print that failed a cover with another id shimmers '
      'until its own print is there', (tester) async {
    final stage = _stage(tester);
    await stage.show(const [Cover(1)]);
    await stage.untilPrinting(1);
    stage.prints.fail();
    await stage.untilLook(coverOf(1), .picture);

    await stage.show(const [Cover(2)]);
    await stage.untilPrinting(2);
    expect(lookOf(tester), {CoverLook.shimmer});

    stage.prints.finish(_green);
    await stage.untilLook(coverOf(2), .picture);
    expect(await _shownColours(tester), {_green});
  });

  testWidgets('a picture that is not reached leaves the placeholder, and is '
      'printed when the connection returns', (tester) async {
    final stage = _stage(tester, ids: const []);
    await stage.show(const [Cover(1)]);
    await runAsyncUntil(
      tester,
      () => stage.covers.loads.isNotEmpty,
      reason: 'the picture to load',
    );
    await stage.fail(1);
    await stage.untilLook(coverOf(1), .placeholder);

    await stage.reconnect();
    await runAsyncUntil(
      tester,
      () => stage.covers.loads.length == 2,
      reason: 'the picture to load again',
    );
    expect(lookOf(tester), {CoverLook.shimmer});
    await stage.arrive(1, stripes());
    await stage.untilPrinting(1);
    stage.prints.finish(_green);
    await stage.untilLook(coverOf(1), .picture);
    expect(await _shownColours(tester), {_green});
  });
}

void _storingTests() {
  testWidgets('a cover that was printed once is shown from the cache in a '
      'later run, without its picture and without a print', (tester) async {
    final stage = _stage(tester);
    await stage.show(const [Cover(1)]);
    await stage.untilPrinting(1);
    stage.prints.finish(_green);
    await runAsyncUntil(
      tester,
      () => stage.covers.drawn.isNotEmpty,
      reason: 'the print to be stored',
    );
    expect(stage.covers.drawn.keys, ['1#asciiFullColor@64/27']);

    await stage.show(const []);
    imageCache
      ..clear()
      ..clearLiveImages();
    await stage.show(const [Cover(1)]);
    await stage.untilLook(coverOf(1), .picture);

    expect(await _shownColours(tester), {_green});
    expect(stage.prints.jobs, hasLength(1));
    expect(stage.covers.loads, hasLength(1));
  });

  testWidgets('a stored print that is damaged is made anew', (tester) async {
    final stage = _stage(tester);
    stage.covers.drawn['1#asciiFullColor@64/27'] = Uint8List(9);

    await stage.show(const [Cover(1)]);
    await stage.untilPrinting(1);
    stage.prints.finish(_green);
    await stage.untilLook(coverOf(1), .picture);

    expect(await _shownColours(tester), {_green});
    await runAsyncUntil(
      tester,
      () => stage.covers.drawn.values.single.length > 9,
      reason: 'the new print to be stored',
    );
  });
}

void _clearedTests() {
  testWidgets('a print is shown but not stored when the cache was cleared '
      'while it was made', (tester) async {
    final stage = _stage(tester);
    await stage.show(const [Cover(1)]);
    await stage.untilPrinting(1);

    stage.covers.clears++;
    stage.prints.finish(_green);
    await stage.untilLook(coverOf(1), .picture);
    await runAsyncUntil(
      tester,
      () => stage.covers.refused.isNotEmpty,
      reason: 'the print to be refused',
    );

    expect(await _shownColours(tester), {_green});
    expect(stage.covers.drawn, isEmpty);
  });
}

void _themeTests() {
  testWidgets('a printed cover looks the same in both themes, and a change of '
      'the theme prints nothing', (tester) async {
    final stage = _stage(tester);
    await stage.show(const [Cover(1)]);
    await stage.untilPrinting(1);
    stage.prints.finish(_green);
    await stage.untilLook(coverOf(1), .picture);
    final ui.Image dark = pictureIn(tester)!;

    await stage.show(const [Cover(1)], tokens: OsmlTokens.light);
    expect(pictureIn(tester)!.isCloneOf(dark), isTrue);
    await stage.show(const [Cover(1), Cover(2)], tokens: OsmlTokens.light);
    await stage.untilPrinting(2);

    expect(stage.prints.seeds, [1, 2]);
  });

  testWidgets(
    'a print that is partly clear lies on the paper of the dark theme '
    'in both themes, and fills a round shape no further',
    (tester) async {
      final stage = _stage(tester);
      const row = [Cover(1), Cover(1, shape: .round)];
      await stage.show(row);
      await stage.untilPrinting(1);
      stage.prints.finish(const Color(0x8000FF00));
      await stage.untilLook(find.byType(Cover), .picture);

      for (final tokens in osmlThemes.values) {
        await stage.show(row, tokens: tokens);
        final pixels = await stagePixels(tester);
        final round = _firstCover.shift(const Offset(80, 0));
        for (final place in [_firstCover, round.deflate(15)]) {
          // Half of (9, 9, 11), and half of the green.
          final Color(:r, :g, :b) = pixels.coloursIn(place).single;
          expect(r * 255, closeTo(4.5, 1));
          expect(g * 255, closeTo(132.5, 1));
          expect(b * 255, closeTo(5.5, 1));
        }
        expect(
          pixels.coloursIn(
            coverCorner + const Offset(80, 0) & const Size(6, 6),
          ),
          {tokens.color(.background)},
        );
      }
    },
  );
}

void _inkTests() {
  testWidgets("a cover in the theme's inks is printed in those of the dark "
      'theme while the app is light, and a change of the theme prints '
      'nothing', (tester) async {
    final stage = _stage(tester, style: .asciiThemeInks);
    const row = [Cover(null), Cover(1)];
    await stage.show(row, tokens: OsmlTokens.light);
    await stage.untilPrinting(1);

    expect(stage.prints.drawings.single, printInTwoInks);
    final job = stage.prints.jobs.single;
    expect(job.inks, (
      text: const Color(0xFFDAD7D0),
      first: const Color(0xFF7898D4),
      second: const Color(0xFFB27AAA),
    ));
    stage.prints.finish(_green);
    await stage.untilLook(coverOf(1), .picture);
    final ui.Image light = pictureIn(tester, coverOf(1))!;

    await stage.show(row);
    expect(pictureIn(tester, coverOf(1))!.isCloneOf(light), isTrue);
    await stage.show([...row, const Cover(2)]);
    await stage.untilPrinting(2);

    expect(stage.prints.seeds, [1, 2]);
    expect(stage.prints.jobs.last.inks, job.inks);
    expect(lookOf(tester, coverOf(null)), {CoverLook.placeholder});
    expect(stage.covers.loadedIds, [1, 2]);
  });

  testWidgets("a cover in the theme's inks is stored as such, and the one "
      'stored in full colour is not taken for it', (tester) async {
    final stage = _stage(tester, style: .asciiThemeInks);
    final other = Uint8List(9);
    stage.covers.drawn['1#asciiFullColor@64/27'] = other;

    await stage.show(const [Cover(1)]);
    await stage.untilPrinting(1);
    stage.prints.finish(_green);
    await runAsyncUntil(
      tester,
      () => stage.covers.drawn.length == 2,
      reason: 'the print to be stored',
    );

    expect(stage.covers.drawn.keys, [
      '1#asciiFullColor@64/27',
      '1#asciiThemeInks@64/27',
    ]);
    expect(stage.covers.drawn.values.first, same(other));
  });
}
