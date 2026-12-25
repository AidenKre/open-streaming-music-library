import 'package:frontend/models/app/value_equal.dart';
import 'package:frontend/services/capabilities.dart';
import 'package:frontend/services/settings_service.dart';
import 'package:riverpod/riverpod.dart';

/// Whether reduce motion is on, and who turned it on.
enum ReduceMotion {
  off,
  chosenByUser,

  /// The operating system's setting is on; the user's own changes nothing.
  forcedBySystem,
}

/// What stops all motion. Where several do, the first of them is told.
enum MotionStop { reduceMotion, batterySaver }

/// What may move in the app right now.
final class AllowedMotion extends ValueEqual {
  const AllowedMotion({
    required this.rain,
    required this.animations,
    required this.visualizer,
    required this.reduceMotion,
    this.stoppedBy,
  });

  final bool rain;
  final bool animations;
  final bool visualizer;
  final ReduceMotion reduceMotion;

  /// Null while things may move.
  final MotionStop? stoppedBy;

  @override
  List<Object?> get fields => [
    rain,
    animations,
    visualizer,
    reduceMotion,
    stoppedBy,
  ];
}

final allowedMotionProvider = Provider<AllowedMotion>(
  (ref) => allowedMotionBy(
    ref.watch(settingsProvider),
    systemReducesMotion: ref.watch(systemReduceMotionProvider),
  ),
);

/// What [settings] and the operating system's setting let move together.
AllowedMotion allowedMotionBy(
  AsyncValue<AppSettings> settings, {
  required bool systemReducesMotion,
}) {
  final reduceMotion = systemReducesMotion
      ? ReduceMotion.forcedBySystem
      : settings.get(Setting.reduceMotion)
      ? ReduceMotion.chosenByUser
      : ReduceMotion.off;
  final stoppedBy = reduceMotion != ReduceMotion.off
      ? MotionStop.reduceMotion
      : settings.get(Setting.batterySaver)
      ? MotionStop.batterySaver
      : null;
  final mayMove = stoppedBy == null;
  return AllowedMotion(
    rain: mayMove && settings.get(Setting.rain),
    animations: mayMove,
    visualizer: mayMove,
    reduceMotion: reduceMotion,
    stoppedBy: stoppedBy,
  );
}
