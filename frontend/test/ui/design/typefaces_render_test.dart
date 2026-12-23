import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/tokens.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/render_capture.dart';

/// [child] on the ground of the dark theme.
Widget _onDark(Widget Function(OsmlTokens osml) child) => OsmlTheme(
  tokens: OsmlTokens.dark,
  child: Builder(
    builder: (context) => ColoredBox(
      color: context.osml.color(.background),
      child: child(context.osml),
    ),
  ),
);

void main() {
  setUpAll(loadAppFonts);

  _weightTests();
}

void _weightTests() {
  testWidgets('bold letters beside regular ones of the same size are as wide '
      'as they are', (tester) async {
    await captureRenders(
      tester,
      page: 'typefaces',
      state: 'weights',
      widths: const [390],
      builder: (context) => _onDark((osml) {
        final ink = osml.color(.text);
        final regular = osml.type(.body).copyWith(color: ink, fontSize: 24);
        final bold = osml.type(.title).copyWith(color: ink, fontSize: 24);
        return Row(
          mainAxisAlignment: MainAxisAlignment.spaceEvenly,
          children: [
            Text('Regular √', style: regular),
            Text('Bold √ 12', style: bold),
          ],
        );
      }),
    );

    expect(tester.takeException(), isNull);
    expect(tester.getSize(find.text('Regular √')).width, closeTo(136.5, 0.1));
    expect(tester.getSize(find.text('Bold √ 12')).width, closeTo(136.5, 0.1));
  });
}
