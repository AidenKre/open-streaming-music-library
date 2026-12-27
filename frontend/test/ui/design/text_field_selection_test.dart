import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/edit_menu.dart';
import 'package:frontend/ui/design/text_field.dart';
import 'package:frontend/ui/design/tokens.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/fake_clipboard.dart';
import '../../helpers/mouse.dart';
import '../../helpers/painted_pixels.dart';
import '../../helpers/pressables.dart';
import '../../helpers/text_fields.dart';
import '../../helpers/typed_parts.dart';
import 'choosing.dart' show targetNamed;

final _name = named('name');

final _systems = TargetPlatformVariant(systemsOfFields);

/// Wider than a field of 240 pixels.
const _wideText =
    'salt and signal by mira velde and the players of the old harbour hall';

const _edits = ['Cut', 'Copy', 'Paste', 'Select all'];

/// What the open edit menu offers, from left to right; empty while it is
/// closed.
List<String> _offered() {
  final buttons = find.descendant(
    of: find.byType(EditMenu),
    matching: find.byWidgetPredicate(
      (part) => part is Semantics && (part.properties.button ?? false),
    ),
  );
  final found = [
    for (final button in buttons.evaluate())
      (
        label: (button.widget as Semantics).properties.label!,
        left: (button.renderObject! as RenderBox).localToGlobal(Offset.zero).dx,
      ),
  ]..sort((a, b) => a.left.compareTo(b.left));
  return [for (final button in found) button.label];
}

Rect _menuOf(WidgetTester tester) => _offered()
    .map((edit) => tester.getRect(targetNamed(edit)))
    .reduce((menu, button) => menu.expandToInclude(button));

/// A field called 'Name' with a caller that keeps what it reports.
KeptField _field({
  Key key = const ValueKey('name'),
  String text = 'mira velde',
  List<String>? reports,
  FocusNode? focus,
  bool enabled = true,
  bool isObscured = false,
}) => KeptField(
  key: key,
  text: text,
  reports: reports,
  field: (text, onChanged) => TextField(
    label: 'Name',
    text: text,
    onChanged: onChanged,
    focusNode: focus,
    enabled: enabled,
    isObscured: isObscured,
  ),
);

/// Just right of the left edge of the letter at [index].
Offset _before(WidgetTester tester, int index) =>
    letterIn(tester, _name, index).centerLeft + const Offset(1, 0);

/// In the frame, where no letter is.
Offset _besideText(WidgetTester tester) =>
    tester.getRect(_name).bottomRight - const Offset(20, 22);

(int, int) _selected(WidgetTester tester) {
  final selection = selectionIn(tester, _name);
  return (selection.start, selection.end);
}

/// The ink of the handles right below the lower corners of the word 'velde' in
/// [field], null at a corner without one.
Future<List<Rect?>> _handlesAtWord(WidgetTester tester, Finder field) async {
  final ink = OsmlTokens.dark.color(.firstInk);
  final pixels = await fieldPixels(tester);
  return [
    for (final corner in [
      letterIn(tester, field, 5).bottomLeft,
      letterIn(tester, field, 9).bottomRight,
    ])
      pixels.boundsOf(
        Rect.fromLTWH(corner.dx - 12, corner.dy + 1, 24, 4),
        (color) => colourDistance(color, ink) < 0.1,
      ),
  ];
}

/// Presses [times] times in quick succession at [place].
Future<void> _tapFast(
  WidgetTester tester,
  Offset place, {
  required int times,
  required PointerDeviceKind kind,
}) async {
  for (var i = 0; i < times; i++) {
    await tester.tapAt(place, kind: kind);
    await tester.pump(const Duration(milliseconds: 50));
  }
}

/// Opens the edit menu with a finger that rests at [place].
Future<void> _longPress(WidgetTester tester, Offset place) async {
  await tester.longPressAt(place);
  await tester.pumpAndSettle();
}

Future<void> _press(
  WidgetTester tester,
  String edit, {
  PointerDeviceKind kind = PointerDeviceKind.touch,
}) async {
  await tester.tap(targetNamed(edit), kind: kind);
  await tester.pumpAndSettle();
}

void main() {
  setUpAll(loadAppFonts);

  _mouseTests();
  _pasteTests();
  _handleTests();
  _handlePlaceTests();
  _offerTests();
  _editTests();
  _closingTests();
  _placeTests();
  _sightTests();
  _screenReaderTests();
}

