import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/tokens.dart';

const _panel = Color(0xFF123456);

final _other = OsmlTokens(color: (_) => _panel);

void main() {
  _readTests();
  _rebuildTests();
}

void _readTests() {
  testWidgets('context.osml is the tokens of the nearest OsmlTheme', (
    tester,
  ) async {
    const outer = OsmlTokens.dark;
    final inner = _other;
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
    final seen = <Color>[];
    final reader = Builder(
      builder: (context) {
        seen.add(context.osml.color(.panel));
        return const SizedBox();
      },
    );
    Future<void> pump(OsmlTokens tokens) =>
        tester.pumpWidget(OsmlTheme(tokens: tokens, child: reader));
    final darkPanel = OsmlTokens.dark.color(.panel);

    await pump(OsmlTokens.dark);
    await pump(OsmlTokens.dark);
    expect(seen, [darkPanel]);

    await pump(_other);
    expect(seen, [darkPanel, _panel]);
  });
}
