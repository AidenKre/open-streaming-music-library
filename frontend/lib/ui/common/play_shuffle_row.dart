import 'package:flutter/widgets.dart';
import 'package:frontend/ui/design/button.dart';
import 'package:frontend/ui/design/button_lines.dart';
import 'package:frontend/ui/design/layout.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/reason_line.dart';
import 'package:frontend/ui/design/text_scale_cap.dart';

/// How wide the two buttons are where they have the room, and the gap between
/// them.
typedef _Widths = ({double play, double shuffle, double gap});

/// A button that stands after Shuffle in a [PlayShuffleRow], and how wide it is
/// where it has the room.
typedef FurtherButton = ({double width, Widget button});

/// How wide Play and Shuffle of a [PlayShuffleRow] are.
enum PlayShuffleSize {
  /// That of an album page, and of the library and other lists.
  album(
    (play: 136, shuffle: 146, gap: 12),
    (play: 132, shuffle: 150, gap: 14),
    (play: 104, shuffle: 128, gap: 10),
  ),

  /// That of an artist page and its full lists, which is narrower.
  artist(
    (play: 112, shuffle: 124, gap: 10),
    (play: 112, shuffle: 136, gap: 10),
    (play: 112, shuffle: 136, gap: 10),
  ),

  /// That of an artist in a frame, one of a grid.
  artistCard(
    (play: 120, shuffle: 140, gap: 14),
    (play: 120, shuffle: 140, gap: 14),
    (play: 120, shuffle: 140, gap: 14),
  );

  const PlayShuffleSize(this._onCompact, this._onWide, this._onWideInLessRoom);

  final _Widths _onCompact;
  final _Widths _onWide;

  /// On a wide layout where [_onWide] has no room, as on an album page beside
  /// the docked queue.
  final _Widths _onWideInLessRoom;

  _Widths _widthsIn(
    double room, {
    required bool isWide,
    required List<FurtherButton> further,
  }) {
    if (!isWide) return _onCompact;
    final (:play, :shuffle, :gap) = _onWide;
    final all = further.fold(
      play + gap + shuffle,
      (sum, button) => sum + gap + button.width,
    );
    return all <= room ? _onWide : _onWideInLessRoom;
  }
}

/// Plays all that a page or a card shows: the buttons Play and Shuffle beside
/// each other, Play the main one, and after them the [further] ones.
///
/// The two are as wide as [size] says for the layout. In less room all are
/// narrower, and where that is not enough the last ones stand below. In more
/// room they begin at the left and stay as they are. The row has no margins.
///
/// A screen reader finds a button for each callback that is given, [playLabel]
/// and [shuffleLabel], and after them the reason why they are off, where there
/// is one.
class PlayShuffleRow extends StatelessWidget {
  const PlayShuffleRow({
    super.key,
    this.size = PlayShuffleSize.album,
    this.playLabel = 'Play',
    this.shuffleLabel = 'Shuffle',
    this.enabled = true,
    this.disabledBecause,
    this.isBusy = false,
    required this.onPlay,
    required this.onShuffle,
    this.further = const [],
  }) : assert(disabledBecause != '', 'A row that is off says why.'),
       assert(onPlay != null || onShuffle != null, 'A row has a button.');

  final PlayShuffleSize size;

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

  /// Without it there is no Play.
  final VoidCallback? onPlay;

  /// Without it there is no Shuffle.
  final VoidCallback? onShuffle;

  /// What else can be done with all of it, such as '+ Queue'. The caller says
  /// of each whether it is on.
  final List<FurtherButton> further;

  @override
  Widget build(BuildContext context) {
    final reason = disabledBecause;
    final isOn = enabled && reason == null;
    return OsmlTextScaleCap(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: context.osml.space(.sm),
        children: [
          OsmlLayoutBuilder(
            builder: (_, layout) => LayoutBuilder(
              builder: (_, room) => _buttons(
                size._widthsIn(
                  room.maxWidth,
                  isWide: layout.atLeast(.wide),
                  further: further,
                ),
                isOn: isOn,
              ),
            ),
          ),
          if (reason != null) ReasonLine(reason),
        ],
      ),
    );
  }

  Widget _buttons(_Widths widths, {required bool isOn}) {
    final buttons = <FurtherButton>[
      if (onPlay case final onPlay?)
        (
          width: widths.play,
          button: Button(
            label: 'Play',
            spokenLabel: playLabel,
            sign: .play,
            kind: .primary,
            enabled: isOn,
            isBusy: isBusy,
            onTap: onPlay,
          ),
        ),
      if (onShuffle case final onShuffle?)
        (
          width: widths.shuffle,
          button: Button(
            label: 'Shuffle',
            spokenLabel: shuffleLabel,
            sign: .shuffle,
            enabled: isOn,
            isBusy: isBusy,
            onTap: onShuffle,
          ),
        ),
      ...further,
    ];
    return ButtonLines.fromLeft(
      widths: [for (final (:width, button: _) in buttons) width],
      spacing: widths.gap,
      children: [
        for (final (width: _, :button) in buttons)
          // Their touch targets would be higher and move what stands below.
          SizedBox(height: 44, child: button),
      ],
    );
  }
}