void _mouseTests() {
  testWidgets(
    'a mouse selects from where it went down to where it is, and a '
    'press with Shift up to where that is',
    variant: _systems,
    (tester) async {
      await showFields(tester, [_field()]);
      (int, int) baseAndExtent() {
        final selection = selectionIn(tester, _name);
        return (selection.baseOffset, selection.extentOffset);
      }

      final mouse = await tester.startGesture(
        _before(tester, 3),
        kind: PointerDeviceKind.mouse,
      );
      for (final (index, selected) in [(6, (3, 6)), (8, (3, 8)), (1, (3, 1))]) {
        await mouse.moveTo(_before(tester, index));
        await tester.pump();
        expect(baseAndExtent(), selected);
      }
      await mouse.up();
      await tester.pump(kDoubleTapTimeout);
      expect(baseAndExtent(), (3, 1));

      await tester.tapAt(_before(tester, 2), kind: PointerDeviceKind.mouse);
      await tester.pump(kDoubleTapTimeout);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.tapAt(_before(tester, 7), kind: PointerDeviceKind.mouse);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.pump();
      expect(baseAndExtent(), (2, 7));
    },
  );

  testWidgets('a mouse dragged on from two presses keeps the word it started '
      'on while the text scrolls under it', (tester) async {
    const text = _wideText;
    final signal = (text.indexOf('signal'), text.indexOf(' by'));
    await showFields(tester, width: 240, [_field(text: text)]);
    final frame = tester.getRect(_name);
    final word = letterIn(tester, _name, signal.$1 + 2).center;

    await tester.tapAt(word, kind: PointerDeviceKind.mouse);
    await tester.pump(const Duration(milliseconds: 50));
    final mouse = await tester.startGesture(
      word,
      kind: PointerDeviceKind.mouse,
    );
    await tester.pump();
    expect(_selected(tester), signal);

    // The text scrolls a little further with each move.
    for (var i = 0; i < 40; i++) {
      await mouse.moveTo(Offset(frame.right + 20 + i % 2, word.dy));
      await tester.pumpAndSettle();
      expect(selectionIn(tester, _name).baseOffset, signal.$1);
    }
    expect(_selected(tester), (signal.$1, text.length));
    expect(letterIn(tester, _name, signal.$2).right, lessThan(frame.left));
    await mouse.up();
  });

  testWidgets(
    'two presses of a mouse select a word and three the whole text, '
    'without opening the edit menu',
    variant: _systems,
    (tester) async {
      FakeClipboard(tester, text: 'lindholm');
      for (final (times, selected) in [(2, (5, 10)), (3, (0, 10))]) {
        await showFields(tester, [_field()]);
        await _tapFast(
          tester,
          _before(tester, 7),
          times: times,
          kind: PointerDeviceKind.mouse,
        );
        expect(_selected(tester), selected, reason: '$times presses');
        await tester.pumpAndSettle();
        expect(_offered(), isEmpty, reason: '$times presses');
        await tester.pump(kDoubleTapTimeout);
      }
    },
  );

  testWidgets('a right click opens the edit menu at the pointer, and moves the '
      'caret there unless it is in the selection', (tester) async {
    FakeClipboard(tester, text: 'lindholm');
    await showFields(tester, width: 700, [_field()]);
    await _tapFast(
      tester,
      _before(tester, 7),
      times: 2,
      kind: PointerDeviceKind.mouse,
    );

    for (final (place, selected, offered) in [
      (_before(tester, 8), (5, 10), _edits),
      (const Offset(600, 86), (10, 10), ['Paste', 'Select all']),
    ]) {
      await rightClickAt(tester, place);
      await tester.pumpAndSettle();
      expect(_selected(tester), selected);
      expect(_offered(), offered);
      expect(_menuOf(tester).inflate(24).contains(place), isTrue);
      await pressKey(tester, LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
    }
  });
}

void _pasteTests() {
  final selectWord =
      <
        String,
        (PointerDeviceKind, Future<void> Function(WidgetTester, Offset))
      >{
        'a long press': (PointerDeviceKind.touch, _longPress),
        'two taps of a finger': (
          PointerDeviceKind.touch,
          (tester, place) async {
            await _tapFast(
              tester,
              place,
              times: 2,
              kind: PointerDeviceKind.touch,
            );
            await tester.pumpAndSettle();
          },
        ),
        'two presses and a right click of a mouse': (
          PointerDeviceKind.mouse,
          (tester, place) async {
            await _tapFast(
              tester,
              place,
              times: 2,
              kind: PointerDeviceKind.mouse,
            );
            await rightClickAt(tester, place);
            await tester.pumpAndSettle();
          },
        ),
      };
  for (final MapEntry(key: way, value: (kind, select)) in selectWord.entries) {
    testWidgets(
      'what is pasted takes the place of the word that $way '
      'selected, is reported once and leaves the focus in the field',
      variant: _systems,
      (tester) async {
        FakeClipboard(tester, text: 'lindholm');
        final focus = testFocusNode();
        final reports = <String>[];
        await showFields(tester, [_field(reports: reports, focus: focus)]);

        await select(tester, _before(tester, 7));
        expect(_selected(tester), (5, 10));
        expect(_offered(), _edits);
        expect(reports, isEmpty);

        var losses = 0;
        focus.addListener(() => losses += focus.hasFocus ? 0 : 1);
        await _press(tester, 'Paste', kind: kind);
        expect(shownIn(tester, _name), 'mira lindholm');
        expect(reports, ['mira lindholm']);
        expect(caretIn(tester, _name), 13);
        expect(_offered(), isEmpty);
        expect((focus.hasFocus, losses), (true, 0));
        expect(tester.testTextInput.isVisible, isTrue);
      },
    );
  }

  testWidgets('a long press beside the text puts the caret at its end, where '
      'the menu pastes', (tester) async {
    FakeClipboard(tester, text: ' lindholm');
    final reports = <String>[];
    await showFields(tester, [_field(reports: reports)]);

    await _longPress(tester, _besideText(tester));
    expect(caretIn(tester, _name), 10);
    expect(_offered(), ['Paste', 'Select all']);
    await _press(tester, 'Paste');
    expect(reports, ['mira velde lindholm']);
  });
}

void _handleTests() {
  for (final (end, word, from, to, selected) in [
    ('last', 1, 3, 7, (0, 8)),
    ('first', 7, 5, 2, (2, 10)),
  ]) {
    testWidgets(
      'the handle at the $end selected letter moves that end of the '
      'selection and leaves the menu open',
      variant: _systems,
      (tester) async {
        final clipboard = FakeClipboard(tester, text: 'lindholm');
        await showFields(tester, [const SizedBox(height: 150), _field()]);
        await _longPress(tester, _before(tester, word));

        final (start, target) = (
          letterIn(tester, _name, from),
          letterIn(tester, _name, to),
        );
        final isLast = end == 'last';
        final corner = isLast ? start.bottomRight : start.bottomLeft;
        final finger = await tester.startGesture(corner + const Offset(0, 8));
        final goal = isLast ? target.right - 1 : target.left + 1;
        // Too far at first, so that it is a drag beyond doubt.
        for (final dx in [goal + (isLast ? 45 : -45), goal]) {
          await finger.moveTo(Offset(dx, corner.dy + 8));
          await tester.pump();
        }
        await finger.up();
        await tester.pumpAndSettle();

        expect(_selected(tester), selected);
        await _press(tester, 'Copy');
        expect(
          clipboard.text,
          'mira velde'.substring(selected.$1, selected.$2),
        );
      },
    );
  }

  for (final (end, from, step, to) in [
    ('last', 9, -10, 1),
    ('first', 5, 10, 9),
  ]) {
    testWidgets('the handle at the $end selected letter stops at the other end '
        'of the selection', (tester) async {
      FakeClipboard(tester, text: 'lindholm');
      await showFields(tester, [const SizedBox(height: 150), _field()]);
      await _longPress(tester, _before(tester, 7));
      expect(_selected(tester), (5, 10));

      final (start, target) = (
        letterIn(tester, _name, from),
        letterIn(tester, _name, to),
      );
      final isLast = end == 'last';
      final grip =
          (isLast ? start.bottomRight : start.bottomLeft) + const Offset(0, 8);
      final finger = await tester.startGesture(grip);
      for (final dx in [
        grip.dx + step,
        isLast ? target.center.dx : target.right + 10,
      ]) {
        await finger.moveTo(Offset(dx, grip.dy));
        await tester.pump();
      }
      await finger.up();
      await tester.pumpAndSettle();

      final selection = selectionIn(tester, _name);
      expect(selection.isCollapsed, isFalse);
      if (isLast) {
        expect(selection.baseOffset, 5);
        expect(selection.extentOffset, greaterThan(5));
      } else {
        expect(selection.end, 10);
      }
    });
  }
}

void _handlePlaceTests() {
  testWidgets(
    'the first handle of a selection wider than the field follows the finger',
    variant: _systems,
    (tester) async {
      FakeClipboard(tester, text: 'lindholm');
      await showFields(tester, width: 240, [
        const SizedBox(height: 150),
        _field(text: _wideText),
      ]);
      await _longPress(tester, _before(tester, 1));
      await _press(tester, 'Select all');
      expect(_selected(tester), (0, _wideText.length));
      tester
          .widget<EditableText>(find.byType(EditableText))
          .scrollController!
          .jumpTo(0);
      await tester.pumpAndSettle();

      final firstLetter = letterIn(tester, _name, 0);
      final grip = firstLetter.bottomLeft + const Offset(-4, 8);
      final finger = await tester.startGesture(grip);
      for (var step = 1; step <= 13; step++) {
        await finger.moveTo(grip + Offset(6.0 * step, 0));
        await tester.pump();
      }
      await finger.up();
      await tester.pumpAndSettle();
      expect(_selected(tester), (9, _wideText.length));
      expect(letterIn(tester, _name, 0), firstLetter);
    },
  );

  testWidgets('a word selected by a finger has a handle at both lower corners, '
      'and one selected by a mouse has none', (tester) async {
    FakeClipboard(tester, text: 'lindholm');
    for (final kind in [PointerDeviceKind.mouse, PointerDeviceKind.touch]) {
      await showFields(tester, [
        const SizedBox(height: 150),
        _field(key: ValueKey(kind)),
      ]);
      final field = find.byKey(ValueKey(kind));
      final word = letterIn(tester, field, 5).center;
      await _tapFast(tester, word, times: 2, kind: kind);
      await tester.pumpAndSettle();
      expect(selectionIn(tester, field).textInside('mira velde'), 'velde');

      expect(
        await _handlesAtWord(tester, field),
        everyElement(kind == PointerDeviceKind.touch ? isNotNull : isNull),
        reason: kind.name,
      );
    }
  });
}

void _offerTests() {
  testWidgets(
    'the edit menu offers what can be done, the same on every '
    'system',
    variant: _systems,
    (tester) async {
      final clipboard = FakeClipboard(tester);
      Offset onWord(WidgetTester tester) => _before(tester, 1);

      for (final (text, place, isObscured, copied, offered) in [
        ('mira velde', onWord, false, 'lindholm', _edits),
        ('mira', onWord, false, 'lindholm', ['Cut', 'Copy', 'Paste']),
        ('mira', _besideText, false, 'lindholm', ['Paste', 'Select all']),
        ('', _besideText, false, 'lindholm', ['Paste']),
        ('sunday', onWord, true, 'lindholm', ['Paste']),
        ('sunday', _besideText, true, 'lindholm', ['Paste', 'Select all']),
        ('mira velde', onWord, false, null, ['Cut', 'Copy', 'Select all']),
        ('', _besideText, false, null, <String>[]),
      ]) {
        clipboard.text = copied;
        await showFields(tester, []);
        await showFields(tester, [_field(text: text, isObscured: isObscured)]);
        await _longPress(tester, place(tester));
        expect(
          _offered(),
          offered,
          reason: '"$text", obscured: $isObscured, copied: $copied',
        );
      }

      clipboard.text = 'lindholm';
      await showFields(tester, []);
      await showFields(tester, [_field(enabled: false)]);
      await _longPress(tester, onWord(tester));
      expect(_offered(), isEmpty, reason: 'disabled');
    },
  );
}

void _editTests() {
  testWidgets(
    'Copy leaves the text and the selection, Select all leaves the '
    'menu open, and Cut takes the text out and reports it once',
    variant: _systems,
    (tester) async {
      final clipboard = FakeClipboard(tester);
      final reports = <String>[];
      await showFields(tester, [_field(reports: reports)]);
      await _longPress(tester, _before(tester, 7));

      await _press(tester, 'Copy');
      expect(clipboard.text, 'velde');
      expect(_selected(tester), (5, 10));
      expect(_offered(), isEmpty);

      await _longPress(tester, _before(tester, 1));
      await _press(tester, 'Select all');
      expect(_selected(tester), (0, 10));
      expect(_offered(), ['Cut', 'Copy', 'Paste']);
      expect(reports, isEmpty);

      await _press(tester, 'Cut');
      expect(clipboard.text, 'mira velde');
      expect(shownIn(tester, _name), isEmpty);
      expect(reports, ['']);
      expect(_offered(), isEmpty);
    },
  );
}

void _closingTests() {
  final ways = <String, Future<void> Function(WidgetTester tester)>{
    'a finger outside': (tester) => tester.tapAt(outsideFields),
    'a mouse outside': (tester) =>
        tester.tapAt(outsideFields, kind: PointerDeviceKind.mouse),
    'a finger on the label': (tester) => tester.tapAt(
      tester.getRect(find.byType(TextField)).topRight + const Offset(-6, 6),
    ),
    'a tap in the field': (tester) => tester.tapAt(_before(tester, 1)),
    'a typed letter': (tester) => typeIn(tester, _name, 'a'),
    'Escape': (tester) => pressKey(tester, LogicalKeyboardKey.escape),
  };
  testWidgets('the edit menu closes with a press elsewhere, a typed letter and '
      'Escape', (tester) async {
    FakeClipboard(tester, text: 'lindholm');
    for (final MapEntry(key: way, value: close) in ways.entries) {
      await showFields(tester, []);
      await showFields(tester, [const SizedBox(height: 150), _field()]);
      await _longPress(tester, _before(tester, 7));
      expect(_offered(), _edits, reason: 'before $way');

      await close(tester);
      await tester.pumpAndSettle();
      expect(_offered(), isEmpty, reason: 'after $way');
    }
  });

  testWidgets('the edit menu and the handles go when the Tab key takes the '
      'focus to the next field', (tester) async {
    FakeClipboard(tester, text: 'lindholm');
    final next = testFocusNode();
    await showFields(tester, [
      const SizedBox(height: 150),
      _field(),
      TextField(label: 'Album', text: '', onChanged: (_) {}, focusNode: next),
    ]);
    await _longPress(tester, _before(tester, 7));
    expect(_offered(), _edits);
    expect(await _handlesAtWord(tester, _name), everyElement(isNotNull));

    await pressKey(tester, LogicalKeyboardKey.tab);
    await tester.pumpAndSettle();
    expect(next.hasFocus, isTrue);
    expect(_offered(), isEmpty);
    expect(await _handlesAtWord(tester, _name), everyElement(isNull));
  });
}

void _placeTests() {
  for (final scale in [1.0, 1.3]) {
    for (final (:at, :top, :isAbove) in [
      (at: 'the top of the window', top: 0.0, isAbove: false),
      (at: 'its middle', top: 400.0, isAbove: true),
    ]) {
      testWidgets('the edit menu of a field at $at is a row inside the window, '
          '${isAbove ? 'above' : 'below'} the selection, with the text at '
          '$scale', (tester) async {
        FakeClipboard(tester, text: 'lindholm');
        setTextScale(tester, scale);
        await showFieldOnPhone(
          tester,
          _field(text: 'salt and signal by mira'),
          top: top,
        );

        for (final (first, last) in [(0, 3), (19, 22)]) {
          await _longPress(tester, letterIn(tester, _name, first + 1).center);
          expect(_selected(tester), (first, last + 1));
          _expectRowBeside(
            tester,
            letterIn(
              tester,
              _name,
              first,
            ).expandToInclude(letterIn(tester, _name, last)),
            isAbove: isAbove,
          );
          await pressKey(tester, LogicalKeyboardKey.escape);
          await tester.pumpAndSettle();
        }
      });
    }
  }
}

/// Expects the buttons of the open edit menu beside each other and clear of
/// [selection].
void _expectRowBeside(
  WidgetTester tester,
  Rect selection, {
  required bool isAbove,
}) {
  final menu = _menuOf(tester);
  final window = (Offset.zero & phoneWindow).deflate(7.9);
  expect(window.expandToInclude(menu), window);
  if (isAbove) {
    expect(menu.bottom, lessThanOrEqualTo(selection.top + 0.1));
  } else {
    expect(menu.top, greaterThanOrEqualTo(selection.bottom - 0.1));
  }

  var right = menu.left;
  for (final edit in _edits) {
    final button = tester.getRect(targetNamed(edit));
    expect(button.height, greaterThanOrEqualTo(44), reason: edit);
    expect(button.left, greaterThanOrEqualTo(right - 0.1), reason: edit);
    right = button.right;
  }
}

/// The ink of handles anywhere on the page, null without any. It must not show
/// a field with the focus.
Future<Rect?> _handleInk(WidgetTester tester) async {
  final ink = OsmlTokens.dark.color(.firstInk);
  final pixels = await fieldPixels(tester);
  return pixels.boundsOf(
    Offset.zero & tester.view.physicalSize / tester.view.devicePixelRatio,
    (color) => colourDistance(color, ink) < 0.1,
  );
}

void _sightTests() {
  testWidgets('the edit menu and the handles are gone while the field is '
      'scrolled out of the list it is in, and there again with it', (
    tester,
  ) async {
    FakeClipboard(tester, text: 'lindholm');
    final scroll = await showFieldInList(tester, _field());
    await _longPress(tester, _before(tester, 7));
    final list = tester.getRect(find.byType(ListView));
    final (atField, outside) = (
      scroll.offset,
      scroll.offset + tester.getRect(_name).bottom - list.top,
    );

    // Just out of the list, and so far that the list lays it out no more.
    for (final by in [42.0, 2000.0]) {
      scroll.jumpTo(outside + by);
      await tester.pumpAndSettle();
      expect(_offered(), isEmpty, reason: '$by pixels');
      expect(await _handleInk(tester), isNull, reason: '$by pixels');

      scroll.jumpTo(atField);
      await tester.pumpAndSettle();
      expect(_offered(), _edits, reason: 'back from $by pixels');
      expect(await _handlesAtWord(tester, _name), everyElement(isNotNull));
    }
    expect(_selected(tester), (5, 10));
  });

  testWidgets('of a selection that is half in sight the menu and the handle at '
      'the end in sight stay', (tester) async {
    FakeClipboard(tester, text: 'lindholm');
    final scroll = await showFieldInList(
      tester,
      KeptField(
        key: const ValueKey('name'),
        text: 'mira\nvelde\nlindholm',
        field: (text, onChanged) => TextField(
          label: 'Name',
          text: text,
          onChanged: onChanged,
          isMultiLine: true,
        ),
      ),
    );
    await _longPress(tester, _before(tester, 1));
    await _press(tester, 'Select all');
    final list = tester.getRect(find.byType(ListView));
    final middle = letterIn(tester, _name, 6).center.dy;
    scroll.jumpTo(scroll.offset + middle - list.top);
    await tester.pumpAndSettle();

    final (first, last) = (
      letterIn(tester, _name, 0).bottomLeft,
      letterIn(tester, _name, 18).bottomRight,
    );
    final ink = OsmlTokens.dark.color(.firstInk);
    final pixels = await fieldPixels(tester);
    Rect? handleBelow(Offset corner) => pixels.boundsOf(
      Rect.fromLTWH(corner.dx - 10, corner.dy + 1, 20, 4),
      (color) => colourDistance(color, ink) < 0.1,
    );
    expect(first.dy, lessThan(list.top));
    expect(handleBelow(first), isNull);
    expect(handleBelow(last), isNotNull);
    expect(_offered(), ['Cut', 'Copy', 'Paste']);
    expect(_menuOf(tester).bottom, lessThanOrEqualTo(list.top));
  });
}

void _screenReaderTests() {
  testWidgets('a screen reader copies, cuts and pastes in a field, and only '
      'pastes in a password', (tester) async {
    final clipboard = FakeClipboard(tester, text: 'lindholm');
    final reports = <String>[];
    final spoken = find.semantics.byLabel('Name');
    Future<void> select(int base, int extent) async {
      tester.semantics.setSelection(spoken, base: base, extent: extent);
      await tester.pumpAndSettle();
    }

    await showFields(tester, [_field(reports: reports)]);
    await tester.showKeyboard(_name);
    await tester.pumpAndSettle();
    await select(5, 10);
    expect(
      spokenNode('Name'),
      isSemantics(
        hasCopyAction: true,
        hasCutAction: true,
        hasPasteAction: true,
      ),
    );
    tester.semantics.copy(spoken);
    await tester.pumpAndSettle();
    expect(clipboard.text, 'velde');

    await select(0, 5);
    tester.semantics.cut(spoken);
    await tester.pumpAndSettle();
    expect(clipboard.text, 'mira ');
    tester.semantics.paste(spoken);
    await tester.pumpAndSettle();
    expect(reports, ['velde', 'mira velde']);

    await showFields(tester, []);
    await showFields(tester, [_field(isObscured: true)]);
    await tester.showKeyboard(_name);
    await tester.pumpAndSettle();
    await select(0, 5);
    expect(
      spokenNode('Name'),
      isSemantics(
        hasCopyAction: false,
        hasCutAction: false,
        hasPasteAction: true,
      ),
    );
  });
}
