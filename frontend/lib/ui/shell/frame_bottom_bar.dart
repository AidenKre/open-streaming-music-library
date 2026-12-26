import 'package:flutter/widgets.dart';
import 'package:frontend/ui/design/button.dart';
import 'package:frontend/ui/design/layout.dart';
import 'package:frontend/ui/design/text_scale_cap.dart';
import 'package:frontend/ui/shell/frame_tabs.dart';

/// The bottom bar of a wide frame, 62 pixels high: the [controls] of the
/// player, and at the right the buttons 'Now playing' and 'Queue'.
///
/// Where it is narrow for the size of the text, 'Now playing' is its sign alone
/// and the margins and the gaps are small, so that the [controls] keep their
/// room.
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

  /// The least width, for each time the plain size of the text, at which all
  /// parts have their room.
  static const _roomyFrom = 950.0;

  @override
  Widget build(BuildContext context) => OsmlTextScaleCap(
    child: LayoutBuilder(
      builder: (context, room) => _buildParts(
        isRoomy: room.maxWidth >= _roomyFrom * textScaleOf(context),
      ),
    ),
  );

  Widget _buildParts({required bool isRoomy}) => Padding(
    padding: isRoomy
        ? const EdgeInsets.only(left: 40, right: 64)
        : PageMargins.compactFrames,
    child: Row(
      spacing: isRoomy ? 14 : 8,
      children: [
        Expanded(
          child: SizedBox(height: _height, child: controls),
        ),
        if (onPressNowPlaying case final onPress?)
          if (isRoomy)
            _inPlace(
              minWidth: 164,
              Button(label: 'Now playing', sign: .up, onTap: onPress),
            )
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
        _inPlace(
          minWidth: 126,
          Button(
            label: queueName(queueCount),
            sign: .queue,
            kind: switch (onPressNowPlaying) {
              null => .quiet,
              _ when isQueueDocked => .primary,
              _ => .outlined,
            },
            onTap: onPressQueue,
          ),
        ),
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
