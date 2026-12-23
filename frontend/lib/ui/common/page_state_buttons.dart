import 'package:flutter/widgets.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/ui/design/button.dart';
import 'package:frontend/ui/design/button_lines.dart';
import 'package:frontend/ui/design/sign.dart';

extension on PageAction {
  ({String label, OsmlSign? sign}) get _face => switch (this) {
    .uploadFiles => (label: 'Upload files', sign: .add),
    .browseServer => (label: 'Browse server', sign: null),
    .playOffline => (label: 'Play offline', sign: null),
    .shuffleDownloaded => (label: 'Shuffle downloaded', sign: .shuffle),
    .retrySync => (label: 'Retry sync', sign: null),
  };
}

/// A button for each of [actions], in their order.
List<Button> actionButtons(
  List<PageAction> actions, {
  required ValueChanged<PageAction> onAction,
  bool firstIsPrimary = false,
}) => [
  for (final (index, action) in actions.indexed)
    Button(
      label: action._face.label,
      sign: action._face.sign,
      kind: firstIsPrimary && index == 0 ? .primary : .outlined,
      onTap: () => onAction(action),
    ),
];

/// The room between two buttons that stand side by side in [StateButtons].
const besideStateButtons = 12.0;

/// The [buttons] of a page without its content, equally wide side by side, or
/// each on a line of its own where that is too narrow for one of them. The
/// first is on the left or on top.
class StateButtons extends StatelessWidget {
  const StateButtons(this.buttons, {super.key, required this.minHeight});

  final List<Button> buttons;
  final double minHeight;

  @override
  Widget build(BuildContext context) => ButtonLines(
    shareWidth: true,
    spacing: besideStateButtons,
    minHeight: minHeight,
    // The sides of a button shrink by 9 pixels each.
    give: 18,
    firstOnTop: true,
    children: buttons,
  );
}
