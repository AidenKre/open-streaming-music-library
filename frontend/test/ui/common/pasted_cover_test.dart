// The two shifted prints of a cover that is held on the page: which covers have
// them, when they come and go, and what they leave alone.
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/services/app_settings.dart';
import 'package:frontend/ui/common/cover.dart';
import 'package:frontend/ui/common/item_cover.dart';
import 'package:frontend/ui/design/tokens.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/new_images.dart';
import '../../helpers/run_async_until.dart';
import '../design/print_stage.dart';
import 'cover_stage.dart';

const _green = Color(0xFF00FF00);

void main() {
  setUpAll(loadAppFonts);

  _whichTests();
  _changeTests();
  _untouchedTests();
  _countTests();
}

CoverStage _stage(
  WidgetTester tester, {
  Iterable<int> ids = const [1, 2, 3],
  CoverStyle style = .asciiFullColor,
}) {
  final picture = stripes();
  return CoverStage(
    tester,
    style: style,
    ready: {for (final id in ids) id: picture},
  );
}

ItemCover _held(int? id, {CoverShape shape = .square}) => ItemCover(
  shape: shape,
  child: Cover(id, shape: shape),
);

/// Which of the covers in the row of a [CoverStage], each [size] pixels wide,
/// have the blue print at their right side and the mauve one at their left. A
/// cover with only one of them fails.
Future<List<int>> _pastedIn(
  WidgetTester tester, {
  required int count,
  required double size,
}) async {
  final pixels = await stagePixels(tester);
  final pasted = <int>[];
  for (var index = 0; index < count; index++) {
    final place =
        coverCorner.translate(index * (size + 20), 0) & Size.square(size);
    final Rect(:left, :right, center: Offset(:dy)) = place;
    // Clear of the marks at the corners. The turn moves a side by a pixel.
    final (top, bottom) = (dy - size * 0.3, dy + size * 0.3);
    final blue = pixels.boundsOf(
      Rect.fromLTRB(right + 2, top, right + 8, bottom),
      isBlue,
    );
    final mauve = pixels.boundsOf(
      Rect.fromLTRB(left - 8, top, left - 2, bottom),
      isMauve,
    );
    expect(blue == null, mauve == null, reason: 'both or none at $index');
    if (blue != null) pasted.add(index);
  }
  return pasted;
}

void _whichTests() {
  testWidgets('only a printed square cover with crop marks has the shifted '
      'prints: no round one, none without a picture or while it loads, none in '
      'a row and none that nothing holds', (tester) async {
    final stage = _stage(tester);
    final row = [
      _held(1),
      _held(1, shape: .round),
      _held(null),
      _held(9),
      const Cover(1),
    ];
    await stage.show(row, size: 100);
    await stage.untilPrinting(1);
    stage.prints.finish(_green);
    await stage.untilLook(coverOf(1), .picture);

    expect(lookOf(tester, coverOf(9)), {CoverLook.shimmer});
    expect(await _pastedIn(tester, count: 5, size: 100), [0]);

    for (final (id, size, pasted) in [
      (2, 59.0, <int>[]),
      (3, 60.0, [0]),
    ]) {
      await stage.show([_held(id)], size: size);
      await stage.untilPrinting(id);
      stage.prints.finish(_green);
      await stage.untilLook(coverOf(id), .picture);
      expect(
        await _pastedIn(tester, count: 1, size: size),
        pasted,
        reason: '$size pixels wide',
      );
    }
  });
}

