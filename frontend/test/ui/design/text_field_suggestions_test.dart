import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/text_field.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/pressables.dart';
import '../../helpers/text_fields.dart';
import '../../helpers/typed_parts.dart';
import 'choosing.dart' show targetNamed;

final _artist = named('artist');

/// Not in the order of the alphabet.
const _names = ['Miranda Okafor', 'Mira Velde', 'Mirage', 'Mirko Lindholm'];

/// Those of [_names] that begin with [text], as a caller finds them.
List<String> _startingWith(String text) => [
  for (final name in _names)
    if (text.isNotEmpty && name.toLowerCase().startsWith(text.toLowerCase()))
      name,
];

/// The names in the open list, from the top; empty while it is closed.
List<String> _listed(WidgetTester tester) {
  final places = {
    for (final name in _names)
      if (targetNamed(name).evaluate().isNotEmpty)
        name: tester.getTopLeft(targetNamed(name)).dy,
  };
  return places.keys.toList()..sort((a, b) => places[a]!.compareTo(places[b]!));
}

/// Those that a screen reader calls selected.
List<String> _marked(WidgetTester tester) => [
  for (final name in _listed(tester))
    if (isSemantics(isSelected: true).matches(spokenNode(name), {})) name,
];

/// A field for an artist, with a caller that keeps what it reports and finds
/// suggestions for it.
KeptField _field({
  String text = '',
  List<String>? reports,
  List<String>? submitted,
  FocusNode? focus,
  String? error,
  bool hasClearButton = false,
  List<String> Function(String text) suggest = _startingWith,
}) => KeptField(
  key: const ValueKey('artist'),
  text: text,
  reports: reports,
  field: (text, onChanged) => TextField(
    hint: 'Artist',
    text: text,
    onChanged: onChanged,
    onSubmit: submitted?.add,
    focusNode: focus,
    error: error,
    hasClearButton: hasClearButton,
    suggestions: suggest(text),
  ),
);

/// Notes in [keys] each key that [child] leaves to the page, once for its press
/// and once for every repeat.
Widget _page(List<LogicalKeyboardKey> keys, Widget child) => Focus(
  canRequestFocus: false,
  skipTraversal: true,
  onKeyEvent: (_, event) {
    if (event is! KeyUpEvent) keys.add(event.logicalKey);
    return KeyEventResult.ignored;
  },
  child: child,
);

/// Gives the field the focus and types [letters] into it.
Future<void> _type(WidgetTester tester, String letters) async {
  await tester.showKeyboard(_artist);
  await tester.pump();
  await typeIn(tester, _artist, letters);
  await tester.pumpAndSettle();
}

Future<void> _key(WidgetTester tester, LogicalKeyboardKey key) async {
  await pressKey(tester, key);
  await tester.pumpAndSettle();
}

const _down = LogicalKeyboardKey.arrowDown;
const _up = LogicalKeyboardKey.arrowUp;
const _enter = LogicalKeyboardKey.enter;
const _escape = LogicalKeyboardKey.escape;

void main() {
  setUpAll(loadAppFonts);

  _openingTests();
  _choosingTests();
  _heldKeyTests();
  _heldWithOthersTests();
  _markingTests();
  _changeTests();
  _pressDuringChangeTests();
  _typingOnTests();
  _newNamesTests();
  _escapeTests();
  _leavingTests();
  _placeTests();
  _composingTests();
  _screenReaderTests();
}

