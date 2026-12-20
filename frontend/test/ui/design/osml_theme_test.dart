import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/tokens.dart';

OsmlTokens _wider() => OsmlTokens(
  colors: OsmlTokens.dark.colors,
  space: const OsmlSpacing(
    xxs: 3,
    xs: 6,
    sm: 10,
    md: 16,
    lg: 22,
    xl: 30,
    xxl: 44,
  ),
  type: OsmlTokens.dark.type,
);

void main() {
  _readTests();
  _rebuildTests();
}

void _readTests() {
  testWidgets('context.osml is the tokens of the nearest OsmlTheme', (
    tester,
  ) async {
    final outer = OsmlTokens.dark;
    final inner = _wider();
    late OsmlTokens outerSeen;
    late OsmlTokens innerSeen;
    late OsmlTokens ofSeen;

    await tester.pumpWidget(
      OsmlTheme(
        tokens: outer,
        child: Builder(
          builder: (context) {
            outerSeen = context.osml;
            return OsmlTheme(
              tokens: inner,
              child: Builder(
                builder: (context) {
                  innerSeen = context.osml;
                  ofSeen = OsmlTheme.of(context);
                  return const SizedBox();
                },
              ),
            );
          },
        ),
      ),
    );

    expect(outerSeen, same(outer));
    expect(innerSeen, same(inner));
    expect(ofSeen, same(inner));
  });

  testWidgets('reading context.osml with no OsmlTheme above is a '
      'FlutterError', (tester) async {
    await tester.pumpWidget(
      Builder(
        builder: (context) {
          context.osml;
          return const SizedBox();
        },
      ),
    );

    expect(tester.takeException(), isFlutterError);
  });
}

void _rebuildTests() {
  testWidgets('a reader rebuilds when the tokens change and not otherwise', (
    tester,
  ) async {
    final seen = <double>[];
    final reader = Builder(
      builder: (context) {
        seen.add(context.osml.space.md);
        return const SizedBox();
      },
    );
    Future<void> pump(OsmlTokens tokens) =>
        tester.pumpWidget(OsmlTheme(tokens: tokens, child: reader));
    final dark = OsmlTokens.dark;

    await pump(dark);
    await pump(dark);
    expect(seen, [12]);

    await pump(_wider());
    expect(seen, [12, 16]);
  });
}
