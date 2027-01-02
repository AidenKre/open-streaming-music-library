import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/text_field.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/osml_themes.dart';
import '../../helpers/pressables.dart';
import '../../helpers/text_fields.dart';

final _name = named('name');

void main() {
  setUpAll(loadAppFonts);

  _typingTests();
  _givenTextTests();
  _filterTests();
  _severalLinesTests();
  _keyboardTests();
  _keyboardThemeTests();
  _actionTests();
}

void _typingTests() {
  testWidgets('letters are typed and deleted at the caret, and only a change '
      'of the text is reported, once', (tester) async {
    final reports = <String>[];
    await showFields(tester, [
      KeptField(
        key: const ValueKey('name'),
        text: 'mia',
        reports: reports,
        field: (text, onChanged) =>
            TextField(label: 'Name', text: text, onChanged: onChanged),
      ),
    ]);
    await tester.showKeyboard(_name);
    expect(caretIn(tester, _name), 3);

    await pressKey(tester, LogicalKeyboardKey.arrowLeft);
    expect(caretIn(tester, _name), 2);
    expect(reports, isEmpty);

    await typeIn(tester, _name, 'r');
    expect(shownIn(tester, _name), 'mira');
    expect(caretIn(tester, _name), 3);
    expect(reports, ['mira']);

    await pressKey(tester, LogicalKeyboardKey.backspace);
    expect(caretIn(tester, _name), 2);
    await pressKey(tester, LogicalKeyboardKey.delete);
    expect(shownIn(tester, _name), 'mi');
    expect(reports, ['mira', 'mia', 'mi']);
  });

  testWidgets('a password shows a * for each letter and reports the letters', (
    tester,
  ) async {
    final reports = <String>[];
    await showFields(tester, [
      KeptField(
        key: const ValueKey('name'),
        text: 'sunday-ride',
        reports: reports,
        field: (text, onChanged) => TextField(
          label: 'Password',
          text: text,
          onChanged: onChanged,
          isObscured: true,
        ),
      ),
    ]);
    expect(shownIn(tester, _name), '***********');

    await tester.showKeyboard(_name);
    await pressKey(tester, LogicalKeyboardKey.backspace);
    expect(shownIn(tester, _name), '**********');
    expect(reports, ['sunday-rid']);

    // Whether the system shows the last typed letter for a moment.
    final system = tester.platformDispatcher;
    addTearDown(system.resetBrieflyShowPassword);
    system.brieflyShowPasswordTestValue = false;
    await typeIn(tester, _name, 'e');
    expect(shownIn(tester, _name), '***********');

    system.brieflyShowPasswordTestValue = true;
    await typeIn(tester, _name, 's');
    expect(shownIn(tester, _name), '***********s');
    await tester.pump(const Duration(seconds: 2));
    expect(shownIn(tester, _name), '************');
    expect(reports, ['sunday-rid', 'sunday-ride', 'sunday-rides']);
  });
}

void _givenTextTests() {
  testWidgets('a new text from the caller takes the place of what is typed and '
      'is not reported, and any other rebuild changes nothing', (tester) async {
    final reports = <String>[];
    Future<void> show(String text, {String? error}) => showFields(tester, [
      TextField(
        key: const ValueKey('name'),
        label: 'Name',
        text: text,
        onChanged: reports.add,
        error: error,
      ),
    ]);
    await show('');
    await tester.enterText(_name, 'mira');
    await pressKey(tester, LogicalKeyboardKey.arrowLeft);

    // The caller has not kept what it was told yet, then it has.
    for (final (text, error) in [('', 'Too short.'), ('mira', null)]) {
      await show(text, error: error);
      expect(shownIn(tester, _name), 'mira', reason: 'given "$text"');
      expect(caretIn(tester, _name), 3, reason: 'given "$text"');
    }

    await show('Mira Velde');
    expect(shownIn(tester, _name), 'Mira Velde');
    expect(caretIn(tester, _name), 10);
    expect(reports, ['mira']);
  });

  testWidgets('a caller that answers a change with another text is not told of '
      'its own', (tester) async {
    final reports = <String>[];
    await showFields(tester, [
      KeptField(
        key: const ValueKey('name'),
        reports: reports,
        keep: (text) => text.toUpperCase(),
        field: (text, onChanged) =>
            TextField(label: 'Name', text: text, onChanged: onChanged),
      ),
    ]);
    await tester.showKeyboard(_name);

    await typeIn(tester, _name, 'mi');
    expect(shownIn(tester, _name), 'MI');
    await typeIn(tester, _name, 'r');
    expect(shownIn(tester, _name), 'MIR');
    expect(caretIn(tester, _name), 3);
    expect(reports, ['mi', 'MIr']);
  });
}