void _openingTests() {
  testWidgets('the list opens below the frame once something is typed, and '
      'moves nothing on the page', (tester) async {
    final next = named('next');
    await showFields(tester, [
      _field(text: 'mir'),
      TextField(
        key: const ValueKey('next'),
        hint: 'Album',
        text: '',
        onChanged: (_) {},
      ),
    ]);
    final (frame, behind) = (tester.getRect(_artist), tester.getRect(next));

    await tester.tap(_artist);
    await tester.pumpAndSettle();
    expect(_listed(tester), isEmpty);

    await _type(tester, 'a');
    expect(_listed(tester), ['Miranda Okafor', 'Mira Velde', 'Mirage']);
    expect(_marked(tester), isEmpty);
    var bottom = frame.bottom;
    for (final name in _listed(tester)) {
      final row = tester.getRect(targetNamed(name));
      expect(row.top, greaterThanOrEqualTo(bottom - 0.1), reason: name);
      expect(row.left, greaterThanOrEqualTo(frame.left), reason: name);
      expect(row.right, lessThanOrEqualTo(frame.right), reason: name);
      expect(row.height, greaterThanOrEqualTo(44), reason: name);
      bottom = row.bottom;
    }
    expect(tester.getRect(next), behind);
  });

  testWidgets('a field has a list only while it is given suggestions, and '
      'leaves the keys of one to the page without it', (tester) async {
    final keys = <LogicalKeyboardKey>[];
    Future<void> show(List<String> given) async {
      await showFields(tester, [_page(keys, _field(suggest: (_) => given))]);
      await tester.pumpAndSettle();
    }

    await show(const []);
    await _type(tester, 'mir');
    for (final key in [_down, _enter, _escape]) {
      await _key(tester, key);
    }
    expect(keys, [_down, _enter, _escape]);
    expect(_listed(tester), isEmpty);
    expect(shownIn(tester, _artist), 'mir');

    await typeIn(tester, _artist, 'a');
    keys.clear();
    await show(['Mira Velde']);
    expect(_listed(tester), ['Mira Velde']);
    for (final key in [_down, _escape]) {
      await _key(tester, key);
    }
    expect(keys, isEmpty);
  });

  testWidgets('the clear button of a field without the focus opens no list', (
    tester,
  ) async {
    final focus = testFocusNode();
    final reports = <String>[];
    await showFields(tester, [
      _field(
        text: 'mir',
        hasClearButton: true,
        focus: focus,
        reports: reports,
        suggest: (_) => _names,
      ),
    ]);

    await tester.tap(targetNamed('Clear'));
    await tester.pumpAndSettle();
    expect(reports, ['']);
    expect(focus.hasFocus, isFalse);
    expect(_listed(tester), isEmpty);
  });
}

void _choosingTests() {
  final ways = <String, Future<void> Function(WidgetTester tester)>{
    'a finger': (tester) => tester.tap(targetNamed('Mirage')),
    'a mouse': (tester) =>
        tester.tap(targetNamed('Mirage'), kind: PointerDeviceKind.mouse),
    'a screen reader': (tester) async =>
        tester.semantics.tap(find.semantics.byLabel('Mirage')),
    'the arrow keys and Enter': (tester) async {
      for (final key in [_down, _down, _down, _enter]) {
        await pressKey(tester, key);
      }
    },
  };
  for (final MapEntry(key: way, value: choose) in ways.entries) {
    testWidgets('a suggestion chosen by $way takes the place of the text, is '
        'reported once and closes the list until more is typed', (
      tester,
    ) async {
      final focus = testFocusNode();
      final (reports, submitted) = (<String>[], <String>[]);
      final keys = <LogicalKeyboardKey>[];
      await showFields(tester, [
        _page(
          keys,
          _field(reports: reports, submitted: submitted, focus: focus),
        ),
      ]);
      await _type(tester, 'mir');
      expect(_listed(tester), _names);
      var losses = 0;
      focus.addListener(() => losses += focus.hasFocus ? 0 : 1);

      await choose(tester);
      await tester.pumpAndSettle();
      expect(shownIn(tester, _artist), 'Mirage');
      expect(caretIn(tester, _artist), 6);
      expect(reports, ['mir', 'Mirage']);
      expect([submitted, keys], [isEmpty, isEmpty]);
      expect((focus.hasFocus, losses), (true, 0));
      // The caller has found it once more.
      expect(_listed(tester), isEmpty);

      await _key(tester, LogicalKeyboardKey.backspace);
      expect(reports, ['mir', 'Mirage', 'Mirag']);
      expect(_listed(tester), ['Mirage']);
    });
  }
}

void _heldKeyTests() {
  for (final key in [_enter, LogicalKeyboardKey.numpadEnter]) {
    testWidgets('${key.keyLabel} held down on a marked suggestion chooses it '
        'once and does nothing else, and its next press is for the page', (
      tester,
    ) async {
      final focus = testFocusNode();
      final (reports, submitted) = (<String>[], <String>[]);
      final keys = <LogicalKeyboardKey>[];
      await showFields(tester, [
        _page(
          keys,
          _field(reports: reports, submitted: submitted, focus: focus),
        ),
      ]);
      await _type(tester, 'mir');
      await _key(tester, _down);
      await _key(tester, _down);

      await tester.sendKeyDownEvent(key);
      for (var repeat = 0; repeat < 3; repeat++) {
        await tester.sendKeyRepeatEvent(key);
        await tester.pumpAndSettle();
      }
      expect(reports, ['mir', 'Mira Velde']);
      expect([submitted, keys], [isEmpty, isEmpty]);
      expect(focus.hasFocus, isTrue);
      expect(_listed(tester), isEmpty);
      await tester.sendKeyUpEvent(key);

      await tester.sendKeyDownEvent(key);
      await tester.sendKeyRepeatEvent(key);
      await tester.sendKeyUpEvent(key);
      expect(keys, [key, key]);
    });
  }
}

