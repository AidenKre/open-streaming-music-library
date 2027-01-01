import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/features/player/player_viewmodel.dart';
import 'package:frontend/features/player/view/painted_apart.dart';
import 'package:frontend/models/duration_text.dart';
import 'package:frontend/models/seekable_length.dart';
import 'package:frontend/ui/design/line_look.dart';
import 'package:frontend/ui/design/progress_bar.dart';

/// How far the current track is, on a line that cannot be dragged. It needs a
/// place of a fixed size.
class PlayerTrackLine extends StatelessWidget {
  const PlayerTrackLine({
    super.key,
    required this.length,
    required this.look,
    this.handleInk,
  });

  /// Null while there is nothing to measure the position by.
  final Duration? length;
  final LineLook look;

  /// The colour of the handle at the position; null for a line without one.
  final Color? handleInk;

  @override
  Widget build(BuildContext context) => PaintedApart(
    child: Consumer(
      builder: (_, ref, _) {
        final position = ref.watch(playerPositionProvider);
        final length = this.length;
        return ProgressBar(
          label: 'Position',
          value: partOfTrack(position, length),
          spokenValue: length == null
              ? null
              : formatPlaceInTrack(positionWithin(position, length), length),
          look: look,
          handleInk: handleInk,
        );
      },
    ),
  );
}
