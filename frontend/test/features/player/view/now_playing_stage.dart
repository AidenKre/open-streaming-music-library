import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/player/player.dart';
import 'package:frontend/features/player/player_viewmodel.dart';
import 'package:frontend/ui/design/layout.dart';

import '../../../helpers/pump_app.dart';
import '../../../ui/design/print_piece.dart' show linesOf;
import '../fake_player_commands.dart';
import 'player_stage.dart';

const phoneWindow = Size(390, 844);
const desktopWindow = Size(1280, 800);

/// The section in the place that Home gives it: between the margins of a
/// phone, or in the left column of a wide window.
class NowPlayingPlace extends StatelessWidget {
  const NowPlayingPlace({super.key});

  @override
  Widget build(BuildContext context) => OsmlLayoutBuilder(
    builder: (_, layout) => SingleChildScrollView(
      child: Align(
        alignment: Alignment.topLeft,
        child: layout.atLeast(.wide)
            ? Container(
                width: 852,
                padding: const EdgeInsets.only(left: 64, top: 100),
                child: const NowPlayingSection(),
              )
            : const Padding(
                padding: EdgeInsets.fromLTRB(20, 116, 20, 0),
                child: NowPlayingSection(),
              ),
      ),
    ),
  );
}

/// Shows the section in [state] in a window of [size], and returns what
/// records its commands.
Future<FakePlayerCommands> showNowPlaying(
  WidgetTester tester,
  PlayerState state, {
  required Size size,
  Duration position = samplePosition,
}) async {
  final commands = FakePlayerCommands();
  await pumpApp(
    tester,
    const NowPlayingPlace(),
    surface: size,
    overrides: playerOverrides(state, position: position, commands: commands),
    wrap: (place, overrides) => ProviderScope(
      key: UniqueKey(),
      overrides: overrides,
      child: playerApp(place),
    ),
  );
  return commands;
}

final nowPlaying = find.byType(NowPlayingSection);

/// The lines of text of the section, from the top left corner of the window.
List<({String text, Rect rect})> nowPlayingLines(WidgetTester tester) => [
  for (final (:text, :rect) in linesOf(tester, nowPlaying))
    (text: text, rect: rect.shift(tester.getTopLeft(nowPlaying))),
];

/// Where the section has the line that reads [text].
Rect placeOfLine(WidgetTester tester, String text) =>
    nowPlayingLines(tester).singleWhere((line) => line.text == text).rect;