void _heldWithOthersTests() {
  testWidgets('Enter that chose a suggestion does nothing more until it is '
      'released, also when another key is released or pressed meanwhile', (
    tester,
  ) async {
    final (reports, submitted) = (<String>[], <String>[]);
    final keys = <LogicalKeyboardKey>[];
    await showFields(tester, [
      _page(keys, _field(reports: reports, submitted: submitted)),
    ]);
    await _type(tester, 'mir');

    await tester.sendKeyDownEvent(_down);
    await tester.sendKeyDownEvent(_enter);
    await tester.pumpAndSettle();
    expect(reports, ['mir', 'Miranda Okafor']);
    await tester.sendKeyUpEvent(_down);
    await tester.sendKeyRepeatEvent(_enter);
    expect([submitted, keys], [isEmpty, isEmpty]);

    await _key(tester, LogicalKeyboardKey.arrowLeft);
    keys.clear();
    await tester.sendKeyRepeatEvent(_enter);
    expect([submitted, keys], [isEmpty, isEmpty]);

    await tester.sendKeyUpEvent(_enter);
    await _key(tester, _enter);
    expect(keys, [_enter]);
    expect(reports, ['mir', 'Miranda Okafor']);
  });
}

void _markingTests() {
  testWidgets('the arrows mark one after the other, go round at both ends and '
      'leave the caret where it is', (tester) async {
    final keys = <LogicalKeyboardKey>[];
    await showFields(tester, [_page(keys, _field())]);
    await _type(tester, 'mir');
    await _key(tester, LogicalKeyboardKey.arrowLeft);
    keys.clear();

    for (final (key, marked) in [
      (_up, 'Mirko Lindholm'),
      (_down, 'Miranda Okafor'),
      (_down, 'Mira Velde'),
      (_up, 'Miranda Okafor'),
      (_up, 'Mirko Lindholm'),
    ]) {
      await _key(tester, key);
      expect(_marked(tester), [marked]);
    }
    expect(caretIn(tester, _artist), 2);
    expect(shownIn(tester, _artist), 'mir');
    expect(keys, isEmpty);
  });

  testWidgets('with none marked Enter is left to the page, and the action key '
      'hands over what was typed', (tester) async {
    final (reports, submitted) = (<String>[], <String>[]);
    final keys = <LogicalKeyboardKey>[];
    await showFields(tester, [
      _page(keys, _field(reports: reports, submitted: submitted)),
    ]);
    await _type(tester, 'mir');
    expect(_listed(tester), _names);

    await _key(tester, _enter);
    expect(keys, [_enter]);
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(
      [reports, submitted],
      [
        ['mir'],
        ['mir'],
      ],
    );
    expect(_listed(tester), isEmpty);
  });
}

void _changeTests() {
  testWidgets('the marked one stays marked while it is among the suggestions, '
      'then none is, and a list without any closes', (tester) async {
    final reports = <String>[];
    Future<void> give(List<String> names) async {
      await showFields(tester, [
        _field(reports: reports, suggest: (_) => names),
      ]);
      await tester.pumpAndSettle();
    }

    await give(['Miranda Okafor', 'Mira Velde', 'Mirage']);
    await _type(tester, 'mir');
    await _key(tester, _down);
    await _key(tester, _down);
    expect(_marked(tester), ['Mira Velde']);

    for (final (names, marked) in [
      (['Mirage', 'Mirko Lindholm', 'Mira Velde'], ['Mira Velde']),
      (['Mira Velde'], ['Mira Velde']),
      (['Miranda Okafor', 'Mira Velde'], ['Mira Velde']),
      (['Mirage', 'Miranda Okafor'], <String>[]),
      // It is not remembered.
      (['Mira Velde', 'Mirage'], <String>[]),
    ]) {
      await give(names);
      expect(_listed(tester), names);
      expect(_marked(tester), marked, reason: '$names');
    }

    await _key(tester, _down);
    expect(_marked(tester), ['Mira Velde']);
    await give([]);
    expect(_listed(tester), isEmpty);
    await _key(tester, _enter);
    expect(reports, ['mir']);

    // An answer that comes later.
    await give(['Mira Velde']);
    expect(_listed(tester), ['Mira Velde']);
    expect(_marked(tester), isEmpty);
  });
}

