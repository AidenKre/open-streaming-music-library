import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/text_scale_cap.dart';
import 'package:frontend/ui/design/tokens.dart';

import '../../helpers/render_capture.dart';

/// Every token by name: the colours, the type steps and the spacing steps.
class _TokenSheet extends StatelessWidget {
  const _TokenSheet();

  @override
  Widget build(BuildContext context) {
    final OsmlTokens(:colors, :space, :type) = context.osml;
    final text = type.body.copyWith(color: colors.text);

    return ColoredBox(
      color: colors.background,
      child: SingleChildScrollView(
        padding: EdgeInsets.all(space.lg),
        child: OsmlTextScaleCap(
          child: DefaultTextStyle.merge(
            style: text,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                ..._colourRows(colors, space),
                SizedBox(height: space.lg),
                ..._typeRows(type),
                SizedBox(height: space.lg),
                ..._spacingRows(colors, space),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

List<Widget> _colourRows(OsmlColors c, OsmlSpacing space) => [
  for (final (name, colour) in [
    ('background', c.background),
    ('panel', c.panel),
    ('panelAlt', c.panelAlt),
    ('selection', c.selection),
    ('border', c.border),
    ('borderStrong', c.borderStrong),
    ('text', c.text),
    ('textMuted', c.textMuted),
    ('textInverse', c.textInverse),
    ('accent', c.accent),
    ('accent2', c.accent2),
    ('accentPlate', c.accentPlate),
    ('accent2Plate', c.accent2Plate),
    ('tap', c.tap),
    ('error', c.error),
    ('success', c.success),
    ('warning', c.warning),
  ])
    Padding(
      padding: EdgeInsets.only(bottom: space.xs),
      child: Row(
        children: [
          DecoratedBox(
            decoration: BoxDecoration(
              color: colour,
              border: Border.all(color: c.borderStrong),
            ),
            child: SizedBox.square(dimension: space.xl),
          ),
          SizedBox(width: space.md),
          Text(name),
        ],
      ),
    ),
];

List<Widget> _typeRows(OsmlType t) => [
  Text('label 0123', style: t.label),
  Text('detail 0123', style: t.detail),
  Text('body 0123', style: t.body),
  Text('title 0123', style: t.title),
  Text('heading 0123', style: t.heading),
  Text('display 0123', style: t.display),
];

List<Widget> _spacingRows(OsmlColors c, OsmlSpacing s) => [
  for (final (name, step) in [
    ('xxs', s.xxs),
    ('xs', s.xs),
    ('sm', s.sm),
    ('md', s.md),
    ('lg', s.lg),
    ('xl', s.xl),
    ('xxl', s.xxl),
  ])
    Row(
      children: [
        ColoredBox(
          color: c.accent,
          child: SizedBox(width: step, height: s.sm),
        ),
        SizedBox(width: s.md),
        Text(name),
      ],
    ),
];

void main() {
  testWidgets('the dark token sheet lays out at every width and text scale', (
    tester,
  ) async {
    final seen = <(double, double)>{};

    await captureRenders(
      tester,
      page: 'tokens',
      state: 'dark',
      widths: const [390, 430, 1280],
      textScales: const [1, 1.3, 2],
      height: 1100,
      builder: (context) {
        final width = MediaQuery.sizeOf(context).width;
        return OsmlTheme(
          tokens: OsmlTokens.dark,
          child: OsmlTextScaleCap(
            child: Builder(
              builder: (context) {
                final size = MediaQuery.textScalerOf(context).scale(10);
                seen.add((width, size.roundToDouble()));
                return const _TokenSheet();
              },
            ),
          ),
        );
      },
    );

    expect(tester.takeException(), isNull);
    expect(seen, {
      for (final width in [390.0, 430.0, 1280.0])
        for (final size in [10.0, 13.0]) (width, size),
    });
  });
}
