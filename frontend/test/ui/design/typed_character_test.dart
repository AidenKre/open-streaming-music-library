import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/shimmer.dart';
import 'package:frontend/ui/design/typed_character.dart';

import '../../helpers/app_fonts.dart';
import 'motion_stage.dart';

void main() {
  _keptCharacterTests();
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

  List<ui.Paragraph> typeAll() => _layoutsDrawnBy((canvas) {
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
  });

  testWidgets('each report of changed fonts has every character laid out anew, '
      'once, and frees the layouts from before', (tester) async {
    final outdated = <ui.Paragraph>{};
    // The second report of two in a row finds nothing kept.
    for (final reports in [1, 2, 1]) {
      final kept = typeAll();
      expect(kept.toSet(), hasLength(5));
      expect(kept.toSet().intersection(outdated), isEmpty);
      expect(typeAll(), kept);
      expect(kept.map((layout) => layout.debugDisposed), everyElement(isFalse));

      for (var i = 0; i < reports; i++) {
        await _reportChangedFonts(tester);
      }
      expect(kept.map((layout) => layout.debugDisposed), everyElement(isTrue));
      outdated.addAll(kept);
    }
  });
}

void _shimmerTests() {
  testWidgets('a shimmer drawn before the fonts of the app are loaded leaves '
      'none of its letters to a later one', (tester) async {
    Future<List<ui.Paragraph>> drawShimmer() async {
      await tester.pumpWidget(
        MotionStage(
          key: UniqueKey(),
          motion: false,
          child: const SizedBox.square(dimension: 102, child: CoverShimmer()),
        ),
      );
      final print = tester.renderObject<RenderCustomPaint>(
        find.descendant(
          of: find.byType(CoverShimmer),
          matching: find.byType(CustomPaint),
        ),
      );
      return _layoutsDrawnBy((canvas) {
        print.painter!.paint(canvas, print.size);
      });
    }

    final early = await drawShimmer();
    await tester.runAsync(loadAppFonts);
    final late = await drawShimmer();

    expect(late, hasLength(early.length));
    expect(late.toSet().intersection(early.toSet()), isEmpty);
    // Without its font a character is a square, as wide as its size of 10.5.
    expect(
      late.map((layout) => layout.maxIntrinsicWidth),
      everyElement(lessThan(8)),
    );
  });
}