void _pressDuringChangeTests() {
  testWidgets('a finger that lifts after other names have come chooses none of '
      'them, and one that lifts after the same names chooses its own', (
    tester,
  ) async {
    final reports = <String>[];
    Future<void> give(List<String> names) async {
      await showFields(tester, [
        _field(reports: reports, suggest: (_) => names),
      ]);
      await tester.pumpAndSettle();
    }

    const before = ['Miranda Okafor', 'Mira Velde', 'Mirage'];
    await give(before);
    await _type(tester, 'mir');

    for (final (meanwhile, reported) in [
      // Another name takes the place under the finger.
      (['Mirage', 'Mirko Lindholm'], ['mir']),
      (['Miranda Okafor', 'Mirage'], ['mir']),
      (['Mirage', 'Miranda Okafor', 'Mira Velde'], ['mir']),
      ([...before], ['mir', 'Mira Velde']),
    ]) {
      await give(before);
      final finger = await tester.startGesture(
        tester.getCenter(targetNamed('Mira Velde')),
      );
      await tester.pump();
      await give(meanwhile);
      await finger.up();
      await tester.pumpAndSettle();
      expect(reports, reported, reason: '$meanwhile');
    }
  });
}

void _typingOnTests() {
  testWidgets('Enter after one more letter leaves the typed text, also while '
      'the names for the older text are still given', (tester) async {
    final reports = <String>[];
    final keys = <LogicalKeyboardKey>[];
    await showFields(tester, [
      _page(keys, _field(reports: reports, suggest: (_) => _names)),
    ]);
    await _type(tester, 'mir');
    await _key(tester, _down);
    expect(_marked(tester), ['Miranda Okafor']);

    await typeIn(tester, _artist, 'k');
    await tester.pumpAndSettle();
    expect(_listed(tester), _names);
    expect(_marked(tester), isEmpty);
    await _key(tester, _enter);
    expect(shownIn(tester, _artist), 'mirk');
    expect(reports, ['mir', 'mirk']);
    expect(keys, [_enter]);
  });
}

void _newNamesTests() {
  testWidgets('a list that was scrolled down stays there with the same names, '
      'and starts at the top or at the marked one with new ones', (
    tester,
  ) async {
    var given = [for (var i = 1; i <= 30; i++) 'Mira $i'];
    Future<void> show() async {
      await showFieldOnPhone(
        tester,
        _field(suggest: (_) => given),
        top: 100,
        keyboard: 336,
      );
      await tester.pumpAndSettle();
    }

    await show();
    await _type(tester, 'mir');
    await tester.drag(targetNamed('Mira 2'), const Offset(0, -3000));
    await tester.pumpAndSettle();
    given = [...given];
    await show();
    expect(targetNamed('Mira 1').hitTestable(), findsNothing);
    expect(targetNamed('Mira 30').hitTestable(), findsOne);

    given = [for (var i = 1; i <= 30; i++) 'Mirko $i'];
    await typeIn(tester, _artist, 'k');
    await tester.pumpAndSettle();
    expect(targetNamed('Mirko 1').hitTestable(), findsOne);
    expect(targetNamed('Mirko 30').hitTestable(), findsNothing);

    await _key(tester, _up);
    given = ['Mirka', ...given];
    await show();
    expect(targetNamed('Mirka').hitTestable(), findsNothing);
    expect(targetNamed('Mirko 30').hitTestable(), findsOne);
  });
}

