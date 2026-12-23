import 'package:flutter/widgets.dart';

/// Plays all that a page shows: the buttons Play and Shuffle beside each other,
/// Play the main one.
///
/// Play is 136 pixels wide and Shuffle 146, 12 apart; on a wide layout they are
/// 132 and 150 and 14 apart. In less room they are narrower, and where that is
/// not enough Shuffle stands below Play. In a wider place they begin at its
/// left and stay as they are. The row has no margins.
///
/// A screen reader finds two buttons, 'Play' and 'Shuffle', and after them the
/// reason why they are off, where there is one.
class PlayShuffleRow extends StatelessWidget {
  const PlayShuffleRow({
    super.key,
    this.enabled = true,
    this.disabledBecause,
    this.isBusy = false,
    required this.onPlay,
    required this.onShuffle,
  }) : assert(disabledBecause != '', 'A row that is off says why.');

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
  Widget build(BuildContext context) => throw UnimplementedError();
}
