import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/auth/auth.dart';
import 'package:frontend/services/session/session_outcomes.dart'
    show SessionStartKind;
import 'package:frontend/ui/design/rain_layer.dart';
import 'package:frontend/ui/design/smudge.dart';
import 'package:frontend/ui/design/torn_sheet.dart';

import '../../../helpers/app_fonts.dart';
import '../../../helpers/painted_parts.dart';
import 'auth_stage.dart';

void main() {
  setUpAll(loadAppFonts);

  _followTests();
  _repaintTests();
}

Finder _patch(SmudgeShape shape) => find.byWidgetPredicate(
  (widget) => widget is Smudge && widget.shape == shape,
);

Future<AuthStage> _showSignIn(
  WidgetTester tester, {
  Size window = phone,
  bool rain = false,
  bool motion = false,
}) => AuthStage.show(
  tester,
  kind: SessionStartKind.logIn,
  serverUrl: 'https://music.example.net',
  window: window,
  rain: rain,
  motion: motion,
);

void _followTests() {
  testWidgets('the rain follows the effects of the app', (tester) async {
    for (final isRaining in [false, true]) {
      await tester.pumpWidget(const SizedBox());
      await AuthStage.show(tester, rain: isRaining);
      expect(
        tester.widget<RainLayer>(find.byType(RainLayer)).isFalling,
        isRaining,
      );
    }
  });

  testWidgets(
    'behind Sign in two patches wander round a loop of 8 seconds, and '
    'stand still without motion',
    (tester) async {
      await _showSignIn(tester, motion: true);
      final top = _patch(SmudgeShape.signInTop);
      final foot = _patch(SmudgeShape.signInFoot);
      final startTop = tester.getCenter(top);
      final startFoot = tester.getCenter(foot);
      // At the start of the loop, on a phone.
      expect(startTop.dx, closeTo(22.5, 0.2));
      expect(startTop.dy, closeTo(150.2, 0.2));
      expect(startFoot.dx, closeTo(260.1, 0.2));
      expect(startFoot.dy, closeTo(719.8, 0.2));

      await tester.pump(const Duration(seconds: 2));
      expect((tester.getCenter(foot) - startFoot).distance, greaterThan(40));
      expect(tester.widget<Smudge>(foot).phase, closeTo(0.25, 0.001));

      await tester.pump(const Duration(seconds: 6));
      expect((tester.getCenter(foot) - startFoot).distance, lessThan(0.5));

      await tester.pumpWidget(const SizedBox());
      final stage = await _showSignIn(tester);
      await tester.pump(const Duration(seconds: 3));
      expect(tester.getCenter(foot), startFoot);
      expect(tester.widget<Smudge>(foot).phase, 0);

      stage.commands.pressCreateAccount();
      await tester.pump();
      expect(find.byType(Smudge), findsNothing);
      stage.commands.pressHaveAccount();
      await tester.pump();
      expect(foot, findsOneWidget);

      await tester.pumpWidget(const SizedBox());
      await AuthStage.show(tester);
      expect(find.byType(Smudge), findsNothing);
    },
  );
}

void _repaintTests() {
  testWidgets('a running loop paints neither the card nor the rain again, and '
      'needs no layer of its own to blend', (tester) async {
    await _showSignIn(tester, window: desktop, rain: true, motion: true);
    final card = tester.renderObject(find.byType(TornSheet));
    final rain = tester.renderObject(find.byType(RainLayer));
    // The rain moves every 100 ms; the step below ends before its next one.
    await tester.pump(const Duration(milliseconds: 100));

    final painted = await partsPaintedDuring(
      () => tester.pump(const Duration(milliseconds: 40)),
      holdersToo: true,
    );

    final patches = tester.renderObject(_patch(SmudgeShape.signInFoot));
    expect(painted, contains(patches));
    expect(
      painted.where((part) => isWithin(part, card) || isWithin(part, rain)),
      isEmpty,
    );
    final loop = find.ancestor(
      of: _patch(SmudgeShape.signInFoot),
      matching: find.byType(RepaintBoundary),
    );
    expect(
      tester.renderObject<RenderBox>(loop.first),
      paintsExactlyCountTimes(#saveLayer, 0),
    );
    expect(find.byType(AuthPages), findsOneWidget);
  });
}
