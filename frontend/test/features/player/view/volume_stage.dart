import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/player/player.dart';
import 'package:frontend/features/player/player_viewmodel.dart';
import 'package:frontend/features/player/view/player_buttons.dart';
import 'package:frontend/features/player/view/volume_strip.dart';
import 'package:frontend/ui/design/layout.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/pressable.dart';

import '../../../helpers/activity_fakes.dart' show TestValue, testValue;
import '../../../helpers/pump_app.dart';
import '../fake_player_commands.dart';
import 'player_stage.dart';

/// A player whose volume follows what the views set. It records every command.
class VolumePlayer extends FakePlayerCommands {
  VolumePlayer(double volume) : _volume = testValue(volume);

  final NotifierProvider<TestValue<double>, double> _volume;
  late TestValue<double> _setter;

  List<Override> get overrides => [
    playerStateProvider.overrideWithBuild((ref, _) {
      _setter = ref.watch(_volume.notifier);
      return playerWith(
        shuffleOn: true,
        repeatMode: .all,
        volume: ref.watch(_volume),
      );
    }),
    playerCommandsProvider.overrideWithValue(this),
  ];

  @override
  void setVolume(double volume) {
    super.setVolume(volume);
    _setter.set(volume);
  }
}

/// The section where the approved player has it: around the buttons with the
/// words under them, and with a part of the page [below] it, which reports a
/// tap to [onTapBelow].
class VolumePlace extends StatelessWidget {
  const VolumePlace({super.key, this.onTapBelow = _ignore});

  final VoidCallback onTapBelow;

  static void _ignore() {}

  static const below = ValueKey('below the controls');

  @override
  Widget build(BuildContext context) => OsmlLayoutBuilder(
    builder: (_, layout) {
      final isWide = layout.atLeast(.wide);
      return Align(
        alignment: Alignment.topLeft,
        child: Padding(
          padding: isWide
              ? const EdgeInsets.only(left: 540, top: 312)
              : const EdgeInsets.only(left: 12, top: 498, right: 25),
          child: SizedBox(
            width: isWide ? 676 : null,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                VolumeSection(controls: _Controls(isWide: isWide)),
                const SizedBox(height: 18),
                Pressable(
                  key: below,
                  onTap: onTapBelow,
                  builder: (_, _) => const SizedBox(height: 44),
                ),
              ],
            ),
          ),
        ),
      );
    },
  );
}

class _Controls extends StatelessWidget {
  const _Controls({required this.isWide});

  final bool isWide;

  @override
  Widget build(BuildContext context) {
    final apart = isWide ? 70.0 : 58.0;
    return Padding(
      // The volume has as much room at the right.
      padding: EdgeInsets.only(left: isWide ? 44 : 5),
      child: SizedBox(
        height: isWide ? 62 : 64,
        child: FittedBox(
          fit: BoxFit.scaleDown,
          alignment: Alignment.topCenter,
          child: Column(
            children: [
              PlayerButtons(
                size: isWide ? .large : .regular,
                apart: apart,
                hasShuffleAndRepeat: true,
              ),
              const SizedBox(height: 5),
              Row(
                children: [
                  _word(context, 'shuffle on', apart),
                  SizedBox(width: 3 * apart),
                  _word(context, 'repeat all', apart),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _word(BuildContext context, String word, double width) => SizedBox(
    width: width,
    height: 13,
    child: OverflowBox(
      maxWidth: double.infinity,
      maxHeight: double.infinity,
      child: Text(
        word,
        style: context.osml
            .type(.body)
            .copyWith(fontSize: 10.5, color: context.osml.color(.firstInk)),
      ),
    ),
  );
}

const phoneWidth = 390.0;
const wideWidth = 1280.0;

/// Shows the section in a window [width] wide at [volume], and
/// returns the player that it sets.
Future<VolumePlayer> showVolume(
  WidgetTester tester, {
  required double width,
  double volume = 0.4,
  VoidCallback onTapBelow = VolumePlace._ignore,
}) async {
  final player = VolumePlayer(volume);
  await pumpApp(
    tester,
    VolumePlace(onTapBelow: onTapBelow),
    surface: Size(width, width < 1000 ? 844 : 800),
    overrides: player.overrides,
    wrap: (place, overrides) =>
        ProviderScope(overrides: overrides, child: playerApp(place)),
  );
  return player;
}

final volumeSign = playerButton('Volume');
final volumeStrip = find.byType(VolumeStrip);

/// The button of the strip that a screen reader calls [label].
Finder stripButton(String label) =>
    find.descendant(of: volumeStrip, matching: find.bySemanticsLabel(label));
