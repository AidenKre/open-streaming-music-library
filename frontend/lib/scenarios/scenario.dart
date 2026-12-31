import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:frontend/ui/shell/app_root.dart';

/// One screen worth capturing: what to do to get there, and its log words.
@immutable
final class ScenarioStep {
  const ScenarioStep({required this.label, required this.action, this.run});

  final String label;
  final String action;

  /// Null captures the screen as it already is.
  final Future<void> Function()? run;
}

/// A page over fake data sources, and the steps to play on it.
@immutable
final class ScenarioScreen {
  const ScenarioScreen({
    required this.home,
    this.overrides = const [],
    this.opener,
    required this.steps,
  });

  final Widget home;

  /// Fake data sources only; view models stay real.
  final List<Override> overrides;

  /// Makes what opens the destinations that the view models ask for, once. Its
  /// context is inside the root navigator and below the `PageFrameScope` of the
  /// frame, and both arguments last as long as the run. Null fails the run at
  /// the first destination, and names it.
  final DestinationOpener Function(BuildContext context, WidgetRef ref)? opener;

  final List<ScenarioStep> steps;
}

@immutable
final class Scenario {
  const Scenario({required this.name, required this.open});

  /// Lower-case letters, digits and `_`: it is typed into a shell command.
  final String name;

  /// Builds fresh fakes and steps on every call.
  final ScenarioScreen Function() open;
}
