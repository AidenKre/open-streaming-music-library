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

/// What may move in the app right now.
final class AllowedMotion extends ValueEqual {
  const AllowedMotion({
    required this.rain,
    required this.animations,
    required this.visualizer,
    required this.reduceMotion,
  });

  final bool rain;
  final bool animations;
  final bool visualizer;
  final ReduceMotion reduceMotion;

  @override
  List<Object?> get fields => [rain, animations, visualizer, reduceMotion];
}

final allowedMotionProvider = Provider<AllowedMotion>((ref) {
  final settings = ref.watch(settingsProvider);
  final reduceMotion = ref.watch(systemReduceMotionProvider)
      ? ReduceMotion.forcedBySystem
      : settings.get(Setting.reduceMotion)
      ? ReduceMotion.chosenByUser
      : ReduceMotion.off;
  final mayMove =
      reduceMotion == ReduceMotion.off && !settings.get(Setting.batterySaver);
  return AllowedMotion(
    rain: mayMove && settings.get(Setting.rain),
    animations: mayMove,
    visualizer: mayMove,
    reduceMotion: reduceMotion,
  );
});
