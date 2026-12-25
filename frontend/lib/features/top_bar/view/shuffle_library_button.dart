import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/features/top_bar/top_bar_viewmodel.dart';
import 'package:frontend/models/library_shuffle.dart';
import 'package:frontend/ui/design/button.dart';
import 'package:frontend/ui/design/text_scale_cap.dart';
import 'package:frontend/ui/design/tooltip.dart';

/// Plays the whole library in a random order. While there is nothing to shuffle
/// it is absent and its room stays free, so that nothing beside it moves when
/// the first track arrives.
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
    final room = OsmlTextScaleCap(
      child: Builder(
        builder: (context) => SizedBox(
          width: (isOffline ? _widthOffline : _width) * textScaleOf(context),
          child: shuffle == null ? null : _button(ref, shuffle),
        ),
      ),
    );
    final offReason = shuffle?.offReason;
    return offReason == null ? room : Tooltip(message: offReason, child: room);
  }

  Widget _button(WidgetRef ref, LibraryShuffle shuffle) {
    final LibraryShuffle(:label, :offReason, :isBusy) = shuffle;
    return Button(
      label: label,
      spokenLabel: [label, ?offReason].join('\n'),
      sign: .shuffle,
      enabled: offReason == null,
      isBusy: isBusy,
      onTap: () => ref.read(topBarCommandsProvider).pressShuffle(),
    );
  }
}
