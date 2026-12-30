import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/services/settings_service.dart';
import 'package:frontend/ui/design/contrast.dart';
import 'package:frontend/ui/design/tokens.dart';

import '../../features/player/view/player_stage.dart' show playerSection;
import '../../helpers/pump_app.dart';
import '../../helpers/reduced_motion.dart';
import 'signed_in_stage.dart';

late SignedInStage _stage;

/// Whether the title in the bars of the signed-in frame can be read.
void main() {
  _stage = SignedInStage();
  _contrastTests();
}

Color _inkOf(WidgetTester tester, String words) => tester
    .renderObject<RenderParagraph>(
      find.descendant(
        of: find.descendant(of: playerSection, matching: find.text(words)),
        matching: find.byType(RichText),
      ),
    )
    .text
    .style!
    .color!;

void _contrastTests() {
  testWidgets('in both themes the title in the bar of a phone and of a desktop '
      'window can be read, and so can the words for nothing playing', (
    tester,
  ) async {
    reduceMotion(tester);
    for (final (choice, tokens) in [
      (AppThemeChoice.dark, OsmlTokens.dark),
      (AppThemeChoice.light, OsmlTokens.light),
    ]) {
      for (final (size, OsmlColor ground) in [
        (phoneWindow, .background),
        (desktopWindow, .panel),
      ]) {
        await _stage.show(tester, size: size);
        await scopeOf(
          tester,
        ).read(settingsProvider.notifier).set(Setting.theme, choice);
        await tester.pumpAndSettle();
        void expectReadable(String words) => expect(
          contrastRatio(_inkOf(tester, words), tokens.color(ground)),
          greaterThanOrEqualTo(4.5),
          reason: '"$words", ${choice.name}, $size',
        );

        expectReadable('Nothing playing');
        await _stage.play(tester);
        expectReadable('Kept Song');
        await teardownTree(tester);
      }
    }
  });
}
