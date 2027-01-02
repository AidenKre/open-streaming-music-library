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
/// returns the widths and text sizes it was laid out at.
Future<Set<(double, double)>> _drawSheet(
  WidgetTester tester, {
  required OsmlTokens tokens,
  required String page,
  required String part,
  required Size screen,
  required List<Widget> Function(OsmlTokens osml) rows,
}) async {
  final seen = <(double, double)>{};
  await captureRenders(
    tester,
    page: page,
    state: part,
    widths: [screen.width],
    textScales: const [1, 1.3, 2],
    height: screen.height,
    builder: (context) => OsmlTheme(
      tokens: tokens,
      child: OsmlTextScaleCap(
        child: Builder(
          builder: (context) {
            final width = MediaQuery.sizeOf(context).width;
            final size = MediaQuery.textScalerOf(context).scale(10);
            seen.add((width, size.roundToDouble()));
            return _TokenSheet(rows);
          },
        ),
      ),
    ),
    beforeCapture: (tester) async {
      final sheet = tester.state<ScrollableState>(find.byType(Scrollable));
      expect(
        sheet.position.maxScrollExtent,
        0,
        reason: '$part at ${screen.width} is higher than the screen',
      );
    },
  );
  return seen;
}

void main() {
  setUpAll(loadAppFonts);

  _sheetTests();
}

void _sheetTests() {
  for (final MapEntry(key: theme, value: tokens) in osmlThemes.entries) {
    testWidgets('the $theme token sheet lays out at every width and text '
        'scale', (tester) async {
      const screens = [Size(390, 844), Size(430, 932), Size(1280, 800)];
      final seen = <(double, double)>{};

      for (final MapEntry(key: part, value: rows) in _parts.entries) {
        for (final screen in screens) {
          seen.addAll(
            await _drawSheet(
              tester,
              tokens: tokens,
              page: 'tokens_$theme',
              part: part,
              screen: screen,
              rows: rows,
            ),
          );
        }
      }

      expect(tester.takeException(), isNull);
      expect(seen, {
        for (final screen in screens)
          for (final size in [10.0, 13.0]) (screen.width, size),
      });
    });
  }
}
