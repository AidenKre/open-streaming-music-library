import 'package:flutter/widgets.dart';
import 'package:frontend/ui/design/panel_area.dart';
import 'package:frontend/ui/design/state_after_build.dart';

/// Tells [child], a frame, only of an on-screen keyboard that types into the
/// frame itself.
///
/// One that is up while a panel of [area] is open is left out of the
/// [MediaQuery] of [child], and stays so after the panel has closed, until it
/// is gone or a text field in [child] has the focus.
class PageKeyboard extends StatefulWidget {
  const PageKeyboard({super.key, required this.area, required this.child});

  final PanelArea area;
  final Widget child;

  @override
  State<PageKeyboard> createState() => _PageKeyboardState();
}

class _PageKeyboardState extends State<PageKeyboard> with StateAfterBuild {
  late bool _isPanelOpen;
  late bool _isTypedInto;
  bool _isOfPanel = false;

  /// A frame has one area for good.
  @override
  late final Listenable followed = Listenable.merge([
    widget.area.pageCover,
    FocusManager.instance,
  ]);

  @override
  void takeFollowed() {
    _isPanelOpen = widget.area.pageCover.value != PageCover.none;
    // At first the focus can still be in a frame that this one replaces, where
    // nothing can be looked up any more.
    _isTypedInto = _isOfPanel && _hasFocusedField;
  }

  bool get _hasFocusedField {
    final field = FocusManager.instance.primaryFocus?.context
        ?.findAncestorStateOfType<EditableTextState>();
    return field?.context.findAncestorStateOfType<_PageKeyboardState>() == this;
  }

  @override
  Widget build(BuildContext context) {
    final window = MediaQuery.of(context);
    final isUp = window.viewInsets.bottom > 0;
    _isOfPanel = _isPanelOpen || (_isOfPanel && isUp && !_isTypedInto);
    return MediaQuery(
      // The keyboard takes the safe area below it out of the padding.
      data: _isOfPanel
          ? window.copyWith(
              viewInsets: window.viewInsets.copyWith(bottom: 0),
              padding: window.padding.copyWith(
                bottom: window.viewPadding.bottom,
              ),
            )
          : window,
      child: widget.child,
    );
  }
}
