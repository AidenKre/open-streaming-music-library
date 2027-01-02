import 'package:flutter/widgets.dart';
import 'package:frontend/models/app/toast_message.dart';
import 'package:frontend/ui/design/layout.dart';
import 'package:frontend/ui/design/panel_area.dart';
import 'package:frontend/ui/design/sign.dart';
import 'package:frontend/ui/design/state_after_build.dart';
import 'package:frontend/ui/design/toast.dart';
import 'package:frontend/ui/design/window_margins.dart';

/// The toast with [message], where it stands in the [Overlay] of the window, of
/// which the frame takes [frameHeight] at the bottom.
///
/// It keeps clear of a menu that is open in [area]: over one from the bottom it
/// stands at the top of the window. While one is open beside what asked for it,
/// it is away, and after that it has its whole time once more.
class ShownToast extends StatefulWidget {
  const ShownToast({
    super.key,
    required this.id,
    required this.message,
    required this.area,
    required this.frameHeight,
    required this.onEnd,
  });

  /// Another one is another toast, also with the same words.
  final int id;

  final ToastMessage message;
  final PanelArea area;
  final double frameHeight;
  final VoidCallback onEnd;

  @override
  State<ShownToast> createState() => _ShownToastState();
}

class _ShownToastState extends State<ShownToast> with StateAfterBuild {
  late bool _isOverSheet;
  late bool _isBesideMenu;

  @override
  Listenable get followed =>
      Listenable.merge([widget.area.pageCover, widget.area.isPlayerCovered]);

  @override
  void takeFollowed() {
    _isOverSheet = widget.area.isPlayerCovered.value;
    // A dialog blurs the page, and a sheet covers the player.
    _isBesideMenu =
        !_isOverSheet && widget.area.pageCover.value == PageCover.sharp;
  }

  @override
  Widget build(BuildContext context) => Positioned.fill(
    child: _isBesideMenu
        ? const SizedBox.shrink()
        : OsmlLayoutBuilder(builder: _buildInPlace),
  );

  Widget _buildInPlace(BuildContext context, OsmlLayout layout) {
    final isWide = layout.atLeast(.wide);
    return Padding(
      padding:
          windowMargins(MediaQuery.of(context), barHeight: widget.frameHeight) +
          EdgeInsets.fromLTRB(10, 10, isWide ? 58 : 10, isWide ? 30 : 26),
      child: Align(
        alignment: Alignment(isWide ? 1 : 0, _isOverSheet ? -1 : 1),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 754),
          child: SizedBox(width: double.infinity, child: _buildToast()),
        ),
      ),
    );
  }

  Widget _buildToast() {
    final ToastMessage(:message, :detail, :action) = widget.message;
    return Toast(
      key: ValueKey(widget.id),
      title: message,
      detail: detail,
      action: action == null
          ? null
          : (
              label: action.label,
              sign: _signOf(action.kind),
              onTap: action.onPressed,
            ),
      onEnd: widget.onEnd,
    );
  }
}

OsmlSign? _signOf(ToastActionKind kind) => switch (kind) {
  .undo => .undo,
  .tryAgain || .openDeletionHistory => null,
};
