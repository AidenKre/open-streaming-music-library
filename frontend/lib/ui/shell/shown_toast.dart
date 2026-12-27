import 'package:flutter/widgets.dart';
import 'package:frontend/models/app/toast_message.dart';
import 'package:frontend/ui/design/layout.dart';
import 'package:frontend/ui/design/sign.dart';
import 'package:frontend/ui/design/toast.dart';
import 'package:frontend/ui/design/window_margins.dart';

/// The toast with [message], where it stands in the [Overlay] of the window, of
/// which the frame takes [frameHeight] at the bottom.
class ShownToast extends StatelessWidget {
  const ShownToast({
    super.key,
    required this.id,
    required this.message,
    required this.frameHeight,
    required this.onEnd,
  });

  /// Another one is another toast, also with the same words.
  final int id;

  final ToastMessage message;
  final double frameHeight;
  final VoidCallback onEnd;

  @override
  Widget build(BuildContext context) => Positioned.fill(
    child: OsmlLayoutBuilder(
      builder: (context, layout) {
        final isWide = layout.atLeast(.wide);
        return Padding(
          padding:
              windowMargins(MediaQuery.of(context), barHeight: frameHeight) +
              EdgeInsets.fromLTRB(10, 0, isWide ? 58 : 10, isWide ? 30 : 26),
          child: Align(
            alignment: isWide ? .bottomRight : .bottomCenter,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 754),
              child: SizedBox(width: double.infinity, child: _buildToast()),
            ),
          ),
        );
      },
    ),
  );

  Widget _buildToast() => Toast(
    key: ValueKey(id),
    title: message.message,
    detail: message.detail,
    action: switch (message.action) {
      final action? => (
        label: action.label,
        sign: _signOf(action.kind),
        onTap: action.onPressed,
      ),
      null => null,
    },
    onEnd: onEnd,
  );
}

OsmlSign? _signOf(ToastActionKind kind) => switch (kind) {
  .undo => .undo,
  .tryAgain || .openDeletionHistory => null,
};
