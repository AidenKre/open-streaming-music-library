import 'package:flutter/widgets.dart';
import 'package:frontend/ui/design/button.dart';
import 'package:frontend/ui/design/button_lines.dart';
import 'package:frontend/ui/design/layout.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/text_scale_cap.dart';

/// How wide the two buttons are where they have the room, and the gap between
/// them.
typedef _Widths = ({double play, double shuffle, double gap});

const _Widths _onCompact = (play: 136, shuffle: 146, gap: 12);
const _Widths _onWide = (play: 132, shuffle: 150, gap: 14);

/// On a wide layout where [_onWide] has no room, as beside the docked queue.
const _Widths _onWideInLessRoom = (play: 104, shuffle: 128, gap: 10);

/// Plays all that a page shows: the buttons Play and Shuffle beside each other,
/// Play the main one.
///
/// Play is 136 pixels wide and Shuffle 146, 12 apart; on a wide layout they are
/// 132 and 150 and 14 apart, or where that has no room 104 and 128 and 10
/// apart. In less room still they are narrower, and where that is not enough
/// Shuffle stands below Play. In a wider place they begin at its left and stay
/// as they are. The row has no margins.
///
/// A screen reader finds two buttons, [playLabel] and [shuffleLabel], and after
/// them the reason why they are off, where there is one.
class PlayShuffleRow extends StatelessWidget {
  const PlayShuffleRow({
    super.key,
    this.playLabel = 'Play',
    this.shuffleLabel = 'Shuffle',
    this.enabled = true,
    this.disabledBecause,
    this.isBusy = false,
    required this.onPlay,
    required this.onShuffle,
  }) : assert(disabledBecause != '', 'A row that is off says why.');

  /// What the button that reads PLAY is spoken as: 'Play albums'.
  final String playLabel;

  /// What the button that reads SHUFFLE is spoken as. On a page that has
  /// another such button it says what this one shuffles: 'Shuffle albums'.
  final String shuffleLabel;

  /// Whether there is anything to play. In a row that is off without a reason,
  /// such as that of an empty list, both buttons are off and nothing says why.
  final bool enabled;

  /// Why nothing can be played now, a sentence in a line below the buttons:
  /// 'Nothing here plays offline.' Null while nothing is in the way. With a
  /// reason both buttons are off, whatever [enabled] says, and stay where they
  /// are.
  final String? disabledBecause;

  /// Whether what one of the buttons started still goes on. Until then neither
  /// takes a press, both show it, and the row stays as large as it was.
  final bool isBusy;

  final VoidCallback onPlay;
  final VoidCallback onShuffle;

  @override
  Widget build(BuildContext context) {
    final osml = context.osml;
    final reason = disabledBecause;
    final isOn = enabled && reason == null;
    return OsmlTextScaleCap(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: osml.space(.sm),
        children: [
          OsmlLayoutBuilder(
            builder: (_, layout) => LayoutBuilder(
              builder: (_, room) => _buttons(
                layout.atLeast(.wide) ? _wideIn(room.maxWidth) : _onCompact,
                isOn: isOn,
              ),
            ),
          ),
          if (reason != null)
            Semantics(
              container: true,
              child: Text(
                reason,
                style: osml
                    .type(.detail)
                    .copyWith(color: osml.color(.textMuted)),
              ),
            ),
        ],
      ),
    );
  }

  static _Widths _wideIn(double room) {
    final (:play, :shuffle, :gap) = _onWide;
    return play + gap + shuffle <= room ? _onWide : _onWideInLessRoom;
  }

  Widget _buttons(_Widths widths, {required bool isOn}) => ButtonLines.fromLeft(
    widths: [widths.play, widths.shuffle],
    spacing: widths.gap,
    children: [
      for (final button in [
        Button(
          label: 'Play',
          spokenLabel: playLabel,
          sign: .play,
          kind: .primary,
          enabled: isOn,
          isBusy: isBusy,
          onTap: onPlay,
        ),
        Button(
          label: 'Shuffle',
          spokenLabel: shuffleLabel,
          sign: .shuffle,
          enabled: isOn,
          isBusy: isBusy,
          onTap: onShuffle,
        ),
      ])
        // Their touch targets would be higher and move what stands below.
        SizedBox(height: 44, child: button),
    ],
  );
}
