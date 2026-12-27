import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/layout.dart';
import 'package:frontend/ui/design/text_field.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/fake_clipboard.dart';
import '../../helpers/osml_app.dart';
import '../../helpers/osml_themes.dart';
import '../../helpers/pressables.dart';
import '../../helpers/render_capture.dart';
import '../../helpers/text_fields.dart';
import 'choosing.dart' show targetNamed;

const _artists = [
  'Mira Velde',
  'Miranda Okafor and the Harbour Hall Players',
  'Mirage',
  'Mirko Lindholm',
];

final _title = named('Title');
final _artist = named('Artist');

/// A form [top] pixels from the top of the window, as in the info of a track.
class _Form extends StatelessWidget {
  const _Form({required this.top});

  final double top;

  @override
  Widget build(BuildContext context) => OsmlLayoutBuilder(
    builder: (_, _) => SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(16, top, 16, 0),
      child: Column(
        crossAxisAlignment: .stretch,
        spacing: 14,
        children: [
          _field('Title', 'Night Drive'),
          _field('Artist', '', suggestions: _artists),
          _field('Album', 'Salt and Signal'),
          _field('Genre', 'Electronic'),
        ],
      ),
    ),
  );

  Widget _field(
    String label,
    String text, {
    List<String> suggestions = const [],
  }) => KeptField(
    key: ValueKey(label),
    text: text,
    field: (text, onChanged) => TextField(
      label: label,
      text: text,
      onChanged: onChanged,
      suggestions: suggestions,
    ),
  );
}

Future<void> _selectWord(WidgetTester tester) async {
  await tester.longPressAt(letterIn(tester, _title, 7).center);
  await tester.pumpAndSettle();
  expect(selectionIn(tester, _title).textInside('Night Drive'), 'Drive');
  expect(targetNamed('Copy'), findsOne);
}

/// Opens the list and marks the second suggestion.
Future<void> _suggest(WidgetTester tester) async {
  await tester.showKeyboard(_artist);
  await tester.pump();
  await typeIn(tester, _artist, 'mir');
  await pressKey(tester, LogicalKeyboardKey.arrowDown);
  await pressKey(tester, LogicalKeyboardKey.arrowDown);
  await tester.pumpAndSettle();
  for (final artist in _artists) {
    expect(targetNamed(artist), findsOne);
  }
}

void main() {
  setUpAll(loadAppFonts);

  _renderTests();
}

void _renderTests() {
  for (final MapEntry(key: theme, value: tokens) in osmlThemes.entries) {
    for (final (state, top, open) in [
      ('selection', 150.0, _selectWord),
      ('selection_at_top', 0.0, _selectWord),
      ('suggestions', 150.0, _suggest),
      ('suggestions_above', 640.0, _suggest),
    ]) {
      testWidgets('the state $state of a field is drawn at both text sizes in '
          'the $theme theme', (tester) async {
        FakeClipboard(tester, text: 'Soft Moon');
        await captureRenders(
          tester,
          page: 'text_field_editing',
          state: '${theme}_$state',
          widths: [phoneWindow.width],
          height: phoneWindow.height,
          textScales: const [1, 1.3],
          builder: (_) => osmlApp(tokens, _Form(top: top)),
          beforeCapture: (tester) async {
            await tester.pump();
            await open(tester);
            expect(tester.takeException(), isNull);
          },
        );
      });
    }
  }
}