void _escapeTests() {
  testWidgets('Escape closes the list and nothing else, and it stays closed '
      'until something is typed', (tester) async {
    final focus = testFocusNode();
    final reports = <String>[];
    final keys = <LogicalKeyboardKey>[];
    var given = _names;
    Future<void> show() async {
      await showFields(tester, [
        _page(
          keys,
          _field(reports: reports, focus: focus, suggest: (_) => given),
        ),
      ]);
      await tester.pumpAndSettle();
    }

    await show();
    await _type(tester, 'mi');
    await _key(tester, _down);
    await _key(tester, _escape);
    expect(_listed(tester), isEmpty);
    expect(keys, isEmpty);
    expect((shownIn(tester, _artist), focus.hasFocus), ('mi', true));

    given = ['Mira Velde', 'Mirage'];
    await show();
    expect(_listed(tester), isEmpty);
    await _key(tester, _escape);
    expect(keys, [_escape]);

    await typeIn(tester, _artist, 'r');
    await tester.pumpAndSettle();
    expect(_listed(tester), given);
    expect(_marked(tester), isEmpty);
    expect(reports, ['mi', 'mir']);
  });
}

void _leavingTests() {
  testWidgets('a press outside closes the list, and a finger leaves the focus '
      'in the field', (tester) async {
    final focus = testFocusNode();
    await showFields(tester, [_field(focus: focus)]);
    await _type(tester, 'mi');

    for (final (kind, keepsFocus) in [
      (PointerDeviceKind.touch, true),
      (PointerDeviceKind.mouse, false),
    ]) {
      await typeIn(tester, _artist, 'r');
      await tester.pumpAndSettle();
      expect(_listed(tester), isNotEmpty, reason: kind.name);
      await tester.tapAt(outsideFields, kind: kind);
      await tester.pumpAndSettle();
      expect(_listed(tester), isEmpty, reason: kind.name);
      expect(focus.hasFocus, keepsFocus, reason: kind.name);
      await _key(tester, LogicalKeyboardKey.backspace);
    }
  });

  testWidgets('the Tab key goes past the open list to the next field and '
      'closes it for good', (tester) async {
    final next = testFocusNode();
    await showFields(tester, [
      _field(),
      TextField(hint: 'Album', text: '', onChanged: (_) {}, focusNode: next),
    ]);
    await _type(tester, 'mir');
    expect(_listed(tester), _names);

    await _key(tester, LogicalKeyboardKey.tab);
    expect(next.hasFocus, isTrue);
    expect(_listed(tester), isEmpty);
    await tester.tap(_artist);
    await tester.pumpAndSettle();
    expect(_listed(tester), isEmpty);
  });
}

void _placeTests() {
  final many = [for (var i = 1; i <= 30; i++) 'Mira $i'];
  const keyboard = 336.0;
  for (final (place, top) in [('below', 100.0), ('above', 440.0)]) {
    testWidgets('a long list stands $place a field with more room there, clear '
        'of the keyboard, and scrolls to the marked one', (tester) async {
      await showFieldOnPhone(
        tester,
        _field(suggest: (_) => many),
        top: top,
        keyboard: keyboard,
      );
      await _type(tester, 'mir');
      final frame = tester.getRect(_artist);
      final room = place == 'below'
          ? Rect.fromLTRB(16, frame.bottom, 374, phoneWindow.height - keyboard)
          : Rect.fromLTRB(16, 0, 374, frame.top);

      expect(targetNamed('Mira 1').hitTestable(), findsOne);
      expect(targetNamed('Mira 30').hitTestable(), findsNothing);
      for (final (key, marked) in [(_up, 'Mira 30'), (_down, 'Mira 1')]) {
        await _key(tester, key);
        expect(targetNamed(marked).hitTestable(), findsOne);
        final row = tester.getRect(targetNamed(marked));
        expect(room.inflate(0.1).expandToInclude(row), room.inflate(0.1));
      }
    });
  }

  testWidgets('the open list stays at the frame when the page scrolls', (
    tester,
  ) async {
    final page = ScrollController();
    addTearDown(page.dispose);
    await showFields(tester, [
      SizedBox(
        height: 500,
        child: ListView(
          controller: page,
          children: [
            const SizedBox(height: 150),
            _field(),
            const SizedBox(height: 900),
          ],
        ),
      ),
    ]);
    await _type(tester, 'mir');
    double fromFrame() =>
        tester.getTopLeft(targetNamed(_names.first)).dy -
        tester.getRect(_artist).bottom;
    final (before, frame) = (fromFrame(), tester.getRect(_artist));

    page.jumpTo(page.offset + 60);
    await tester.pumpAndSettle();
    expect(tester.getRect(_artist).top, closeTo(frame.top - 60, 0.1));
    expect(fromFrame(), closeTo(before, 0.1));
  });

  testWidgets('the open list is gone while the frame is scrolled out of the '
      'page, and there again with it at the marked one', (tester) async {
    final scroll = await showFieldInList(tester, _field(suggest: (_) => many));
    await _type(tester, 'mir');
    await _key(tester, _up);
    expect(targetNamed('Mira 30').hitTestable(), findsOne);
    final list = tester.getRect(find.byType(ListView));
    final frame = tester.getRect(_artist);
    final (atField, outside) = (
      scroll.offset,
      scroll.offset + frame.bottom - list.top,
    );

    // Just out of the list, and so far that the list lays it out no more.
    for (final by in [42.0, 2000.0]) {
      scroll.jumpTo(outside + by);
      await tester.pumpAndSettle();
      expect(targetNamed('Mira 30'), findsNothing, reason: '$by pixels');
      expect(find.semantics.byLabel('30 suggestions'), findsNothing);

      scroll.jumpTo(atField);
      await tester.pumpAndSettle();
      expect(
        targetNamed('Mira 30').hitTestable(),
        findsOne,
        reason: 'back from $by pixels',
      );
    }

    scroll.jumpTo(outside - 20);
    await tester.pumpAndSettle();
    expect(find.semantics.byLabel('30 suggestions'), findsOne);
  });
}

