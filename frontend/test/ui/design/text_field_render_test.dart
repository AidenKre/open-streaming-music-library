import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/text_field.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/osml_app.dart';
import '../../helpers/osml_themes.dart';
import '../../helpers/render_capture.dart';
import '../../helpers/text_fields.dart';
import 'approved_fields.dart';

void _ignore(String _) {}

/// One of each state of a field in a form.
const _states = [
  TextField(label: 'Empty', hint: 'Nothing yet', text: '', onChanged: _ignore),
  TextField(label: 'Filled', text: 'Night Drive', onChanged: _ignore),
  TextField(
    label: 'Focused',
    text: 'mira',
    onChanged: _ignore,
    autofocus: true,
  ),
  TextField(
    label: 'With a helper',
    text: 'sunday-ride',
    onChanged: _ignore,
    helper: 'At least 8 characters.',
  ),
  TextField(
    label: 'In error',
    text: 'music.example',
    onChanged: _ignore,
    error: 'No server answers at this address. Check it and try again.',
  ),
  TextField(
    label: 'Disabled',
    text: 'Night Drive',
    onChanged: _ignore,
    enabled: false,
  ),
  TextField(
    label: 'Obscured',
    text: 'sunday-ride',
    onChanged: _ignore,
    isObscured: true,
  ),
  TextField(
    label: 'Several lines',
    text: 'Recorded in one night in the old harbour hall.\nMixed in 2019.',
    onChanged: _ignore,
    isMultiLine: true,
  ),
];

/// The field the caret of [_searches] is in.
const _caretInside = ValueKey('caret inside');

/// Search fields, empty and typed in, with and without a note.
const _searches = [
  TextField(
    hint: 'Search tracks',
    text: '',
    onChanged: _ignore,
    sign: .search,
    hasClearButton: true,
  ),
  TextField(
    hint: 'Search tracks',
    text: '',
    onChanged: _ignore,
    sign: .search,
    note: '56 tracks',
    hasClearButton: true,
  ),
  TextField(
    hint: 'Search tracks',
    text: 'mira',
    onChanged: _ignore,
    sign: .search,
    hasClearButton: true,
  ),
  TextField(
    hint: 'Search tracks',
    text: 'mira',
    onChanged: _ignore,
    sign: .search,
    note: '56 tracks',
    hasClearButton: true,
  ),
  TextField(
    hint: 'Search tracks',
    text: 'the philharmonic orchestra of the north',
    onChanged: _ignore,
    sign: .search,
    note: '1 track',
    hasClearButton: true,
  ),
  TextField(
    key: _caretInside,
    hint: 'Search music',
    text: 'mira',
    onChanged: _ignore,
    size: .large,
    autofocus: true,
    sign: .search,
    hasClearButton: true,
  ),
  TextField(
    hint: 'Search music',
    text: '',
    onChanged: _ignore,
    size: .large,
    sign: .search,
    hasClearButton: true,
  ),
];

void main() {
  setUpAll(loadAppFonts);

  _approvedPageTests();
  _sheetTests();
}

void _approvedPageTests() {
  for (final page in fieldPages) {
    for (final theme in page.themes) {
      testWidgets('the fields of the ${page.name} page at ${page.screen.width} '
          'stand where the approved ones do in the $theme theme', (
        tester,
      ) async {
        for (final time in page.times.entries) {
          await _drawPage(tester, page, theme: theme, time: time);
        }
      });
    }
  }
}

Future<void> _drawPage(
  WidgetTester tester,
  FieldPage page, {
  required String theme,
  required MapEntry<String, Duration> time,
}) => captureRenders(
  tester,
  page: 'text_field_${page.name}',
  state: '${theme}_${time.key}',
  widths: [page.screen.width],
  height: page.screen.height,
  builder: (context) => osmlApp(osmlThemes[theme]!, ApprovedFields(page)),
  beforeCapture: (tester) async {
    await tester.pump();
    await tester.pump(time.value);
    expect(tester.takeException(), isNull);
    _expectApprovedPlaces(tester, page);
  },
);

/// How far a part may be from its approved place, in pixels.
const _tolerance = 2.0;

Rect _rectOf(Map<String, Object> place) {
  final [left, top, width, height] = place['rect']! as List<double>;
  return Rect.fromLTWH(left, top, width, height);
}

void _expectApprovedPlaces(WidgetTester tester, FieldPage page) {
  final places = placesOn(tester.element(find.byType(WidgetsApp)));
  Rect placeOf(String kind, String key, String name, {Rect? within}) {
    final place = (places[kind]! as List<Object>)
        .cast<Map<String, Object>>()
        .firstWhere(
          (place) =>
              place[key] == name &&
              (within?.contains(_rectOf(place).topLeft) ?? true),
          orElse: () => fail('$name is not among the $kind: $places'),
        );
    return _rectOf(place);
  }

  for (final field in page.fields) {
    final name = field.label ?? field.hint!;
    expect(
      placeOf('targets', 'name', 'field $name'),
      rectMoreOrLessEquals(field.frame, epsilon: _tolerance),
      reason: name,
    );

    final shown = field.isObscured ? '*' * field.text.length : field.text;
    final letters = placeOf(
      'texts',
      'text',
      shown.isEmpty ? name : shown,
      // Two fields can hold the same words.
      within: field.frame,
    );
    expect(
      letters.centerLeft,
      offsetMoreOrLessEquals(
        field.frame.centerLeft + Offset(field.indent, 0),
        epsilon: _tolerance,
      ),
      reason: name,
    );
  }
}

/// [fields] below each other, as a form has them.
class _Sheet extends StatelessWidget {
  const _Sheet(this.fields);

  final List<TextField> fields;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.all(16),
    child: Column(crossAxisAlignment: .stretch, spacing: 8, children: fields),
  );
}

void _sheetTests() {
  for (final MapEntry(key: theme, value: tokens) in osmlThemes.entries) {
    testWidgets('a field in each state is drawn at both text sizes in the '
        '$theme theme', (tester) async {
      await captureRenders(
        tester,
        page: 'text_field_states',
        state: theme,
        widths: const [390],
        textScales: const [1, 1.3],
        builder: (context) => osmlApp(tokens, const _Sheet(_states)),
        beforeCapture: (tester) async {
          await tester.pump();
          expect(tester.takeException(), isNull);
        },
      );
    });

    testWidgets('search fields with and without a note, and a caret before a '
        'letter, are drawn at both text sizes in the $theme theme', (
      tester,
    ) async {
      await captureRenders(
        tester,
        page: 'text_field_searches',
        state: theme,
        widths: const [390],
        textScales: const [1, 1.3],
        builder: (context) => osmlApp(tokens, const _Sheet(_searches)),
        beforeCapture: (tester) async {
          await tester.pump();
          for (var i = 0; i < 2; i++) {
            await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
          }
          await tester.pump();
          expect(tester.takeException(), isNull);
          expect(caretIn(tester, find.byKey(_caretInside)), 2);
        },
      );
    });
  }
}
