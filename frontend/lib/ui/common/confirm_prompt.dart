import 'package:flutter/widgets.dart';
import 'package:frontend/models/app/confirm_prompt.dart';
import 'package:frontend/ui/design/button.dart';
import 'package:frontend/ui/design/dialog.dart';
import 'package:frontend/ui/design/osml_theme.dart';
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
  }) : super(
         builder: (_) => _Question(prompt),
         onClosed: (isConfirmed) =>
             isConfirmed ?? false ? onConfirm() : onCancel(),
       );

  final VoidCallback onConfirm;
  final VoidCallback onCancel;
}

class _Question extends StatelessWidget {
  const _Question(this.prompt);

  final ConfirmPrompt prompt;

  @override
  Widget build(BuildContext context) {
    final isDestructive = prompt.destructive;
    return Dialog(
      name: prompt.title,
      isDestructive: isDestructive,
      buttons: [
        Button(
          label: 'Cancel',
          kind: isDestructive ? .primary : .outlined,
          autofocus: isDestructive,
          onTap: () => _close(context, isConfirmed: false),
        ),
        Button(
          label: prompt.confirmLabel,
          kind: isDestructive ? .destructive : .primary,
          onTap: () => _close(context, isConfirmed: true),
        ),
      ],
      child: Padding(
        padding: isDestructive
            ? const EdgeInsets.only(top: 8)
            : const EdgeInsets.only(bottom: 22),
        child: Text(
          prompt.body,
          style: context.osml
              .type(.body)
              .copyWith(color: context.osml.color(.text)),
        ),
      ),
    );
  }

  /// A dialog that is fading out still takes keys, and is then left alone.
  void _close(BuildContext context, {required bool isConfirmed}) {
    if (ModalRoute.of(context)!.isCurrent) {
      Navigator.pop(context, isConfirmed);
    }
  }
}
