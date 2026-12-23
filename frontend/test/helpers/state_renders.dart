import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/tokens.dart';

import 'render_capture.dart';

/// [child] on the ground of [tokens].
Widget onGround(OsmlTokens tokens, Widget child) => OsmlTheme(
  tokens: tokens,
  child: ColoredBox(color: tokens.color(.background), child: child),
);

/// [child] on the ground of [tokens], in an app that moves the focus by key.
Widget appOnGround(OsmlTokens tokens, Widget child) => WidgetsApp(
  color: tokens.color(.background),
  debugShowCheckedModeBanner: false,
  pageRouteBuilder: <T>(settings, builder) => PageRouteBuilder<T>(
    settings: settings,
    pageBuilder: (context, _, _) => builder(context),
  ),
  home: onGround(tokens, child),
);

/// Brings what is on the screen into a state. What it returns ends the state,
/// such as by lifting a finger.
typedef EnterState = Future<AsyncCallback> Function(WidgetTester tester);

/// For a state that needs no input, such as resting or disabled.
Future<AsyncCallback> enterWithoutInput(WidgetTester _) async => _nothing;

/// Takes the keyboard focus to the first part that can have it.
Future<AsyncCallback> enterByTab(WidgetTester tester) async {
  await tester.sendKeyEvent(LogicalKeyboardKey.tab);
  return _nothing;
}

Future<void> _nothing() async {}

/// Draws what [builder] builds on a phone at both text sizes, each time in the
/// state that [enter] brings it into, and names the pictures for [page] and
/// [state] as [captureRenders] does. [expectInState] runs in the state, before
/// the picture is taken.
Future<void> captureState(
  WidgetTester tester, {
  required String page,
  required String state,
  required EnterState enter,
  required WidgetBuilder builder,
  required void Function(double textScale) expectInState,
}) async {
  for (final textScale in [1.0, 1.3]) {
    AsyncCallback leave = _nothing;
    await captureRenders(
      tester,
      page: page,
      state: state,
      widths: const [390],
      textScales: [textScale],
      builder: builder,
      beforeCapture: (tester) async {
        await tester.pump();
        leave = await enter(tester);
        await tester.pump();
        expectInState(textScale);
      },
    );
    await leave();
  }
}