void _filterTests() {
  testWidgets('what is typed goes through each filter in order before it is '
      'reported, and the text of the caller through none', (tester) async {
    final reports = <String>[];
    await showFields(tester, [
      KeptField(
        key: const ValueKey('name'),
        text: 'c. 2019',
        reports: reports,
        field: (text, onChanged) => TextField(
          label: 'Year',
          text: text,
          onChanged: onChanged,
          inputFormatters: [
            FilteringTextInputFormatter.digitsOnly,
            LengthLimitingTextInputFormatter(4),
          ],
        ),
      ),
    ]);
    expect(shownIn(tester, _name), 'c. 2019');
    expect(reports, isEmpty);

    await tester.enterText(_name, 'y2k2024');
    await tester.pump();
    expect(shownIn(tester, _name), '2202');
    expect(reports, ['2202']);
  });
}

void _severalLinesTests() {
  testWidgets('a field of several lines has room for three and grows with a '
      'fourth, typed or wrapped', (tester) async {
    await showFields(tester, [
      KeptField(
        key: const ValueKey('name'),
        field: (text, onChanged) => TextField(
          label: 'Notes',
          text: text,
          onChanged: onChanged,
          isMultiLine: true,
        ),
      ),
    ]);
    Future<double> heightWith(String text) async {
      await tester.enterText(_name, text);
      await tester.pump();
      final field = tester.getRect(_name).inflate(0.1);
      final typed = editableIn(tester, _name);
      final corner = typed.localToGlobal(Offset.zero);
      expect(field.expandToInclude(corner & typed.size), field);
      return field.height;
    }

    final empty = await heightWith('');
    final line = editableIn(tester, _name).preferredLineHeight;
    expect(empty, greaterThan(3 * line));
    expect(await heightWith('one\ntwo\nthree'), closeTo(empty, 1));

    final four = await heightWith('one\ntwo\nthree\nfour');
    expect(four, closeTo(empty + line, 2));
    // 40 letters fill a line of this width, so these need four or more.
    expect(
      await heightWith('twenty letters long ' * 8),
      greaterThanOrEqualTo(four),
    );
  });
}

typedef _Asked = ({
  String name,
  TextField Function(String text, ValueChanged<String> onChanged) field,
  Map<String, Object?> keyboard,
});

const _uncorrected = {
  'autocorrect': false,
  'enableSuggestions': false,
  'smartDashesType': '0',
  'smartQuotesType': '0',
};

/// What a field asks of the keyboard, in the words the system gets.
final _asked = <_Asked>[
  (
    name: 'a plain field',
    field: (text, onChanged) =>
        TextField(label: 'Title', text: text, onChanged: onChanged),
    keyboard: {
      'inputType': _keyboardNamed('text'),
      'inputAction': 'TextInputAction.done',
      'obscureText': false,
      'autocorrect': true,
      'enableSuggestions': true,
      'enableIMEPersonalizedLearning': true,
      'smartDashesType': '1',
      'smartQuotesType': '1',
      'autofill': null,
    },
  ),
  (
    name: 'an address',
    field: (text, onChanged) => TextField(
      label: 'Server',
      text: text,
      onChanged: onChanged,
      keyboard: TextInputType.url,
      action: TextInputAction.next,
      autocorrect: false,
    ),
    keyboard: {
      ..._uncorrected,
      'inputType': _keyboardNamed('url'),
      'inputAction': 'TextInputAction.next',
    },
  ),
  (
    name: 'a number',
    field: (text, onChanged) => TextField(
      label: 'Year',
      text: text,
      onChanged: onChanged,
      keyboard: TextInputType.number,
    ),
    keyboard: {
      'inputType': {
        'name': 'TextInputType.number',
        // Without it an iPhone shows a keyboard that has no action key.
        'signed': true,
        'decimal': false,
      },
    },
  ),
  (
    name: 'a search',
    field: (text, onChanged) => TextField(
      hint: 'Search music',
      text: text,
      onChanged: onChanged,
      action: TextInputAction.search,
    ),
    keyboard: {'inputAction': 'TextInputAction.search'},
  ),
  (
    name: 'a user name',
    field: (text, onChanged) => TextField(
      label: 'Username',
      text: text,
      onChanged: onChanged,
      autofillHints: const [AutofillHints.username],
    ),
    keyboard: {
      'autofill': containsPair('hints', ['username']),
    },
  ),
  (
    name: 'a password',
    field: (text, onChanged) => TextField(
      label: 'Password',
      text: text,
      onChanged: onChanged,
      isObscured: true,
      autofillHints: const [AutofillHints.password],
    ),
    keyboard: {
      ..._uncorrected,
      'obscureText': true,
      'enableIMEPersonalizedLearning': false,
      'autofill': containsPair('hints', ['password']),
    },
  ),
  (
    name: 'several lines',
    field: (text, onChanged) => TextField(
      label: 'Notes',
      text: text,
      onChanged: onChanged,
      isMultiLine: true,
      keyboard: TextInputType.url,
      action: TextInputAction.next,
    ),
    keyboard: {
      'inputType': _keyboardNamed('multiline'),
      'inputAction': 'TextInputAction.newline',
    },
  ),
];

