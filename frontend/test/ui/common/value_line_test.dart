import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/common/value_line.dart';
import 'package:frontend/ui/design/tokens.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/osml_app.dart';
import '../../helpers/pressables.dart';
import '../../helpers/typed_parts.dart';
import '../design/print_piece.dart';

final _shown = find.byType(ValueLine);

Future<void> _show(
  WidgetTester tester,
  ValueLine line, {
  double width = 354,
  double textScale = 1,
}) => pumpPiece(
  tester,
  SizedBox(width: width, child: line),
  width: width,
  textScale: textScale,
  tokens: plainInks,
);

/// The lines of the label and those of the value, which stands right of the
/// label or under it.
({List<Rect> label, List<Rect> value}) _partsOf(
  WidgetTester tester,
  ValueLine line,
) {
  final label = <Rect>[];
  final value = <Rect>[];
  final typedLabel = StringBuffer();
  final typedValue = StringBuffer();
  final wholeLabel = _letters('${line.number ?? ''}${line.label}');
  for (final (:text, :rect) in linesOf(tester, _shown)) {
    final isLabel = typedLabel.length < wholeLabel.length;
    (isLabel ? label : value).add(rect);
    (isLabel ? typedLabel : typedValue).write(_letters(text));
  }
  expect('$typedLabel', wholeLabel, reason: 'the whole label');
  expect('$typedValue', _letters(line.value), reason: 'the whole value');
  return (label: label, value: value);
}

/// [text] without its spaces, one of which is lost where a line breaks.
String _letters(String text) => text.replaceAll(' ', '');

void main() {
  setUpAll(loadAppFonts);

  _roomTests();
  _longTests();
  _spokenTests();
  _pressTests();
  _markTests();
  _shortValueTests();
  _menuTests();
}

void _markTests() {
  testWidgets('a marked value is typed bold in the second ink and its mark is '
      'spoken', (tester) async {
    TextStyle styleOf(String text) => tester
        .widgetList<Text>(find.byType(Text))
        .map((part) => part.textSpan! as TextSpan)
        .singleWhere((span) => span.text == text)
        .style!;

    await _show(
      tester,
      const ValueLine(label: 'Bitrate', value: '320 kbps', mark: 'different'),
    );
    expect(find.bySemanticsLabel('Bitrate, 320 kbps, different'), findsOne);
    expect(styleOf('320 kbps').fontWeight, FontWeight.w700);
    expect(styleOf('320 kbps').color, plainInks.color(.secondInk));

    await _show(tester, const ValueLine(label: 'Bitrate', value: '320 kbps'));
    expect(find.bySemanticsLabel('Bitrate, 320 kbps'), findsOne);
    expect(styleOf('320 kbps').color, plainInks.color(.text));
  });
}

void _roomTests() {
  testWidgets('the label and the value stand at the ends of one line with dots '
      'between, and under each other without dots where that is too short', (
    tester,
  ) async {
    const line = ValueLine(label: 'Sample rate', value: '44,100 Hz');

    await _show(tester, line);
    final (label: [label], value: [value]) = _partsOf(tester, line);
    expect(label.left, closeTo(0, 1));
    expect(value.right, closeTo(354, 1));
    expect(value.center.dy, closeTo(label.center.dy, 1));
    final dots = (await paintingOf(tester)).boundsOf(cyanInk)!;
    expect(dots.left, inInclusiveRange(label.right, label.right + 16));
    expect(dots.right, inInclusiveRange(value.left - 16, value.left));

    // Both take 180 pixels.
    await _show(tester, line, width: 186);
    final (label: [above], value: [below]) = _partsOf(tester, line);
    expect(above.left, closeTo(0, 1));
    expect(below.top, greaterThanOrEqualTo(above.bottom - 1));
    expect(below.right, closeTo(186, 1));
    expect((await paintingOf(tester)).boundsOf(cyanInk), isNull);
  });

  testWidgets('a value line grows with the text up to 130%', (tester) async {
    const line = ValueLine(label: 'Room left', value: '12 MB');
    final heights = <double, double>{};
    for (final scale in [1.0, 1.3, 2.0]) {
      await _show(tester, line, textScale: scale);
      heights[scale] = tester.getSize(_shown).height;
    }

    expect(heights[1.3], greaterThan(heights[1.0]! * 1.15));
    expect(heights[2.0], heights[1.3]);
  });
}

void _longTests() {
  testWidgets('a long value and a long label go on in more lines and are never '
      'cut', (tester) async {
    const path =
        'New Music/Mira Velde/Salt and Signal (Tenth Anniversary)/03 Night '
        'Drive (Live at the Harbour Hall).flac';
    const name = 'Symphony No. 5 in C Minor, Op. 67 (Live, 1977, Remastered)';
    for (final textScale in [1.0, 1.3]) {
      const longValue = ValueLine(label: 'Path', value: path);
      await _show(tester, longValue, textScale: textScale);
      final (label: [label], :value) = _partsOf(tester, longValue);
      expect(value.length, greaterThan(1));
      for (final line in value) {
        expect(line.right, closeTo(354, 10));
        expect(line.top, greaterThanOrEqualTo(label.bottom - 1));
      }
      expectLinesFit(tester, _shown, name: 'the long value');

      const longLabel = ValueLine(number: 12, label: name, value: '7 plays');
      await _show(tester, longLabel, textScale: textScale);
      final (label: labelLines, value: [plays]) = _partsOf(tester, longLabel);
      expect(labelLines.length, greaterThan(1));
      expect(plays.right, closeTo(354, 1));
      expectLinesFit(tester, _shown, name: 'the long label');
      expect(tester.takeException(), isNull);
    }
  });
}

