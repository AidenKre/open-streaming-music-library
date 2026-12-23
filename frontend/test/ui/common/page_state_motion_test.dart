import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/ui/common/page_state.dart';
import 'package:frontend/ui/design/progress_bar.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/painted_pixels.dart';
import '../design/motion_stage.dart';
import '../design/print_stage.dart' show useScreen;

void main() {
  setUpAll(loadAppFonts);

  _stillTests();
  _glintTests();
  _repaintTests();
}

const _page = Size(390, 844);

const _halfSecond = Duration(milliseconds: 500);

/// Shows a page that loads, without the template: only what the page itself
/// does is seen.
Future<void> _show(
  WidgetTester tester,
  LoadingShape shape, {
  required bool motion,
  LoadStatus status = const LoadingStatus(done: 1204, total: 48213),
}) {
  useScreen(tester, size: _page + stageCorner * 2, pixelRatio: 1);
  return tester.pumpWidget(
    MotionStage(
      motion: motion,
      room: BoxConstraints.tight(_page),
      child: CustomScrollView(
        slivers: [
          PageState(
            status: status,
            loading: LoadingLook(
              shape: shape,
              sentence: 'Covers and titles appear as they arrive.',
            ),
            onAction: (_) {},
            onTryAgain: () {},
            slivers: const [],
          ),
        ],
      ),
    ),
  );
}

final _bar = find.byType(ProgressBar);

Uint8List _bytes(PaintedPixels pixels) =>
    pixels.bytesIn(onStage(Offset.zero & _page));

void _stillTests() {
  testWidgets('where motion is not allowed a page that loads draws no second '
      'frame', (tester) async {
    for (final status in const [
      LoadingStatus(),
      LoadingStatus(done: 1204, total: 48213),
    ]) {
      for (final shape in LoadingShape.values) {
        await _show(tester, shape, motion: false, status: status);
        final reason = '${shape.name} ${status.fields}';
        // A scroll view asks for one frame itself when it is first laid out.
        await tester.pump();
        expect(tester.binding.hasScheduledFrame, isFalse, reason: reason);
        final first = _bytes(await stagePixels(tester));
        await tester.pump(const Duration(milliseconds: 700));

        final second = _bytes(await stagePixels(tester));
        expect(listEquals(first, second), isTrue, reason: reason);
      }
    }
  });

  testWidgets('a page that has loaded asks for no more frames', (tester) async {
    await _show(tester, .covers, motion: true);
    await runFor(tester, _halfSecond);
    expect(tester.binding.hasScheduledFrame, isTrue);

    await _show(tester, .covers, motion: true, status: const ReadyStatus());
    await expectNoMoreFrames(tester);
  });
}

/// The least rectangle round what differs between two pictures in [area].
Rect? _changedIn(Rect area, PaintedPixels one, PaintedPixels other) {
  Rect? changed;
  final others = other.pixelsIn(area).iterator;
  for (final (:at, :color) in one.pixelsIn(area)) {
    others.moveNext();
    if (color == others.current.color) continue;
    final pixel = Rect.fromCircle(center: at, radius: 0.5);
    changed = changed?.expandToInclude(pixel) ?? pixel;
  }
  return changed;
}

void _glintTests() {
  testWidgets('a glint crosses the whole line from the left once in 2 s, also '
      'where the progress is not known', (tester) async {
    for (final status in const [
      LoadingStatus(done: 1204, total: 48213),
      LoadingStatus(),
    ]) {
      await _show(tester, .none, motion: true, status: status);
      final line = tester.getRect(_bar);
      expect(line.left, closeTo(stageCorner.dx + 18, 0.1));
      expect(line.width, closeTo(354, 0.1));
      await tester.pump();
      final start = await stagePixels(tester);

      // It is 141.6 px long and goes 247.8 px in a second, from just before the
      // line to just behind it. Null: out of sight.
      for (final (index, seen) in const [
        (left: 0.0, right: 123.9),
        (left: 106.2, right: 247.8),
        (left: 230.1, right: 354.0),
        null,
        (left: 0.0, right: 123.9),
      ].indexed) {
        await tester.pump(_halfSecond);
        final now = await stagePixels(tester);
        final reason = '${status.fields} after ${(index + 1) / 2} s';
        final changed = _changedIn(line.inflate(12), start, now);
        if (seen == null) {
          expect(changed, isNull, reason: reason);
        } else {
          final (:left, :right) = seen;
          expect(changed!.left - line.left, closeTo(left, 12), reason: reason);
          expect(changed.right - line.left, closeTo(right, 12), reason: reason);
        }
      }
    }
  });
}

void _repaintTests() {
  testWidgets('where a page that loads moves, a frame builds nothing and '
      'paints neither the words nor the line again', (tester) async {
    for (final shape in LoadingShape.values) {
      await _show(tester, shape, motion: true);
      await runFor(tester, _halfSecond);
      final words = {
        ...tester.renderObjectList<RenderParagraph>(find.byType(RichText)),
      };
      final line = {
        ...tester.renderObjectList(
          find.descendant(of: _bar, matching: find.byType(CustomPaint)),
        ),
      };
      expect(words, isNotEmpty);
      expect(line, isNotEmpty);

      final built = <Element>[];
      final painted = <RenderObject>[];
      debugOnRebuildDirtyWidget = (element, _) => built.add(element);
      debugOnProfilePaint = painted.add;
      try {
        for (var frame = 0; frame < 5; frame++) {
          await tester.pump(const Duration(milliseconds: 100));
        }
      } finally {
        debugOnRebuildDirtyWidget = null;
        debugOnProfilePaint = null;
      }

      expect(built, isEmpty, reason: shape.name);
      expect(painted, isNotEmpty, reason: shape.name);
      expect(
        painted.toSet().intersection({...words, ...line}),
        isEmpty,
        reason: shape.name,
      );
    }
  });
}
