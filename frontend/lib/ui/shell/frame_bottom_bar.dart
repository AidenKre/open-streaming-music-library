import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:frontend/ui/design/button.dart';
import 'package:frontend/ui/design/layout.dart';
import 'package:frontend/ui/design/text_scale_cap.dart';
import 'package:frontend/ui/shell/frame_tabs.dart';

/// The bottom bar of a wide frame, 62 pixels high: the [controls] of the
/// player, and at the right the buttons 'Now playing' and 'Queue'.
///
/// Where that would leave the [controls] too little room for the size of the
/// text, 'Now playing' is its sign alone, with small margins and gaps.
class WideBottomBar extends StatelessWidget {
  const WideBottomBar({
    super.key,
    required this.controls,
    required this.queueCount,
    required this.isQueueDocked,
    required this.onPressNowPlaying,
    required this.onPressQueue,
  });

  final Widget controls;

  /// The number after the name of the queue; none for 0 and for null.
  final int? queueCount;

  final bool isQueueDocked;

  /// Null while nothing plays: then there is no such button.
  final VoidCallback? onPressNowPlaying;

  final VoidCallback onPressQueue;

  static const _height = 62.0;

  static const _roomyMargins = EdgeInsets.only(left: 40, right: 64);
  static const _roomyGap = 14.0;
  static const _leastNowPlaying = 164.0;
  static const _leastQueue = 126.0;

  /// The least room of the [controls] beside the words 'Now playing', with
  /// plain text.
  static const _leastControls = 570.0;

  @override
  Widget build(BuildContext context) => OsmlTextScaleCap(
    child: OsmlLayoutBuilder(
      builder: (_, layout) => LayoutBuilder(
        builder: (context, room) =>
            _buildParts(isRoomy: _isRoomy(context, layout, room.maxWidth)),
      ),
    ),
  );

  /// Counts 'Now playing' also while it is away, so that the bar stays as it is
  /// when something begins to play.
  bool _isRoomy(BuildContext context, OsmlLayout layout, double width) {
    final nowPlaying = _nowPlaying(() {}).widthAt(context, layout);
    final queue = _queue.widthAt(context, layout);
    final controls =
        width -
        _roomyMargins.horizontal -
        2 * _roomyGap -
        math.max(_leastNowPlaying, nowPlaying) -
        math.max(_leastQueue, queue);
    return controls >= _leastControls * textScaleOf(context);
  }

  Button _nowPlaying(VoidCallback onTap) =>
      Button(label: 'Now playing', sign: .up, onTap: onTap);

  Button get _queue => Button(
    label: queueName(queueCount),
    sign: .queue,
    kind: switch (onPressNowPlaying) {
      null => .quiet,
      _ when isQueueDocked => .primary,
      _ => .outlined,
    },
    onTap: onPressQueue,
  );

  Widget _buildParts({required bool isRoomy}) => Padding(
    padding: isRoomy ? _roomyMargins : PageMargins.compactFrames,
    child: Row(
      spacing: isRoomy ? _roomyGap : 8,
      children: [
        Expanded(
          child: SizedBox(height: _height, child: controls),
        ),
        if (onPressNowPlaying case final onPress?)
          if (isRoomy)
            _inPlace(minWidth: _leastNowPlaying, _nowPlaying(onPress))
          else
            _inPlace(
              minWidth: 44,
              Button.signOnly(
                label: 'Now playing',
                sign: .up,
                kind: .textOnly,
                onTap: onPress,
              ),
            ),
        _inPlace(minWidth: _leastQueue, _queue),
      ],
    ),
  );

  Widget _inPlace(Button button, {required double minWidth}) => ConstrainedBox(
    constraints: BoxConstraints(
      minWidth: minWidth,
      minHeight: 44,
      maxHeight: 44,
    ),
    child: button,
  );
}
