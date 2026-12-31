import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/features/player/player_viewmodel.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/text_scale_cap.dart';

/// How shuffle and repeat are set, under the first and the last of five buttons
/// whose middles are [apart] pixels from each other. A word may be wider than
/// its button, and moves in where it would begin more than [before] pixels
/// ahead of the first place.
class PlayerButtonWords extends ConsumerWidget {
  const PlayerButtonWords({
    super.key,
    required this.apart,
    this.before = double.infinity,
  });

  final double apart;
  final double before;

  static const _height = 14.3;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final (:shuffleOn, :repeatMode) = ref.watch(
      playerStateProvider.select(
        (player) =>
            (shuffleOn: player.shuffleOn, repeatMode: player.repeatMode),
      ),
    );
    final repeat = switch (repeatMode) {
      .off => 'repeat off',
      .all => 'repeat all',
      .one => 'repeat one',
    };
    // The buttons say the same.
    return ExcludeSemantics(
      child: SizedBox(
        width: 5 * apart,
        height: _height * textScaleOf(context),
        child: CustomMultiChildLayout(
          delegate: _UnderFirstAndLast(apart: apart, before: before),
          children: [
            LayoutId(
              id: _Word.shuffle,
              child: _word(
                context,
                shuffleOn ? 'shuffle on' : 'shuffle off',
                isOn: shuffleOn,
              ),
            ),
            LayoutId(
              id: _Word.repeat,
              child: _word(context, repeat, isOn: repeatMode != .off),
            ),
          ],
        ),
      ),
    );
  }

  Widget _word(BuildContext context, String word, {required bool isOn}) => Text(
    word,
    maxLines: 1,
    softWrap: false,
    style: context.osml
        .type(.label)
        .copyWith(
          fontWeight: .w400,
          color: context.osml.color(isOn ? .firstInk : .textMuted),
        ),
  );
}

enum _Word { shuffle, repeat }

class _UnderFirstAndLast extends MultiChildLayoutDelegate {
  _UnderFirstAndLast({required this.apart, required this.before});

  final double apart;
  final double before;

  @override
  void performLayout(Size size) {
    for (final (word, middle) in [
      (_Word.shuffle, 0.5 * apart),
      (_Word.repeat, 4.5 * apart),
    ]) {
      final width = layoutChild(word, const BoxConstraints()).width;
      positionChild(word, Offset(math.max(-before, middle - width / 2), 0));
    }
  }

  @override
  bool shouldRelayout(_UnderFirstAndLast old) =>
      apart != old.apart || before != old.before;
}
