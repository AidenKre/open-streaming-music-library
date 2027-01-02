import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:frontend/features/player/view/player_button_words.dart';
import 'package:frontend/features/player/view/player_buttons.dart';
import 'package:frontend/features/player/view/volume_section.dart';
import 'package:frontend/ui/design/round_button.dart';

/// The buttons of the player with the words under them, and the volume in the
/// same row: as the sixth of them, or [isWide] at the right end of the room.
class PlayerTransport extends StatelessWidget {
  const PlayerTransport({super.key, required this.isWide});

  final bool isWide;

  static const _aboveWords = 5.0;

  /// How wide the sign of the volume is.
  static const _sign = 48.0;
  static const _wideSign = 44.0;

  /// How much further the open volume reaches than the buttons.
  static const _beforeButtons = 10.0;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (_, room) =>
        isWide ? _buildWide(room.maxWidth) : _buildNarrow(room.maxWidth),
  );

  /// The buttons in the middle of [width].
  Widget _buildWide(double width) {
    const leastBesideButtons = 104.0;
    final apart = math.min(70.0, math.max(0.0, width - leastBesideButtons) / 5);
    return VolumeSection(
      controls: Padding(
        padding: const EdgeInsets.only(left: _wideSign),
        child: Align(
          alignment: Alignment.topCenter,
          heightFactor: 1,
          child: _buttons(apart, size: .large, ring: 43),
        ),
      ),
    );
  }

  /// The buttons and the volume, all as far apart, in the middle of [width].
  Widget _buildNarrow(double width) {
    const leastMargins = 8.0;
    final apart = math.min(58.0, math.max(0.0, width - leastMargins) / 6);
    final start = (width - 6 * apart) / 2;
    final left = math.max(0.0, start - _beforeButtons);
    final right = start + 5.5 * apart + _sign / 2;
    return Padding(
      padding: EdgeInsets.only(left: left, right: math.max(0, width - right)),
      child: VolumeSection(
        controls: Padding(
          padding: EdgeInsets.only(right: math.max(0, (apart - _sign) / 2)),
          child: Align(
            alignment: Alignment.topRight,
            heightFactor: 1,
            child: _buttons(
              apart,
              size: .regular,
              ring: 39,
              beforeWords: start,
            ),
          ),
        ),
      ),
    );
  }

  /// [ring] is how wide the largest ring is with plain text.
  Widget _buttons(
    double apart, {
    required RoundButtonSize size,
    required double ring,
    double beforeWords = double.infinity,
  }) => Column(
    mainAxisSize: .min,
    children: [
      PlayerButtons(
        size: size,
        apart: apart,
        hasShuffleAndRepeat: true,
        largestRingScale: apart / ring,
      ),
      const SizedBox(height: _aboveWords),
      PlayerButtonWords(apart: apart, before: beforeWords),
    ],
  );
}