void _changeTests() {
  testWidgets('the shifted prints come and go with the print of the cover, '
      'whatever else it shows between', (tester) async {
    final stage = _stage(tester);
    Future<bool> isPasted(int? id, CoverLook look) async {
      expect(lookOf(tester, coverOf(id)), {look});
      return (await _pastedIn(tester, count: 1, size: 100)).isNotEmpty;
    }

    await stage.show([_held(1)], size: 100);
    await stage.untilPrinting(1);
    expect(await isPasted(1, .shimmer), isFalse);
    stage.prints.finish(_green);
    await stage.untilLook(coverOf(1), .picture);
    expect(await isPasted(1, .picture), isTrue);

    await stage.show([_held(2)], size: 100);
    expect(await isPasted(2, .shimmer), isFalse);
    await stage.untilPrinting(2);
    stage.prints.fail();
    await stage.untilLook(coverOf(2), .picture);
    expect(await isPasted(2, .picture), isFalse, reason: 'the plain picture');

    // Its print is still there.
    await stage.show([_held(1)], size: 100);
    expect(await isPasted(1, .picture), isTrue);

    // The print of 3 is asked for and is done when 3 is gone.
    await stage.show([_held(3)], size: 100);
    await stage.untilPrinting(3);
    await stage.show([_held(null)], size: 100);
    stage.prints.finish(_green);
    await runAsyncUntil(
      tester,
      () => stage.covers.drawn.keys.any((key) => key.startsWith('3#')),
      reason: 'the print of 3 to be stored',
    );
    expect(await isPasted(null, .placeholder), isFalse);
    expect(stage.prints.seeds, [1, 2, 3]);
  });

  testWidgets('a cover in the style of the plain picture has none, and gets '
      'them when it is printed', (tester) async {
    for (final (style, isPasted) in [
      (CoverStyle.plain, false),
      (CoverStyle.asciiFullColor, true),
    ]) {
      final stage = _stage(tester, style: style);
      await stage.show([_held(1)], size: 100);
      if (isPasted) {
        await stage.untilPrinting(1);
        stage.prints.finish(_green);
      }
      await stage.untilLook(coverOf(1), .picture);
      expect(
        await _pastedIn(tester, count: 1, size: 100),
        hasLength(isPasted ? 1 : 0),
        reason: style.name,
      );
    }
  });
}

void _untouchedTests() {
  testWidgets('the shifted prints leave the cover its box and its spoken text, '
      'and a press on them goes to what is behind', (tester) async {
    final stage = _stage(tester);
    final pressed = <String>[];
    await stage.show([
      Stack(
        children: [
          Positioned.fill(
            child: GestureDetector(
              behavior: .opaque,
              onTap: () => pressed.add('behind'),
            ),
          ),
          Positioned(
            left: 50,
            top: 50,
            width: 100,
            height: 100,
            child: Semantics(
              label: 'White Room',
              child: GestureDetector(
                onTap: () => pressed.add('cover'),
                child: _held(1),
              ),
            ),
          ),
        ],
      ),
    ], size: 200);
    final place = coverCorner + const Offset(50, 50) & const Size(100, 100);
    await stage.untilPrinting(1);
    stage.prints.finish(_green);
    await stage.untilLook(coverOf(1), .picture);

    final besideIt = place.centerRight + const Offset(3, 0);
    final pixels = await stagePixels(tester);
    expect(
      pixels.boundsOf(Rect.fromCircle(center: besideIt, radius: 1), isBlue),
      isNotNull,
      reason: 'the blue print is where the press goes',
    );
    expect(tester.getRect(find.byType(ItemCover)), place);
    expect(tester.getSize(coverOf(1)), place.size);
    await tester.tapAt(place.center);
    await tester.tapAt(besideIt);
    expect(pressed, ['cover', 'behind']);
    final spoken = tester.getSemantics(find.byType(ItemCover));
    expect(spoken.label, 'White Room');
    expect(spoken.childrenCount, 0);
  });
}

void _countTests() {
  testWidgets('a grid of covers makes one image for each cover that is '
      'scrolled into sight and none after that, and a change of the theme '
      'prints no cover anew', (tester) async {
    final ids = [for (var id = 1; id <= 12; id++) id];
    final stage = _stage(tester, ids: ids);
    // Three rows are in sight and the fourth is built.
    final grid = GridView.count(
      clipBehavior: Clip.none,
      crossAxisCount: 3,
      mainAxisSpacing: 20,
      crossAxisSpacing: 20,
      children: [for (final id in ids) _held(id)],
    );
    await stage.show([grid], size: 340);
    for (final id in ids) {
      await stage.untilPrinting(id);
      stage.prints.finish(_green);
    }
    await runAsyncUntil(
      tester,
      () => stage.covers.drawn.length == ids.length,
      reason: 'every print to be stored',
    );

    final made = countNewImages();
    final position = Scrollable.of(tester.element(coverOf(1))).position;
    Future<void> scroll({required double by}) async {
      for (var frame = 0; frame < 10; frame++) {
        position.jumpTo(position.pixels + by);
        await tester.pump();
      }
    }

    await scroll(by: 12);
    expect(made(), 3);
    await scroll(by: -12);
    await scroll(by: 12);
    await scroll(by: -12);
    expect(made(), 3);

    await stage.show([grid], size: 340, tokens: OsmlTokens.light);
    expect(await _pastedIn(tester, count: 3, size: 100), [0, 1, 2]);
    expect(stage.prints.jobs, hasLength(ids.length));
  });
}
