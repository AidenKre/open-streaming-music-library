import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// The picture of the sound that plays, as mountain lines: nothing where the
/// visualizer may not run.
class PlayerVisualizer extends ConsumerWidget {
  const PlayerVisualizer({super.key, required this.isWide});

  final bool isWide;

  @override
  Widget build(BuildContext context, WidgetRef ref) =>
      throw UnimplementedError();
}