Map<String, Object?> _keyboardNamed(String name) => {
  'name': 'TextInputType.$name',
  'signed': null,
  'decimal': null,
};

void _keyboardTests() {
  for (final asked in _asked) {
    testWidgets('${asked.name} asks for its own keyboard', (tester) async {
      await showFields(tester, [
        KeptField(key: const ValueKey('name'), field: asked.field),
      ]);
      await tester.showKeyboard(_name);

      final keyboard = tester.testTextInput.setClientArgs!;
      expect({
        for (final key in asked.keyboard.keys) key: keyboard[key],
      }, asked.keyboard);
    });
  }
}

void _keyboardThemeTests() {
  testWidgets('the keyboard is as dark as the theme', (tester) async {
    for (final MapEntry(key: theme, value: tokens) in osmlThemes.entries) {
      await showFields(tester, tokens: tokens, [
        TextField(
          key: const ValueKey('name'),
          label: 'Name',
          text: '',
          onChanged: (_) {},
        ),
      ]);
      await tester.showKeyboard(_name);

      expect(
        tester.testTextInput.setClientArgs!['keyboardAppearance'],
        'Brightness.$theme',
      );
      await showFields(tester, []);
    }
  });
}

void _actionTests() {
  testWidgets('the next key brings the focus to the next field, past the clear '
      'button, and hands over the text', (tester) async {
    final (first, second) = (testFocusNode(), testFocusNode());
    final submitted = <String>[];
    await showFields(tester, [
      TextField(
        key: const ValueKey('name'),
        label: 'Username',
        text: 'mira',
        onChanged: (_) {},
        action: TextInputAction.next,
        onSubmit: submitted.add,
        focusNode: first,
        hasClearButton: true,
      ),
      TextField(
        key: const ValueKey('password'),
        label: 'Password',
        text: '',
        onChanged: (_) {},
        focusNode: second,
      ),
    ]);
    await tester.showKeyboard(_name);

    await tester.testTextInput.receiveAction(TextInputAction.next);
    await tester.pump();
    expect((first.hasFocus, second.hasFocus), (false, true));
    expect(tester.testTextInput.isVisible, isTrue);
    expect(submitted, ['mira']);
  });

  testWidgets('a caller that moves the focus when a text is handed over has '
      'the last word', (tester) async {
    final (second, third) = (testFocusNode(), testFocusNode());
    TextField field(String name, {FocusNode? focus}) => TextField(
      key: ValueKey(name),
      label: name,
      text: '',
      onChanged: (_) {},
      action: TextInputAction.next,
      onSubmit: (_) => third.requestFocus(),
      focusNode: focus,
    );
    await showFields(tester, [
      field('name'),
      field('second', focus: second),
      field('third', focus: third),
    ]);
    await tester.showKeyboard(_name);

    await tester.testTextInput.receiveAction(TextInputAction.next);
    await tester.pump();
    expect((second.hasFocus, third.hasFocus), (false, true));
  });

  for (final action in [TextInputAction.done, TextInputAction.search]) {
    testWidgets('the ${action.name} key hands over the text once and puts the '
        'keyboard away', (tester) async {
      final focus = testFocusNode();
      final submitted = <String>[];
      await showFields(tester, [
        TextField(
          key: const ValueKey('name'),
          hint: 'Search music',
          text: 'mira',
          onChanged: (_) {},
          action: action,
          onSubmit: submitted.add,
          focusNode: focus,
        ),
      ]);
      await tester.showKeyboard(_name);

      await tester.testTextInput.receiveAction(action);
      await tester.pump();
      expect(submitted, ['mira']);
      expect(focus.hasFocus, isFalse);
      expect(tester.testTextInput.isVisible, isFalse);
    });
  }
}