void _spokenTests() {
  testWidgets('a screen reader hears a value line as one sentence', (
    tester,
  ) async {
    await _show(tester, const ValueLine(label: 'Room left', value: '12 MB'));
    expect(spokenLabels(tester), ['Room left, 12 MB']);
    expect(
      spokenNode('Room left, 12 MB'),
      isSemantics(hasTapAction: false, isButton: false, isFocusable: false),
    );

    await _show(
      tester,
      ValueLine(
        number: 1,
        label: 'Mira Velde',
        value: '78 plays',
        onTap: () {},
      ),
    );
    expect(spokenLabels(tester), ['1, Mira Velde, 78 plays']);
    expect(
      spokenNode('1, Mira Velde, 78 plays'),
      isSemantics(hasTapAction: true, isButton: true, isFocusable: true),
    );
  });

  testWidgets('the dot before a label is typed and not spoken', (tester) async {
    await _show(
      tester,
      const ValueLine(hasBullet: true, label: 'Salt Line', value: '3:21'),
    );
    expect(find.text('·  Salt Line', findRichText: true), findsOne);
    expect(spokenLabels(tester), ['Salt Line, 3:21']);
  });
}

void _pressTests() {
  testWidgets('a value line reports a press on its words, on its dots and in '
      'all of its place, by finger, key and screen reader', (tester) async {
    var presses = 0;
    await tester.pumpWidget(
      osmlApp(
        OsmlTokens.dark,
        Align(
          alignment: Alignment.topLeft,
          child: SizedBox(
            width: 354,
            height: 60,
            child: ValueLine(
              label: 'Mira Velde',
              value: '78 plays',
              onTap: () => presses++,
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(tester.getSize(_shown), const Size(354, 60));
    for (final line in linesOf(tester, _shown)) {
      expect(line.rect.center.dy, closeTo(30, 3));
    }

    for (final (index, place) in const [
      Offset(20, 30),
      Offset(180, 30),
      Offset(340, 30),
      Offset(180, 3),
      Offset(180, 57),
    ].indexed) {
      await tester.tapAt(place);
      expect(presses, index + 1, reason: '$place');
    }

    await pressKey(tester, LogicalKeyboardKey.tab);
    await pressKey(tester, LogicalKeyboardKey.enter);
    expect(presses, 6);
    tester.semantics.tap(find.semantics.byLabel('Mira Velde, 78 plays'));
    expect(presses, 7);
  });

  testWidgets('a value line that can be pressed is 48 pixels high where it has '
      'the room, and all of that shows a press', (tester) async {
    await _show(
      tester,
      ValueLine(label: 'Mira Velde', value: '78 plays', onTap: () {}),
    );
    expect(tester.getSize(_shown).height, 48);

    const above = Offset(180, 3);
    const below = Offset(180, 45);
    final ground = (await paintingOf(tester)).colorAt(above);
    final press = await tester.startGesture(tester.getCenter(_shown));
    await tester.pump(kPressTimeout);
    final pressed = await paintingOf(tester);
    expect(pressed.colorAt(above), isNot(ground));
    expect(pressed.colorAt(below), pressed.colorAt(above));
    await press.up();
  });
}

void _shortValueTests() {
  testWidgets(
    'a line too short for the label and the value has the short value, '
    'and a screen reader still hears the value',
    (tester) async {
      const line = ValueLine(
        number: 1,
        label: 'Mira Velde',
        value: '3 h 2 min · 3 plays',
        shortValue: '3 h 2 min',
      );

      await _show(tester, line);
      expect(
        [for (final part in linesOf(tester, _shown)) part.text],
        ['1  Mira Velde', '3 h 2 min · 3 plays'],
      );

      await _show(tester, line, width: 260);
      final [label, value] = linesOf(tester, _shown);
      expect((label.text, value.text), ('1  Mira Velde', '3 h 2 min'));
      expect(value.rect.center.dy, closeTo(label.rect.center.dy, 0.1));
      expect(spokenLabels(tester), ['1, Mira Velde, 3 h 2 min · 3 plays']);
    },
  );
}

void _menuTests() {
  testWidgets(
    'a long press and a right-click on a value line say where the menu '
    'belongs',
    (tester) async {
      final places = <(String, Rect)>[];
      await _show(
        tester,
        ValueLine(
          label: 'Mira Velde',
          value: '3 plays',
          onLongPress: (place) => places.add(('long', place)),
          onRightClick: (place) => places.add(('right', place)),
        ),
      );
      final at = tester.getCenter(_shown);

      await tester.longPressAt(at);
      await tester.tapAt(at, buttons: kSecondaryButton);
      await tester.pump();

      expect(places, [('long', at & Size.zero), ('right', at & Size.zero)]);
      expect(
        spokenNode('Mira Velde, 3 plays'),
        isSemantics(isButton: false, hasLongPressAction: true),
      );
    },
  );
}
