import 'package:flutter/widgets.dart';
import 'package:frontend/features/player/player_viewmodel.dart';

/// The position and the length of [track] over the slider that moves the
/// position.
class PlayerTimesAndSlider extends StatelessWidget {
  const PlayerTimesAndSlider({
    super.key,
    required this.track,
    required this.isLoading,
  });

  /// Null while nothing plays.
  final PlayerTrack? track;
  final bool isLoading;

  @override
  Widget build(BuildContext context) => throw UnimplementedError();
}
