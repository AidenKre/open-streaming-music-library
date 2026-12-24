import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/ink_marks.dart';
import 'package:frontend/ui/design/shimmer.dart';
import 'package:frontend/ui/design/typed_character.dart';

import '../../helpers/app_fonts.dart';
import 'motion_stage.dart';

void main() {
  _keptCharacterTests();
  _disposedCharacterTests();
  _shimmerTests();
}

/// The layouts drawn by [draw], one for each time a text is drawn.
List<ui.Paragraph> _layoutsDrawnBy(void Function(Canvas canvas) draw) {
  final canvas = TestRecordingCanvas();
  draw(canvas);
  return [
    for (final RecordedInvocation(:invocation) in canvas.invocations)
      if (invocation.memberName == #drawParagraph)
        invocation.positionalArguments.first as ui.Paragraph,
  ];
}

/// Tells the app that the fonts changed, as the engine does.
Future<void> _reportChangedFonts(WidgetTester tester) =>
    tester.binding.defaultBinaryMessenger.handlePlatformMessage(
      SystemChannels.system.name,
      SystemChannels.system.codec.encodeMessage({'type': 'fontsChange'}),
      null,
    );

void _keptCharacterTests() {
  const ink = Color(0xFF102030);
  const combinations = [
    ('a', 10.0, FontWeight.w400, ink),
    ('b', 10.0, FontWeight.w400, ink),
    ('a', 12.0, FontWeight.w400, ink),
    ('a', 10.0, FontWeight.w700, ink),
    ('a', 10.0, FontWeight.w400, Color(0x80102030)),
  ];

  void typeAll(Canvas canvas) {
    for (final (character, size, weight, color) in combinations) {
      typeCharacter(
        canvas,
        character,
        const Offset(20, 20),
        size: size,
        weight: weight,
        color: color,
      );
    }
  }

  // One layout serves all sizes of a mark.
  void strikeAll(Canvas canvas) {
    for (final (character, size, weight, color) in combinations) {
      InkMarks.kept(canvas, weight: weight)
        ..strike(character, const Offset(20, 20), size, color)
        ..dispose();
    }
  }

  testWidgets('each report of changed fonts has every character laid out anew, '
      'once, and frees the layouts from before', (tester) async {
    for (final (draw, layouts) in [(typeAll, 5), (strikeAll, 4)]) {
      final outdated = <ui.Paragraph>{};
      // The second report of two in a row finds nothing kept.
      for (final reports in [1, 2, 1]) {
        final kept = _layoutsDrawnBy(draw);
        expect(kept.toSet(), hasLength(layouts));
        expect(kept.toSet().intersection(outdated), isEmpty);
        expect(_layoutsDrawnBy(draw), kept);
        expect(
          kept.map((layout) => layout.debugDisposed),
          everyElement(isFalse),
        );

        for (var i = 0; i < reports; i++) {
          await _reportChangedFonts(tester);
        }
        expect(
          kept.map((layout) => layout.debugDisposed),
          everyElement(isTrue),
        );
        outdated.addAll(kept);
      }
    }
  });
}

void _disposedCharacterTests() {
  testWidgets('characters that are disposed of are freed, and no longer hear '
      'that the fonts changed', (tester) async {
    final characters = InkCharacters();
    ui.Paragraph strike() => _layoutsDrawnBy(
      (canvas) => characters.strike(
        canvas,
        'a',
        const Offset(20, 20),
        10,
        const Color(0xFF102030),
        weight: FontWeight.w400,
      ),
    ).single;

    final first = strike();
    characters.dispose();
    expect(first.debugDisposed, isTrue);

    final second = strike();
    await _reportChangedFonts(tester);
    expect(second.debugDisposed, isFalse);
    characters.dispose();
    expect(second.debugDisposed, isTrue);
  });
}

void _shimmerTests() {
  testWidgets('a shimmer drawn before the fonts of the app are loaded leaves '
      'none of its letters to a later one', (tester) async {
    Future<List<ui.Paragraph>> drawShimmer(Widget shimmer) async {
      await tester.pumpWidget(
        MotionStage(
          key: UniqueKey(),
          motion: false,
          child: SizedBox(width: 102, height: 102, child: shimmer),
        ),
      );
      final print = tester.renderObject<RenderCustomPaint>(
        find.descendant(
          of: find.byWidget(shimmer),
          matching: find.byType(CustomPaint),
        ),
      );
      return _layoutsDrawnBy((canvas) {
        print.painter!.paint(canvas, print.size);
      });
    }

    const shimmers = [CoverShimmer(), RowShimmer(), NameShimmer()];
    final early = [for (final shimmer in shimmers) await drawShimmer(shimmer)];
    await tester.runAsync(loadAppFonts);

    for (final (i, shimmer) in shimmers.indexed) {
      final late = await drawShimmer(shimmer);
      expect(late, hasLength(early[i].length));
      expect(late.toSet().intersection(early[i].toSet()), isEmpty);
      // Without its font a character is a square, as wide as its size of 10
      // or more.
      expect(
        late.map((layout) => layout.maxIntrinsicWidth),
        everyElement(lessThan(8)),
      );
    }
  });
}