void _composingTests() {
  testWidgets('what an input method composes outlives the list, a new error '
      'and the clear button, until a suggestion is chosen', (tester) async {
    final reports = <String>[];
    Future<void> show({List<String> given = const [], String? error}) async {
      await showFields(tester, [
        _field(
          reports: reports,
          error: error,
          hasClearButton: true,
          suggest: (_) => given,
        ),
      ]);
      await tester.pumpAndSettle();
    }

    await show();
    await tester.showKeyboard(_artist);
    await tester.pump();
    tester.testTextInput.log.clear();
    await composeText(tester, 'mir');

    for (final (given, error) in [
      (_names, null),
      (['Mirage'], 'No such artist.'),
      (<String>[], null),
      (_names, null),
    ]) {
      await show(given: given, error: error);
      expect(_listed(tester), given);
      expect(shownIn(tester, _artist), 'mir');
      expect(composingIn(tester, _artist), const TextRange(start: 0, end: 3));
    }
    // The input method was not told of another text, which would end it.
    expect(
      tester.testTextInput.log.map((call) => call.method),
      isNot(contains('TextInput.setEditingState')),
    );
    expect(reports, ['mir']);

    await tester.tap(targetNamed('Mirage'));
    await tester.pumpAndSettle();
    expect(composingIn(tester, _artist), TextRange.empty);
    expect(
      tester.testTextInput.editingState,
      allOf(containsPair('text', 'Mirage'), containsPair('composingBase', -1)),
    );
    expect(reports, ['mir', 'Mirage']);
  });

  testWidgets('the arrows, Enter and Escape are left to an input method while '
      'it composes', (tester) async {
    final reports = <String>[];
    final keys = <LogicalKeyboardKey>[];
    await showFields(tester, [_page(keys, _field(reports: reports))]);
    await tester.showKeyboard(_artist);
    await tester.pump();
    await composeText(tester, 'mir');
    await tester.pumpAndSettle();
    expect(_listed(tester), _names);

    for (final key in [_down, _enter, _escape]) {
      await _key(tester, key);
    }
    expect(keys, [_down, _enter, _escape]);
    expect(_marked(tester), isEmpty);
    expect(_listed(tester), _names);
    expect(shownIn(tester, _artist), 'mir');
    expect(composingIn(tester, _artist), const TextRange(start: 0, end: 3));
    expect(reports, ['mir']);
  });
}

void _screenReaderTests() {
  testWidgets('a screen reader hears how many suggestions there are and finds '
      'a button for each, the marked one selected', (tester) async {
    await showFields(tester, [_field()]);
    await _type(tester, 'mir');
    expect(spokenNode('4 suggestions'), isSemantics(isLiveRegion: true));

    await _key(tester, _down);
    for (final name in _names) {
      expect(
        spokenNode(name),
        isSemantics(
          isButton: true,
          hasTapAction: true,
          isSelected: name == 'Miranda Okafor',
        ),
      );
    }

    await typeIn(tester, _artist, 'k');
    await tester.pumpAndSettle();
    expect(_listed(tester), ['Mirko Lindholm']);
    expect(spokenNode('1 suggestion'), isSemantics(isLiveRegion: true));
    expect(find.semantics.byLabel('4 suggestions'), findsNothing);
  });
}
