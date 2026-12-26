import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/app_info.dart';
import 'package:frontend/models/metadata_edit.dart';
import 'package:frontend/ui/common/tag_form.dart';
import 'package:frontend/ui/design/box.dart';
import 'package:frontend/ui/design/text_field.dart';
import 'package:frontend/ui/design/tokens.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/fake_clipboard.dart';
import '../../helpers/osml_app.dart';
import '../../helpers/text_fields.dart';
import '../../helpers/typed_parts.dart';
import '../design/choosing.dart' show targetNamed;
import 'tag_form_stage.dart';

const _untouched = MetadataEdit.empty();

const _fixedArtistField = FieldDescriptor(
  key: 'artist',
  label: 'Artist',
  valueType: 'text',
  editable: false,
);

final _title = fieldLabelled('Title');
final _artist = fieldLabelled('Artist');
final _year = fieldLabelled('Year');
final _track = fieldLabelled('Track');

Future<void> _show(
  WidgetTester tester,
  TagFormPage page, {
  Size window = phoneWindow,
}) async {
  tester.view
    ..devicePixelRatio = 1
    ..physicalSize = window;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    osmlApp(
      OsmlTokens.dark,
      SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: page.form,
      ),
    ),
  );
  await tester.pump();
}

/// Gives [field] the focus and puts the caret before the letter at [index], or
/// selects up to the one at [end].
Future<void> _putCaret(
  WidgetTester tester,
  Finder field,
  int index, {
  int? end,
}) async {
  await tester.showKeyboard(field);
  await tester.pump();
  tester.testTextInput.updateEditingValue(
    TextEditingValue(
      text: shownIn(tester, field),
      selection: TextSelection(baseOffset: index, extentOffset: end ?? index),
    ),
  );
  await tester.pump();
}

Future<void> _empty(WidgetTester tester, Finder field) async {
  await tester.enterText(field, '');
  await tester.pump();
}

void main() {
  setUpAll(loadAppFonts);

  _descriptorTests();
  _editTests();
  _suggestionTests();
  _rebuildTests();
  _numberTests();
  _pasteTests();
  _textLengthTests();
  _numberKeyboardTests();
  _hintTests();
  _readOnlyTests();
  _longTagTests();
  _levelTests();
  _mixedTests();
  _undoTests();
}

void _descriptorTests() {
  testWidgets('a descriptor no layout names, of a type the app does not know, '
      'is a field below the others and reports its text', (tester) async {
    final page = TagFormPage(
      fields: const [
        FieldDescriptor(key: 'mood', label: 'Mood', valueType: 'enum'),
        FieldDescriptor(key: 'bpm', label: 'Beats', valueType: 'int'),
        titleField,
        artistField,
      ],
      stored: const {'mood': 'calm', 'bpm': 96},
      compact: const TagLayout([
        TagLine(['artist', 'title']),
      ]),
    );
    await _show(tester, page);

    expect(labelsOfFields(tester), ['Artist', 'Title', 'Mood', 'Beats']);
    final mood = fieldLabelled('Mood');
    expect(shownIn(tester, mood), 'calm');
    expect(shownIn(tester, fieldLabelled('Beats')), '96');
    expect(
      tester.getTopLeft(mood).dy,
      greaterThan(tester.getBottomLeft(_artist).dy),
    );
    expect(
      tester.getTopLeft(fieldLabelled('Beats')).dy,
      greaterThan(tester.getBottomLeft(mood).dy),
    );

    await tester.enterText(mood, 'wild');
    expect(page.edit.toPayload(), {'mood': 'wild'});
  });

  testWidgets('a field that a layout names and the server does not list is '
      'left out, and one beside it takes the line', (tester) async {
    await _show(
      tester,
      TagFormPage(
        fields: const [titleField, artistField],
        compact: const TagLayout([
          TagLine(['year', 'date']),
          TagLine(['genre', 'artist']),
        ]),
      ),
    );

    expect(labelsOfFields(tester), ['Artist', 'Title']);
    expect(tester.getTopLeft(_artist), const Offset(16, 16));
    expect(tester.getSize(_artist).width, 358);
  });
}

