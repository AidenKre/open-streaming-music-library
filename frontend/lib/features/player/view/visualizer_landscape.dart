import 'package:frontend/models/sound_levels.dart';

/// The time from one line of the landscape to the one behind it.
const landscapeStep = Duration(milliseconds: 125);

/// One line of the landscape: a cut through the sound at one moment.
typedef LandscapeCut = ({
  /// How many steps behind the front it stands.
  double age,

  /// Which step of the track it is of, so that its marks travel back with it.
  int step,
  bool isFront,

  /// From low to high pitch, from 0 to 1.
  List<double> heights,
});

/// The front line at [position] and up to [lines] behind it, nearest first,
/// each [columns] wide. Where the levels are unknown the ground lies flat.
List<LandscapeCut> landscapeCuts(
  LevelBuffer levels,
  Duration position, {
  required int lines,
  required int columns,
}) => throw UnimplementedError();
