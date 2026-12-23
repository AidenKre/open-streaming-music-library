import 'package:frontend/models/app/value_equal.dart';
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

final allowedMotionProvider = Provider<AllowedMotion>(
  (ref) => throw UnimplementedError(),
);
