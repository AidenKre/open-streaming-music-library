import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/sign.dart';
import 'package:frontend/ui/design/text_field.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/pressables.dart';
import '../../helpers/text_fields.dart';
import '../../helpers/typed_parts.dart';

final _search = named('search');

final _systems = TargetPlatformVariant(systemsOfFields);

const _fingerAndMouse = [PointerDeviceKind.touch, PointerDeviceKind.mouse];

/// A search field that reports to nobody.
TextField _field({
  String name = 'search',
  String text = 'mira velde',
  FocusNode? focus,
  bool enabled = true,
  bool isReadOnly = false,
  bool autofocus = false,
  bool hasClearButton = false,
  OsmlSign? sign,
  String? note,
}) => TextField(
  key: ValueKey(name),
  hint: 'Search music',
  text: text,
  onChanged: (_) {},
  focusNode: focus,
  enabled: enabled,
  isReadOnly: isReadOnly,
  autofocus: autofocus,
  hasClearButton: hasClearButton,
  sign: sign,
  note: note,
);

TextField _nextField(FocusNode focus) => TextField(
  key: const ValueKey('next'),
  label: 'Next',
  text: '',
  onChanged: (_) {},
  focusNode: focus,
);

void main() {
  setUpAll(loadAppFonts);

  _pressTests();
  _outsideTests();
  _focusTests();
  _clearTests();
  _clearButtonTests();
  _disabledTests();
  _readOnlyTests();
}

void _pressTests() {
  for (final (:kind, :moment, :focusedWhileDown) in [
    (kind: PointerDeviceKind.touch, moment: 'lifts', focusedWhileDown: false),
    (
      kind: PointerDeviceKind.mouse,
      moment: 'goes down',
      focusedWhileDown: true,
    ),
  ]) {
    testWidgets(
      'a press by ${kind.name} opens the keyboard as it $moment, with '
      'the caret at the nearest letter',
      variant: _systems,
      (tester) async {
        final focus = testFocusNode();
        await showFields(tester, [_field(focus: focus)]);
        final letter = letterIn(tester, _search, 2);
        // In the frame, over the letters.
        final y = tester.getRect(_search).top + 4;

        final press = await tester.startGesture(
          Offset(letter.right - 1, y),
          kind: kind,
        );
        await tester.pump(kPressTimeout);
        expect(focus.hasFocus, focusedWhileDown);
        await press.up();
        await tester.pump();
        expect(focus.hasFocus, isTrue);
        expect(tester.testTextInput.isVisible, isTrue);
        expect(caretIn(tester, _search), 3);

        await tester.pump(kDoubleTapTimeout);
        await tester.tapAt(Offset(letter.left + 1, y), kind: kind);
        await tester.pump();
        expect(caretIn(tester, _search), 2);
      },
    );
  }

  testWidgets('a press on any part of the frame gives the focus and never '
      'takes it', (tester) async {
    final focus = testFocusNode();
    await showFields(tester, [
      _field(text: '', focus: focus, sign: OsmlSign.search, note: '56 tracks'),
    ]);

    for (final (part, at) in [
      ('corner', tester.getTopLeft(_search) + const Offset(3, 3)),
      ('sign', tester.getCenter(find.byType(Sign))),
      ('hint', tester.getCenter(wordsIn(_search, 'Search music'))),
      ('note', tester.getCenter(wordsIn(_search, '56 tracks'))),
    ]) {
      for (final kind in _fingerAndMouse) {
        await tester.tapAt(at, kind: kind);
        await tester.pump(kDoubleTapTimeout);
        expect(focus.hasFocus, isTrue, reason: '$part by ${kind.name}');
      }
      focus.unfocus();
      await tester.pump();
    }
  });

  testWidgets('a finger that scrolls the page from a field does not focus it', (
    tester,
  ) async {
    final focus = testFocusNode();
    final page = ScrollController();
    addTearDown(page.dispose);
    await showFields(tester, [
      SizedBox(
        height: 300,
        child: ListView(
          controller: page,
          children: [
            _field(focus: focus),
            const SizedBox(height: 900),
          ],
        ),
      ),
    ]);

    await tester.drag(_search, const Offset(0, -100));
    await tester.pump();
    expect(page.offset, greaterThan(50));
    expect(focus.hasFocus, isFalse);
  });

  testWidgets('a screen reader that activates a field gives it the focus and '
      'opens the keyboard', (tester) async {
    final focus = testFocusNode();
    await showFields(tester, [_field(focus: focus)]);
    tester.semantics.tap(find.semantics.byLabel('Search music'));
    await tester.pump();
    expect(focus.hasFocus, isTrue);
    expect(tester.testTextInput.isVisible, isTrue);
  });

  testWidgets('a press on a field that has the focus opens the keyboard again '
      'after it was put away', (tester) async {
    await showFields(tester, [_field()]);
    await tester.tap(_search);
    await tester.pump(kDoubleTapTimeout);
    tester.testTextInput.hide();

    await tester.tap(_search);
    await tester.pump();
    expect(tester.testTextInput.isVisible, isTrue);
  });
}

