import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/sign.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/osml_themes.dart';
import '../../helpers/pressables.dart';
import '../../helpers/typed_parts.dart';

final _sign = find.byType(Sign);

void main() {
  setUpAll(loadAppFonts);

  _labelTests();
  _drawingTests();
  _sizeTests();
}

void _labelTests() {
  test('a sign cannot be made without a spoken label', () {
    const Function make = Sign.new;
    Sign labelled(String label) => Sign(.play, label: label);

    expect(make, isA<Sign Function(OsmlSign, {required String label})>());
    expect(make, isNot(isA<Sign Function(OsmlSign)>()));
    expect(
      make,
      isNot(isA<Sign Function(OsmlSign, {required String? label})>()),
    );
    expect(() => labelled(''), throwsAssertionError);
  });

  testWidgets('a screen reader hears the label of a sign once and none of its '
      'characters', (tester) async {
    for (final sign in OsmlSign.values) {
      for (final isPrintedTwice in [false, true]) {
        await showPressables(tester, [
          Sign(sign, label: 'Volume', isPrintedTwice: isPrintedTwice),
        ]);

        expect(spokenLabels(tester), ['Volume'], reason: sign.name);
      }
    }
  });
}

void _drawingTests() {
  testWidgets('a sign is drawn with its own characters, from left to right', (
    tester,
  ) async {
    for (final (sign, characters) in [
      (OsmlSign.previous, '<<-'),
      (OsmlSign.next, '->>'),
      (OsmlSign.search, r'o\'),
      (OsmlSign.speaker, '[<))'),
      (OsmlSign.down, 'v'),
      (OsmlSign.closeDown, 'V'),
      (OsmlSign.openMenu, 'V'),
      (OsmlSign.unpickable, '[-]'),
    ]) {
      await showPressables(tester, [Sign(sign, label: 'A sign')]);

      expect(typedIn(tester, _sign), characters, reason: sign.name);
    }
  });

  testWidgets('every sign is painted inside its own box', (tester) async {
    for (final sign in OsmlSign.values) {
      for (final size in SignSize.values) {
        await showPressables(tester, [Sign(sign, label: 'A sign', size: size)]);

        final painted = (await paintedBounds(tester))!;
        final box = tester.getRect(_sign).inflate(1);
        expect(
          painted.expandToInclude(box),
          box,
          reason: '${sign.name}, ${size.name}: painted at $painted',
        );
      }
    }
  });

  for (final MapEntry(key: theme, value: tokens) in osmlThemes.entries) {
    testWidgets('a sign has the ink it is given, and the text colour without '
        'one, in the $theme theme', (tester) async {
      final (text, error) = (tokens.color(.text), tokens.color(.error));

      await showPressables(tester, tokens: tokens, const [
        Sign(.pause, label: 'Pause', size: .large),
      ]);
      expect(await boundsOf(tester, text), isNotNull);

      await showPressables(tester, tokens: tokens, const [
        Sign(.pause, label: 'Pause', size: .large, ink: .error),
      ]);
      expect(await boundsOf(tester, error), isNotNull);
      expect(await boundsOf(tester, text), isNull);
    });
  }

  for (final MapEntry(key: theme, value: tokens) in osmlThemes.entries) {
    testWidgets('the waves of the speaker are muted beside its cabinet, and '
        'have the ink of the whole sign where it is given one, in the $theme '
        'theme', (tester) async {
      final text = tokens.color(.text);
      final muted = tokens.color(.textMuted);
      List<Color?> inks() => [
        for (final style in textStylesIn(tester, _sign)) style.color,
      ];

      await showPressables(tester, tokens: tokens, const [
        Sign(.speaker, label: 'Volume', size: .large),
      ]);
      expect(inks(), [text, text, muted, muted]);

      await showPressables(tester, tokens: tokens, const [
        Sign(.speaker, label: 'Volume', size: .large, ink: .firstInk),
      ]);
      expect(inks(), List.filled(4, tokens.color(.firstInk)));
    });
  }

  testWidgets('a sign is heavy unless it is given the regular weight, which '
      'is thinner and takes the same room', (tester) async {
    final weights = <SignWeight?, int>{};
    final boxes = <Size>{};
    for (final weight in [null, ...SignWeight.values]) {
      await showPressables(tester, [
        weight == null
            ? const Sign(.home, label: 'Home')
            : Sign(.home, label: 'Home', weight: weight),
      ]);
      weights[weight] = textStylesIn(tester, _sign).single.fontWeight!.value;
      boxes.add(tester.getSize(_sign));
    }

    expect(weights[null], weights[SignWeight.heavy]);
    expect(weights[SignWeight.regular], lessThan(weights[SignWeight.heavy]!));
    expect(boxes, hasLength(1));
  });

  testWidgets('the second print of a sign shows at the left and below, and '
      'moves nothing', (tester) async {
    await showPressables(tester, const [Sign(.pause, label: 'Pause')]);
    final box = tester.getRect(_sign);
    final once = (await paintedBounds(tester))!;

    await showPressables(tester, const [
      Sign(.pause, label: 'Pause', isPrintedTwice: true),
    ]);
    final twice = (await paintedBounds(tester))!;

    expect(tester.getRect(_sign), box);
    expect(twice.left, lessThan(once.left));
    expect(twice.bottom, greaterThan(once.bottom));
    expect(twice.topRight, once.topRight);
  });
}

void _sizeTests() {
  testWidgets('a sign grows with the text up to 130%, also one of placed '
      'characters', (tester) async {
    for (final (sign, size) in [
      (OsmlSign.settings, SignSize.large),
      (OsmlSign.search, SignSize.large),
      (OsmlSign.speaker, SignSize.large),
      (OsmlSign.more, SignSize.word),
    ]) {
      final widths = <double, double>{};
      final boxes = <double, Size>{};
      for (final scale in [1.0, 1.3, 2.0]) {
        setTextScale(tester, scale);
        await showPressables(tester, [Sign(sign, label: 'A sign', size: size)]);
        widths[scale] = (await paintedBounds(tester))!.width;
        boxes[scale] = tester.getSize(_sign);
      }

      expect(widths[1.3], closeTo(widths[1.0]! * 1.3, 1.5), reason: sign.name);
      expect(
        boxes[1.3]!.width,
        closeTo(boxes[1.0]!.width * 1.3, 0.5),
        reason: sign.name,
      );
      expect(boxes[1.3]!.height, greaterThan(boxes[1.0]!.height));
      expect(widths[2.0], widths[1.3], reason: sign.name);
      expect(boxes[2.0], boxes[1.3], reason: sign.name);
    }
  });
}
