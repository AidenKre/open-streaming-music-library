import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/player/player.dart';
import 'package:frontend/features/player/player_viewmodel.dart';

import '../../features/player/fake_player_commands.dart';
import '../../features/player/view/player_stage.dart';
import '../../helpers/pump_app.dart';
import '../design/buttons.dart' show buttonNamed;
import 'signed_in_stage.dart';

late SignedInStage _stage;

/// The sections of the player in the bars of the signed-in frame.
void main() {
  _stage = SignedInStage();
  _commandTests();
  _nothingPlayingTests();
}

Finder _inPlayer(String text) =>
    find.descendant(of: playerSection, matching: find.text(text));

void _commandTests() {
  for (final (size, section, calls) in [
    (phoneWindow, MiniPlayerSection, ['mini player']),
    (desktopWindow, PlayerBarSection, ['mini player', 'now playing']),
  ]) {
    testWidgets("at ${size.width} px the player's own commands get a tap on "
        'the track and a press on Now playing, each once', (tester) async {
      final commands = FakePlayerCommands();
      await _stage.show(
        tester,
        size: size,
        overrides: [playerCommandsProvider.overrideWithValue(commands)],
      );
      await _stage.play(tester);
      expect(tester.widget(playerSection).runtimeType, section);

      await tester.tap(_inPlayer('Kept Song'));
      await tester.pumpAndSettle();
      if (size == desktopWindow) {
        await tester.tap(buttonNamed('Now playing'));
        await tester.pumpAndSettle();
      }
      expect(commands.calls, calls);
      await teardownTree(tester);
    });
  }
}

void _nothingPlayingTests() {
  testWidgets('with nothing playing both frames say so in the place of the '
      'player, and there is no button Now playing', (tester) async {
    for (final size in [phoneWindow, desktopWindow]) {
      await _stage.show(tester, size: size);
      expect(_inPlayer('Nothing playing'), findsOneWidget, reason: '$size');
      expect(buttonNamed('Now playing'), findsNothing, reason: '$size');
      await teardownTree(tester);
    }
  });
}
