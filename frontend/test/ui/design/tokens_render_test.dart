import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/text_scale_cap.dart';
import 'package:frontend/ui/design/tokens.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/osml_themes.dart';
import '../../helpers/render_capture.dart';

/// The parts of the token sheet, each as high as one screen.
final _parts = <String, List<Widget> Function(OsmlTokens osml)>{
  'colours': _colourRows,
  'spacing': _spacingRows,
  'type': (osml) => _typeRows(osml, OsmlType.values.take(_firstLarge)),
  'large_type': (osml) =>
      _typeRows(osml, OsmlType.values.sublist(_firstLarge, _firstLargest)),
  'largest_type': (osml) =>
      _typeRows(osml, OsmlType.values.skip(_firstLargest)),
};

/// The tokens of one part of the sheet, by name.
class _TokenSheet extends StatelessWidget {
  const _TokenSheet(this.rows);

  final List<Widget> Function(OsmlTokens osml) rows;

  @override
  Widget build(BuildContext context) {
    final osml = context.osml;

    return ColoredBox(
      color: osml.color(.background),
      child: SingleChildScrollView(
        padding: EdgeInsets.all(osml.space(.lg)),
        child: OsmlTextScaleCap(
          child: DefaultTextStyle.merge(
            style: osml.type(.body).copyWith(color: osml.color(.text)),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: rows(osml),
            ),
          ),
        ),
      ),
    );
  }
}

List<Widget> _colourRows(OsmlTokens osml) => [
  for (final token in OsmlColor.values)
    Padding(
      padding: EdgeInsets.only(bottom: osml.space(.xs)),
      child: Row(
        children: [
          DecoratedBox(
            decoration: BoxDecoration(
              color: osml.color(token),
              border: Border.all(color: osml.color(.borderStrong)),
            ),
            child: SizedBox.square(dimension: osml.space(.xl)),
          ),
          SizedBox(width: osml.space(.md)),
          Text(token.name),
        ],
      ),
    ),
];

/// The steps from here on fill a screen of their own, and those from
/// [_firstLargest] on another.
final _firstLarge = OsmlType.displaySignIn.index;
final _firstLargest = OsmlType.displayLarge.index;

List<Widget> _typeRows(OsmlTokens osml, Iterable<OsmlType> steps) => [
  for (final step in steps) Text('${step.name} 0123', style: osml.type(step)),
];

List<Widget> _spacingRows(OsmlTokens osml) => [
  for (final step in OsmlSpace.values)
    Row(
      children: [
        ColoredBox(
          color: osml.color(.firstInk),
          child: SizedBox(width: osml.space(step), height: osml.space(.sm)),
        ),
        SizedBox(width: osml.space(.md)),
        Text(step.name),
      ],
    ),
];

/// Draws [rows] as a sheet in [tokens] on [screen], at every text scale, and
/// expects all of it on the screen.
Future<void> _drawSheet(
  WidgetTester tester, {
  required OsmlTokens tokens,
  required String page,
  required String part,
  required Size screen,
  required List<Widget> Function(OsmlTokens osml) rows,
}) => captureRenders(
  tester,
  page: page,
  state: part,
  widths: [screen.width],
  textScales: const [1, 1.3, 2],
  height: screen.height,
  builder: (context) => OsmlTheme(tokens: tokens, child: _TokenSheet(rows)),
  beforeCapture: (tester) async {
    final sheet = tester.state<ScrollableState>(find.byType(Scrollable));
    // A row that is wider than the sheet reports itself as it is drawn.
    expect(
      tester.takeException(),
      isNull,
      reason: '$part at ${screen.width} is wider than the screen',
    );
    expect(
      sheet.position.maxScrollExtent,
      0,
      reason: '$part at ${screen.width} is higher than the screen',
    );
  },
);

void main() {
  setUpAll(loadAppFonts);

  _sheetTests();
}

void _sheetTests() {
  for (final MapEntry(key: theme, value: tokens) in osmlThemes.entries) {
    testWidgets('the $theme token sheet fits every screen at every text '
        'scale', (tester) async {
      const screens = [Size(390, 844), Size(430, 932), Size(1280, 800)];

      for (final MapEntry(key: part, value: rows) in _parts.entries) {
        for (final screen in screens) {
          await _drawSheet(
            tester,
            tokens: tokens,
            page: 'tokens_$theme',
            part: part,
            screen: screen,
            rows: rows,
          );
        }
      }
    });
  }
}