void _outsideTests() {
  testWidgets(
    'a mouse press outside takes the focus away, and that of a '
    'finger leaves it',
    variant: _systems,
    (tester) async {
      final focus = testFocusNode();
      await showFields(tester, [_field(focus: focus)]);
      await tester.showKeyboard(_search);
      await tester.pump();

      await tester.tapAt(outsideFields);
      await tester.pump();
      expect(focus.hasFocus, isTrue);

      await tester.tapAt(outsideFields, kind: PointerDeviceKind.mouse);
      await tester.pump();
      expect(focus.hasFocus, isFalse);
    },
  );
}

void _focusTests() {
  testWidgets('the Tab key leaves the same selection in a field on every '
      'system', (tester) async {
    final selections = <TextSelection>{};
    try {
      for (final system in _systems.values) {
        debugDefaultTargetPlatformOverride = system;
        final focus = testFocusNode();
        await showFields(tester, [_field(name: system.name, focus: focus)]);
        await pressKey(tester, LogicalKeyboardKey.tab);

        expect(focus.hasFocus, isTrue, reason: system.name);
        selections.add(selectionIn(tester, named(system.name)));
      }
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
    expect(selections, hasLength(1));
  });

  testWidgets('a field that asks for it has the focus when it is first shown, '
      'and does not take it again', (tester) async {
    final focus = testFocusNode();
    await showFields(tester, [_field(focus: focus, autofocus: true)]);
    expect(focus.hasFocus, isTrue);
    expect(tester.testTextInput.isVisible, isTrue);

    focus.unfocus();
    await tester.pump();
    await showFields(tester, [
      _field(text: 'mira', focus: focus, autofocus: true),
    ]);
    expect(focus.hasFocus, isFalse);
  });

  testWidgets('the focus node of the caller works until it is taken back, and '
      'outlives the field', (tester) async {
    final (first, second) = (testFocusNode(), testFocusNode());
    await showFields(tester, [_field(focus: first)]);
    first.requestFocus();
    await tester.pump();
    expect(tester.testTextInput.isVisible, isTrue);

    await showFields(tester, [_field(focus: second)]);
    second.requestFocus();
    await tester.pump();
    expect((first.hasFocus, second.hasFocus), (false, true));

    await showFields(tester, [_field()]);
    await tester.tap(_search);
    await tester.pump();
    expect((first.hasFocus, second.hasFocus), (false, false));
    expect(tester.testTextInput.isVisible, isTrue);

    await showFields(tester, []);
    // A node that was disposed refuses a listener.
    for (final node in [first, second]) {
      expect(() => node.addListener(() {}), returnsNormally);
    }
  });
}

/// A search field with a clear button and a caller that keeps its text.
KeptField _clearable({
  String text = 'mira',
  List<String>? reports,
  FocusNode? focus,
}) => KeptField(
  key: const ValueKey('search'),
  text: text,
  reports: reports,
  field: (text, onChanged) => TextField(
    hint: 'Search music',
    text: text,
    onChanged: onChanged,
    focusNode: focus,
    hasClearButton: true,
  ),
);

void _clearTests() {
  final presses = <String, Future<void> Function(WidgetTester tester)>{
    for (final kind in _fingerAndMouse)
      kind.name: (tester) => tester.tap(clearIn(_search), kind: kind),
    'screen reader': (tester) async =>
        tester.semantics.tap(find.semantics.byLabel('Clear')),
  };
  for (final MapEntry(key: name, value: press) in presses.entries) {
    testWidgets('clear by $name empties the field, reports it once and keeps '
        'the focus throughout', (tester) async {
      final focus = testFocusNode();
      final reports = <String>[];
      await showFields(tester, [_clearable(reports: reports, focus: focus)]);
      await tester.showKeyboard(_search);
      var losses = 0;
      focus.addListener(() => losses += focus.hasFocus ? 0 : 1);

      await press(tester);
      await tester.pump();
      expect(reports, ['']);
      expect(shownIn(tester, _search), isEmpty);
      expect(losses, 0);
      expect(focus.hasFocus, isTrue);
      expect(tester.testTextInput.isVisible, isTrue);

      await typeIn(tester, _search, 'a');
      expect(shownIn(tester, _search), 'a');
      expect(reports, ['', 'a']);
    });
  }

  testWidgets('clear on a field without the focus leaves the focus where it '
      'is', (tester) async {
    final (cleared, other) = (testFocusNode(), testFocusNode());
    final reports = <String>[];
    await showFields(tester, [
      _clearable(reports: reports, focus: cleared),
      _field(name: 'other', focus: other),
    ]);
    await tester.showKeyboard(named('other'));

    await tester.tap(clearIn(_search));
    await tester.pump();
    expect(reports, ['']);
    expect((cleared.hasFocus, other.hasFocus), (false, true));
  });
}

void _clearButtonTests() {
  testWidgets('the clear button is there while something is typed', (
    tester,
  ) async {
    await showFields(tester, [_clearable(text: '')]);
    expect(clearIn(_search), findsNothing);

    await tester.enterText(_search, 'm');
    await tester.pump();
    expect(clearIn(_search), findsOne);

    await pressKey(tester, LogicalKeyboardKey.backspace);
    expect(clearIn(_search), findsNothing);
  });

  testWidgets('the Tab key passes the clear button by', (tester) async {
    final (first, second) = (testFocusNode(), testFocusNode());
    await showFields(tester, [
      _clearable(focus: first),
      _field(name: 'other', focus: second),
    ]);
    await tester.showKeyboard(_search);
    expect(clearIn(_search), findsOne);

    await pressKey(tester, LogicalKeyboardKey.tab);
    expect((first.hasFocus, second.hasFocus), (false, true));
  });
}

void _disabledTests() {
  testWidgets('a disabled field takes no press and no focus, has no clear '
      'button and is spoken as disabled', (tester) async {
    final (disabled, next) = (testFocusNode(), testFocusNode());
    await showFields(tester, [
      _field(focus: disabled, enabled: false, hasClearButton: true),
      _nextField(next),
    ]);
    expect(shownIn(tester, _search), 'mira velde');
    expect(clearIn(_search), findsNothing);
    expect(
      spokenNode('Search music'),
      isSemantics(
        isTextField: true,
        value: 'mira velde',
        hasEnabledState: true,
        isEnabled: false,
        hasTapAction: false,
      ),
    );

    for (final kind in _fingerAndMouse) {
      await tester.tap(_search, kind: kind);
      await tester.pump(kDoubleTapTimeout);
      expect(disabled.hasFocus, isFalse, reason: kind.name);
    }
    await pressKey(tester, LogicalKeyboardKey.tab);
    expect((disabled.hasFocus, next.hasFocus), (false, true));
  });

  testWidgets('a field that is disabled while it has the focus loses it, and '
      'works again once it is enabled', (tester) async {
    final focus = testFocusNode();
    await showFields(tester, [_field(focus: focus)]);
    await tester.tap(_search);
    await tester.pump(kDoubleTapTimeout);
    expect(focus.hasFocus, isTrue);

    await showFields(tester, [_field(focus: focus, enabled: false)]);
    await tester.pump();
    expect(focus.hasFocus, isFalse);
    expect(tester.testTextInput.isVisible, isFalse);

    await showFields(tester, [_field(focus: focus)]);
    await tester.tap(_search);
    await tester.pump();
    expect(focus.hasFocus, isTrue);
  });
}

void _readOnlyTests() {
  testWidgets('a field that is read-only takes no press and no focus, has no '
      'clear button and is spoken as read-only, not as disabled', (
    tester,
  ) async {
    final (readOnly, next) = (testFocusNode(), testFocusNode());
    await showFields(tester, [
      _field(focus: readOnly, isReadOnly: true, hasClearButton: true),
      _nextField(next),
    ]);
    expect(shownIn(tester, _search), 'mira velde');
    expect(clearIn(_search), findsNothing);
    expect(
      spokenNode('Search music'),
      isSemantics(
        isTextField: true,
        value: 'mira velde',
        isReadOnly: true,
        hasEnabledState: true,
        isEnabled: true,
        hasTapAction: false,
      ),
    );

    for (final kind in _fingerAndMouse) {
      await tester.tap(_search, kind: kind);
      await tester.pump(kDoubleTapTimeout);
      expect(readOnly.hasFocus, isFalse, reason: kind.name);
    }
    await pressKey(tester, LogicalKeyboardKey.tab);
    expect((readOnly.hasFocus, next.hasFocus), (false, true));
  });
}