void _editTests() {
  testWidgets('an emptied field is in the edit as cleared and stays empty, '
      'and one nobody touched is not in it', (tester) async {
    final page = TagFormPage(
      fields: const [titleField, artistField, trackField],
      stored: const {'title': 'Low Tide', 'artist': 'Ada', 'track_number': 7},
    );
    await _show(tester, page);
    await _putCaret(tester, _artist, 1);
    expect(page.edit.toPayload(), isEmpty);

    await _empty(tester, _title);
    expect(page.edit.toPayload(), {'title': null});

    await _empty(tester, _track);
    expect(page.edit.toPayload(), {'title': null, 'track_number': null});
    expect(shownIn(tester, _title), isEmpty);
    expect(shownIn(tester, _track), isEmpty);
    expect(shownIn(tester, _artist), 'Ada');
  });

  testWidgets('a dropped edit and another file each show what is stored', (
    tester,
  ) async {
    final page = TagFormPage(
      fields: const [titleField, trackField],
      stored: const {'title': 'Low Tide', 'track_number': 7},
    );
    await _show(tester, page);
    await tester.enterText(_title, 'High Tide');
    await tester.enterText(_track, '007');
    await tester.pump();
    expect(shownIn(tester, _track), '007');

    page.rebuild(() => page.edit = _untouched);
    await tester.pump();
    expect(shownIn(tester, _title), 'Low Tide');
    expect(shownIn(tester, _track), '7');

    page.rebuild(() => page.stored = const {'title': 'Ebb'});
    await tester.pump();
    expect(shownIn(tester, _title), 'Ebb');
    expect(shownIn(tester, _track), isEmpty);
  });
}

void _suggestionTests() {
  TagFormPage makePage() => TagFormPage(
    fields: const [titleField, artistField],
    suggestions: (key: 'artist', texts: const ['Mira Velde', 'Mirage']),
  );

  testWidgets('a chosen suggestion gives the same edit as its text typed', (
    tester,
  ) async {
    final typed = makePage();
    await _show(tester, typed);
    await tester.enterText(_artist, 'Mirage');
    await tester.pump();

    final chosen = makePage();
    await _show(tester, chosen);
    await tester.showKeyboard(_artist);
    await tester.pump();
    await typeIn(tester, _artist, 'mi');
    expect(chosen.edit.toPayload(), {'artist': 'mi'});
    await tester.pumpAndSettle();
    await tester.tap(targetNamed('Mirage'));
    await tester.pump();

    expect(shownIn(tester, _artist), 'Mirage');
    expect(chosen.edit.toPayload(), {'artist': 'Mirage'});
    expect(typed.edit.toPayload(), chosen.edit.toPayload());
  });

  testWidgets('the suggestions for one field do not open below another', (
    tester,
  ) async {
    await _show(tester, makePage());
    await tester.showKeyboard(_title);
    await tester.pump();
    await typeIn(tester, _title, 'mi');
    await tester.pumpAndSettle();
    expect(targetNamed('Mirage'), findsNothing);

    await tester.showKeyboard(_artist);
    await tester.pump();
    await typeIn(tester, _artist, 'mi');
    await tester.pumpAndSettle();
    expect(targetNamed('Mirage'), findsOne);
  });
}

