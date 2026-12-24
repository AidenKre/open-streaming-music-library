import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/features/top_bar/top_bar_viewmodel.dart';
import 'package:frontend/ui/design/button.dart';
import 'package:frontend/ui/design/text_scale_cap.dart';
import 'package:frontend/ui/design/tooltip.dart';

/// Plays the whole library in a random order. It is as large as its button, and
/// takes no room while there is nothing to shuffle.
///
/// Why it is off stands on a slip beside it while a mouse is over it, and a
/// screen reader says it with the name of the button.
class ShuffleLibraryButton extends ConsumerWidget {
  const ShuffleLibraryButton({super.key});

  /// A little wider than the words need.
  static const _width = 201.2;
  static const _widthOffline = 233.4;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final TopBarState(:isOffline, :shuffle) = ref.watch(topBarStateProvider);
    if (shuffle == null) return const SizedBox.shrink();

    final LibraryShuffle(:label, :offReason, :isBusy) = shuffle;
    final button = OsmlTextScaleCap(
      child: Builder(
        builder: (context) => SizedBox(
          width: (isOffline ? _widthOffline : _width) * textScaleOf(context),
          child: Button(
            label: label,
            spokenLabel: [label, ?offReason].join('\n'),
            sign: .shuffle,
            enabled: offReason == null,
            isBusy: isBusy,
            onTap: () => ref.read(topBarCommandsProvider).pressShuffle(),
          ),
        ),
      ),
    );
    return offReason == null
        ? button
        : Tooltip(message: offReason, child: button);
  }
}
