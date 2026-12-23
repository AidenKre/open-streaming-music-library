import 'package:flutter/widgets.dart';
import 'package:frontend/models/app/confirm_prompt.dart';
import 'package:frontend/ui/design/panel_route.dart';

/// The question of a [ConfirmPrompt], as a dialog over the page.
///
/// The title is the name of the dialog. The body is in one ink, keeps its line
/// breaks, also an empty line, and scrolls where it is too long. Below it stand
/// 'Cancel' and then the [ConfirmPrompt.confirmLabel], which is the emphasized
/// button. In a destructive prompt that is Cancel: it has the keyboard focus
/// first, and the other one looks like what cannot be undone. In any other
/// prompt no button has the focus at first.
///
/// The first answer closes the dialog, and only then is [onConfirm] or
/// [onCancel] called, so either may open the next panel. One of them is called,
/// once, however often a button is pressed. All that closes the dialog but the
/// confirm button is a cancel, also when the route is removed.
class ConfirmPromptRoute extends PanelRoute<bool> {
  /// The answers of [prompt] itself are left to [onConfirm] and [onCancel].
  ConfirmPromptRoute({
    required super.area,
    required ConfirmPrompt prompt,
    required this.onConfirm,
    required this.onCancel,
  }) : super(builder: (_) => throw UnimplementedError(prompt.title));

  final VoidCallback onConfirm;
  final VoidCallback onCancel;
}
