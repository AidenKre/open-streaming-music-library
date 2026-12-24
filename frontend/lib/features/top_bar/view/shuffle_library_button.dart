import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Plays the whole library in a random order. It is as large as its button, and
/// takes no room while there is nothing to shuffle.
///
/// Why it is off stands on a slip beside it while a mouse is over it, and a
/// screen reader says it with the name of the button.
class ShuffleLibraryButton extends ConsumerWidget {
  const ShuffleLibraryButton({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) =>
      throw UnimplementedError();
}
