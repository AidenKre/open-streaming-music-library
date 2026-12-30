import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/marquee.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/shimmer.dart';

import '../../helpers/app_fonts.dart';
import 'motion_stage.dart';

const _title = 'Symphony No. 5 in C Minor';

/// Everything here that moves by itself.
const _parts = <String, Widget>{
  'a marquee': Marquee(lines: [MarqueeLine(_title)]),
  'the shimmer of a cover': SizedBox.square(
    dimension: 102,
    child: CoverShimmer(),
  ),
  'the shimmer of names': SizedBox(width: 102, child: NameShimmer()),
  'the shimmer of a row': SizedBox(width: 300, child: RowShimmer()),
  'a shimmer in a group': SizedBox(
    width: 300,
    child: ShimmerGroup(child: RowShimmer()),
  ),
};

/// A marquee is on its way by then, and no wave is where it began.
const _onTheWay = Duration(milliseconds: 3700);

const _room = BoxConstraints(maxWidth: 300);
const _marqueeRoom = BoxConstraints(maxWidth: 120);

Widget _stage(Widget part, {bool? motion = true, bool ticking = true}) =>
    MotionStage(
      motion: motion,
      ticking: ticking,
      room: part is Marquee ? _marqueeRoom : _room,
      child: part,
    );

Future<Uint8List> _picture(WidgetTester tester) async {
  final pixels = await stagePixels(tester);
  return pixels.bytesIn(Offset.zero & const Size(400, 200));
}

/// Whether two pictures are the same. A matcher would print every pixel.
bool _same(Uint8List a, Uint8List b) => listEquals(a, b);

void main() {
  setUpAll(loadAppFonts);

  for (final MapEntry(key: name, value: part) in _parts.entries) {
    _stillTests(name, part);
    _pauseTests(name, part);
    _changeTests(name, part);
  }
  _cutTests();
}

void _stillTests(String name, Widget part) {
  for (final (what, motion) in [
    ('where motion is not allowed', false),
    ('where nobody says whether motion is allowed', null),
  ]) {
    testWidgets('$name stands still $what, without a frame', (tester) async {
      useStageScreen(tester);

      await tester.pumpWidget(_stage(part, motion: motion));
      expect(tester.binding.hasScheduledFrame, isFalse);
      final first = await _picture(tester);
      await tester.pump(_onTheWay);

      expect(_same(await _picture(tester), first), isTrue);
    });
  }
}

void _pauseTests(String name, Widget part) {
  testWidgets('$name moves, holds its picture while its tickers are off and '
      'goes on from there', (tester) async {
    useStageScreen(tester);
    const further = Duration(milliseconds: 600);

    await tester.pumpWidget(_stage(part));
    final start = await _picture(tester);
    await runFor(tester, _onTheWay);
    final onTheWay = await _picture(tester);
    await tester.pump(further);
    final after = await _picture(tester);
    expect(_same(onTheWay, start), isFalse);
    expect(_same(after, onTheWay), isFalse);

    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(_stage(part));
    await runFor(tester, _onTheWay);
    await tester.pumpWidget(_stage(part, ticking: false));
    await expectNoMoreFrames(tester);
    await tester.pump(const Duration(milliseconds: 10300));
    expect(_same(await _picture(tester), onTheWay), isTrue);

    await tester.pumpWidget(_stage(part));
    await runFor(tester, further);
    expect(_same(await _picture(tester), after), isTrue);
  });
}

void _changeTests(String name, Widget part) {
  testWidgets('$name on the screen stops when motion is no longer allowed, '
      'and starts anew when it is', (tester) async {
    useStageScreen(tester);

    await tester.pumpWidget(_stage(part, motion: false));
    final still = await _picture(tester);

    await tester.pumpWidget(_stage(part));
    await runFor(tester, _onTheWay);
    final onTheWay = await _picture(tester);
    expect(_same(onTheWay, still), isFalse);

    await tester.pumpWidget(_stage(part, motion: false));
    await expectNoMoreFrames(tester);
    expect(_same(await _picture(tester), still), isTrue);

    await tester.pumpWidget(_stage(part));
    await runFor(tester, _onTheWay);
    expect(_same(await _picture(tester), onTheWay), isTrue);
  });
}

void _cutTests() {
  testWidgets("a text too long is cut with '…' where motion is not allowed, "
      'one that fits is whole', (tester) async {
    useStageScreen(tester);
    Future<Uint8List> picture(Widget child) async {
      await tester.pumpWidget(_stage(child, motion: false));
      return _picture(tester);
    }

    Widget plain(String text) => ConstrainedBox(
      constraints: _marqueeRoom,
      child: Builder(
        builder: (context) => Text(text, style: context.osml.type(.body)),
      ),
    );

    // 13 letters of 9 px have room, the last of them for the sign.
    const cut = Marquee(lines: [MarqueeLine(_title)]);
    expect(
      _same(await picture(cut), await picture(plain('Symphony No.…'))),
      isTrue,
    );
    const inWord = Marquee(lines: [MarqueeLine('Symphonic Poems')]);
    expect(
      _same(await picture(inWord), await picture(plain('Symphonic Po…'))),
      isTrue,
    );
    const whole = Marquee(lines: [MarqueeLine('Symphony No.5')]);
    expect(
      _same(await picture(whole), await picture(plain('Symphony No.5'))),
      isTrue,
    );
  });
}