void _rebuildTests() {
  testWidgets('a form that is built anew after each letter keeps the text and '
      'the caret in its middle', (tester) async {
    final page = TagFormPage(
      fields: const [titleField, artistField],
      stored: const {'title': 'Low Tide'},
    );
    await _show(tester, page);
    await _putCaret(tester, _title, 3);

    for (final (letter, text) in [
      (' ', 'Low  Tide'),
      ('E', 'Low E Tide'),
      ('b', 'Low Eb Tide'),
      ('b', 'Low Ebb Tide'),
    ]) {
      await typeIn(tester, _title, letter);
      page.rebuild();
      await tester.pump();
      expect(shownIn(tester, _title), text);
      expect(caretIn(tester, _title), text.length - 5);
      expect(page.edit.toPayload(), {'title': text});
    }
  });

  testWidgets('zeros typed before a number stay where they are, and so does '
      'the caret', (tester) async {
    final page = TagFormPage(
      fields: const [trackField],
      stored: const {'track_number': 2},
    );
    await _show(tester, page);
    await _putCaret(tester, _track, 0);

    for (final (digit, text, value) in [
      ('0', '02', 2),
      ('1', '012', 12),
      ('0', '0102', 102),
    ]) {
      await typeIn(tester, _track, digit);
      expect(shownIn(tester, _track), text);
      expect(caretIn(tester, _track), text.length - 1);
      expect(page.edit.toPayload(), {'track_number': value});
    }
  });

  testWidgets('the field typed in keeps its caret and the focus when the '
      'window gets wide and when the server lists one more', (tester) async {
    final page = TagFormPage(
      fields: const [titleField, artistField],
      stored: const {'artist': 'Mira Velde'},
      wide: const TagLayout([
        TagLine(['title', 'artist']),
      ]),
    );
    await _show(tester, page);
    await _putCaret(tester, _artist, 4);
    await typeIn(tester, _artist, 'n');

    tester.view.physicalSize = const Size(1280, 800);
    await tester.pump();
    expect(tester.getTopLeft(_artist).dy, tester.getTopLeft(_title).dy);
    await typeIn(tester, _artist, 'd');

    page.rebuild(() => page.fields = const [yearField, artistField]);
    await tester.pump();
    await typeIn(tester, _artist, 'a');

    expect(shownIn(tester, _artist), 'Miranda Velde');
    expect(caretIn(tester, _artist), 7);
    expect(page.edit.toPayload(), {'artist': 'Miranda Velde'});
  });
}

void _numberTests() {
  testWidgets('a year takes no fifth digit and no letter that is typed', (
    tester,
  ) async {
    final page = TagFormPage(fields: const [yearField]);
    await _show(tester, page);
    await tester.showKeyboard(_year);
    await tester.pump();

    for (final (key, year) in [
      ('1', 1),
      ('x', 1),
      ('9', 19),
      ('-', 19),
      ('8', 198),
      ('4', 1984),
      ('5', 1984),
    ]) {
      await typeIn(tester, _year, key);
      expect(shownIn(tester, _year), '$year', reason: 'after $key');
      expect(page.edit.toPayload(), {'year': year});
    }

    await _empty(tester, _year);
    await composeText(tester, '20261');
    expect(page.edit.toPayload(), {'year': 2026});
  });

  for (final (pasted, year) in [
    ('released 1984-03', 1984),
    ('19845', 1984),
    ('0987', 987),
  ]) {
    testWidgets('"$pasted" pasted as a year gives $year', (tester) async {
      FakeClipboard(tester, text: pasted);
      final page = TagFormPage(fields: const [yearField]);
      await _show(tester, page);

      await tester.longPress(_year);
      await tester.pumpAndSettle();
      await tester.tap(targetNamed('Paste'));
      await tester.pump();
      expect(page.edit.toPayload(), {'year': year});
    });
  }

  testWidgets('a number takes nine digits and no tenth, typed or pasted', (
    tester,
  ) async {
    final page = TagFormPage(fields: const [trackField, discField]);
    await _show(tester, page);
    for (final field in [_track, fieldLabelled('Disc')]) {
      await tester.showKeyboard(field);
      await tester.pump();
      await typeIn(tester, field, '12345678');
      await typeIn(tester, field, '9');
      await typeIn(tester, field, '7');
      expect(shownIn(tester, field), '123456789');
    }
    expect(page.edit.toPayload(), {
      'track_number': 123456789,
      'disc_number': 123456789,
    });

    await _empty(tester, _track);
    await tester.enterText(_track, '9876543210');
    await tester.pump();
    expect(shownIn(tester, _track), '987654321');
  });
}

void _pasteTests() {
  // Each paste goes in the place of what is selected, from the first index to
  // the second.
  for (final (field, label, stored, from, to, pasted, shown) in [
    (trackField, 'Track', 7, 0, 1, '2/11', '2'),
    (discField, 'Disc', 1, 0, 1, 'Disc 3 of 12', '3'),
    (trackField, 'Track', 15, 1, 1, '2/11', '125'),
    (yearField, 'Year', 2001, 0, 4, '8 March 2019', '2019'),
    (yearField, 'Year', 1984, 0, 4, '03/08/2019', '2019'),
    (yearField, 'Year', 1984, 0, 4, '20190308', '2019'),
    (yearField, 'Year', 19, 2, 2, ', 8 May 84', '198'),
  ]) {
    testWidgets('"$pasted" pasted into $stored from $from to $to shows $shown, '
        'and a paste without a digit changes nothing', (tester) async {
      final page = TagFormPage(fields: [field], stored: {field.key: stored});
      await _show(tester, page);
      final target = fieldLabelled(label);

      await _putCaret(tester, target, from, end: to);
      await typeIn(tester, target, pasted);
      expect(shownIn(tester, target), shown);
      expect(page.edit.toPayload(), {field.key: int.parse(shown)});

      await _putCaret(tester, target, 0, end: 1);
      await typeIn(tester, target, '-/ x');
      expect(shownIn(tester, target), shown);
      expect(selectionIn(tester, target).end, 1);
    });
  }
}

void _textLengthTests() {
  testWidgets('a text takes 1,000 characters as the server counts them; of a '
      'paste that is too long its end is left out', (tester) async {
    final page = TagFormPage(fields: const [titleField]);
    await _show(tester, page);
    // Two UTF-16 units and one character to the server.
    const clef = '\u{1D11E}';
    await tester.enterText(_title, clef * 1001);
    await tester.pump();
    expect(page.edit.toPayload(), {'title': clef * 1000});

    // One letter to a person and two characters to the server.
    const accented = 'e\u0301';
    await tester.enterText(_title, accented * 501);
    await tester.pump();
    expect(page.edit.toPayload(), {'title': accented * 500});

    await tester.enterText(_title, 'a' * 998);
    await _putCaret(tester, _title, 0);
    await typeIn(tester, _title, 'bcd');
    expect(page.edit.toPayload(), {'title': 'bc${'a' * 998}'});
    expect(caretIn(tester, _title), 2);

    await typeIn(tester, _title, 'z');
    expect(page.edit.toPayload(), {'title': 'bc${'a' * 998}'});
  });
}

void _numberKeyboardTests() {
  testWidgets('the keyboard of a year and of a number has a Done key on an '
      'iPhone, and the key closes it', (tester) async {
    await _show(tester, TagFormPage(fields: const [yearField, trackField]));
    for (final field in [_year, _track]) {
      await tester.showKeyboard(field);
      await tester.pump();
      final keyboard = tester.testTextInput;
      expect(keyboard.isVisible, isTrue);
      expect(keyboard.setClientArgs!['inputType'], {
        'name': 'TextInputType.number',
        // Without it an iPhone shows digits and no other key.
        'signed': true,
        'decimal': false,
      });

      await keyboard.receiveAction(TextInputAction.done);
      await tester.pump();
      expect(keyboard.isVisible, isFalse);
    }
  });
}

void _hintTests() {
  testWidgets('a hint stands in an untouched field without a value, and not '
      'in one that was cleared', (tester) async {
    const several = 'Tracks have multiple artists: Ada, Mira Velde';
    final page = TagFormPage(
      fields: const [titleField, artistField],
      hints: const {'artist': several},
    );
    await _show(tester, page);
    final hint = find.descendant(of: _artist, matching: find.text(several));
    expect(find.text(several), findsOne);
    expect(hint, findsOne);
    expect(page.edit.toPayload(), isEmpty);

    await tester.enterText(_artist, 'Ada');
    await tester.pump();
    expect(hint, findsNothing);

    await _empty(tester, _artist);
    expect(page.edit.toPayload(), {'artist': null});
    expect(hint, findsNothing);

    page.rebuild(() => page.edit = _untouched);
    await tester.pump();
    expect(hint, findsOne);
  });
}

/// The inks of the text and of the frame of [field].
(Color?, OsmlColor) _inksOf(WidgetTester tester, Finder field) {
  T partOf<T extends Widget>() =>
      tester.widget<T>(find.descendant(of: field, matching: find.byType(T)));
  return (partOf<EditableText>().style.color, partOf<Box>().color);
}

void _readOnlyTests() {
  testWidgets('a form that is read-only looks as one that is not, and is '
      'spoken as read-only', (tester) async {
    final page = TagFormPage(
      fields: const [titleField, _fixedArtistField],
      stored: const {'title': 'Low Tide', 'artist': 'Ada'},
    );
    await _show(tester, page);
    final ink = OsmlTokens.dark.color(.text);
    expect(_inksOf(tester, _title), (ink, OsmlColor.borderStrong));
    expect(_inksOf(tester, _artist), (
      OsmlTokens.dark.color(.textMuted),
      OsmlColor.border,
    ));

    page.rebuild(() => page.isReadOnly = true);
    await tester.pump();
    for (final (name, field) in [('Title', _title), ('Artist', _artist)]) {
      expect(_inksOf(tester, field), (ink, OsmlColor.borderStrong));
      expect(
        spokenNode(name),
        isSemantics(isTextField: true, isReadOnly: true, hasTapAction: false),
      );
    }
  });

  testWidgets('a press on a field that cannot be edited opens no keyboard, in '
      'a form that is read-only and in one the server lists as fixed', (
    tester,
  ) async {
    final page = TagFormPage(
      fields: const [titleField, _fixedArtistField],
      stored: const {'title': 'Low Tide', 'artist': 'Ada'},
      isReadOnly: true,
    );
    await _show(tester, page);
    for (final field in [_title, _artist]) {
      await tester.tap(field);
      await tester.pump();
      expect(tester.testTextInput.isVisible, isFalse);
    }

    page.rebuild(() => page.isReadOnly = false);
    await tester.pump();
    await tester.tap(_artist);
    await tester.pump();
    expect(tester.testTextInput.isVisible, isFalse);
    await tester.tap(_title);
    await tester.pump();
    expect(tester.testTextInput.isVisible, isTrue);
    expect(shownIn(tester, _artist), 'Ada');
  });
}

void _longTagTests() {
  const long =
      'Symphony No. 9 in D minor, Op. 125 "Choral": IV. Presto, Allegro assai, '
      'Allegro assai vivace, Alla marcia';

  testWidgets('a long tag that can only be read is on the screen to its last '
      'letter, and a short one takes the room it has in an edit', (
    tester,
  ) async {
    expect(long.length, greaterThan(100));
    final page = TagFormPage(
      fields: const [titleField, _fixedArtistField, albumField],
      stored: const {'title': long, 'artist': long, 'album': 'Ebb'},
    );
    await _show(tester, page);
    final album = fieldLabelled('Album');
    final height = tester.getSize(album).height;
    expect(tester.getSize(_title).height, height);

    void expectReadable(Finder field) {
      final place = tester.getRect(field);
      for (final index in [0, long.length ~/ 2, long.length - 1]) {
        final letter = letterIn(tester, field, index);
        expect(place.contains(letter.topLeft), isTrue, reason: '$index');
        expect(place.contains(letter.bottomRight), isTrue, reason: '$index');
      }
    }

    // The server lets nobody edit it.
    expectReadable(_artist);

    page.rebuild(() => page.isReadOnly = true);
    await tester.pump();
    expectReadable(_title);
    expectReadable(_artist);
    expect(tester.getSize(album).height, moreOrLessEquals(height, epsilon: .1));
  });
}

void _levelTests() {
  testWidgets('the frames of a line are level beside a long value that can '
      'only be read, and beside a label of two lines', (tester) async {
    final date = fieldLabelled('Release date');
    Rect frameOf(Finder field) =>
        tester.getRect(find.descendant(of: field, matching: find.byType(Box)));
    void expectLevel(Finder short, Finder long) =>
        expect(frameOf(short).top, closeTo(frameOf(long).top, 0.1));

    final page = TagFormPage(
      fields: const [yearField, dateField],
      stored: const {'year': 2019, 'date': '2019-03-08T07:00:00Z'},
      compact: const TagLayout([
        TagLine(['year', 'date']),
      ]),
      isReadOnly: true,
    );
    await _show(tester, page);
    expect(frameOf(date).height, greaterThan(frameOf(_year).height + 10));
    expectLevel(_year, date);

    // One that the server lists as fixed, beside one that is edited.
    page.rebuild(() {
      page
        ..isReadOnly = false
        ..fields = const [
          yearField,
          FieldDescriptor(
            key: 'date',
            label: 'Release date',
            valueType: 'text',
            editable: false,
          ),
        ];
    });
    await tester.pump();
    expect(frameOf(date).height, greaterThan(frameOf(_year).height + 10));
    expectLevel(_year, date);

    const label = 'Release date of the first edition';
    page.rebuild(() {
      page.fields = const [
        yearField,
        FieldDescriptor(key: 'date', label: label, valueType: 'text'),
      ];
    });
    await tester.pump();
    final labelled = fieldLabelled(label);
    expect(
      tester.getSize(labelled).height,
      greaterThan(tester.getSize(_year).height + 10),
    );
    expectLevel(_year, labelled);
  });
}

/// How long typing pauses before it can be undone by itself.
const _undoPause = Duration(milliseconds: 600);

void _undoTests() {
  Future<void> undo(WidgetTester tester) async {
    await tester.pump(_undoPause);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyZ);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();
  }

  testWidgets('undo takes back what was typed for one file, and changes '
      'nothing once another file is shown, also where both have the same tag', (
    tester,
  ) async {
    final page = TagFormPage(
      fields: const [titleField, artistField],
      stored: const {'title': 'Low Tide', 'artist': 'Ada'},
    );
    await _show(tester, page);
    for (final (field, letters) in [(_title, 's'), (_artist, 'm')]) {
      await tester.showKeyboard(field);
      await tester.pump(_undoPause);
      await typeIn(tester, field, letters);
      await undo(tester);
    }
    expect(shownIn(tester, _title), 'Low Tide');
    expect(shownIn(tester, _artist), 'Ada');

    await typeIn(tester, _artist, 'm');
    await tester.pump(_undoPause);
    page.rebuild(() {
      page
        ..subject = 't2'
        ..stored = const {'title': 'Ebb', 'artist': 'Adam'}
        ..edit = _untouched;
    });
    await tester.pump();
    for (final (field, text) in [(_title, 'Ebb'), (_artist, 'Adam')]) {
      await tester.showKeyboard(field);
      await undo(tester);
      expect(shownIn(tester, field), text);
    }
    expect(page.edit.toPayload(), isEmpty);
  });
}

void _mixedTests() {
  testWidgets(
    'a field whose tracks differ shows that until something is typed, '
    'and reports the typed value',
    (tester) async {
      const text = 'Tracks have multiple genres: Ambient, Folk';
      const line = "Keeps each track's own genre unless you type one here.";
      final page = TagFormPage(
        fields: const [genreField],
        mixed: const {'genre': text},
        helpers: const {'genre': line},
      );
      await _show(tester, page);
      expect(find.text(text), findsOneWidget);
      expect(find.text(line), findsOneWidget);

      final genre = fieldLabelled('Genre');
      await tester.enterText(genre, 'Jazz');
      page.rebuild();
      await tester.pump();
      expect(page.edit.toPayload(), {'genre': 'Jazz'});
      expect(find.text(text), findsNothing);
      expect(find.text(line), findsOneWidget);

      await tester.enterText(genre, '');
      page.rebuild();
      await tester.pump();
      expect(page.edit.toPayload(), {'genre': null});

      expect(tester.widget<TextField>(genre).hintIsContent, isFalse);
    },
  );

  testWidgets('the frames of a line are level beside a field with a line below '
      'it', (tester) async {
    final page = TagFormPage(
      fields: const [yearField, dateField],
      compact: const TagLayout([
        TagLine(['year', 'date']),
      ]),
      helpers: const {'year': 'Kept.'},
    );
    await _show(tester, page);
    Rect frameOf(String label) => tester.getRect(
      find.descendant(of: fieldLabelled(label), matching: find.byType(Box)),
    );
    expect(frameOf('Year').top, closeTo(frameOf('Release date').top, 0.1));
  });
}
