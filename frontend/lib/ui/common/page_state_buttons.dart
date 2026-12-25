import 'package:flutter/widgets.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/shuffle_library_label.dart';
import 'package:frontend/ui/design/button.dart';
import 'package:frontend/ui/design/button_lines.dart';
import 'package:frontend/ui/design/sign.dart';

extension on PageAction {
  /// The label and the sign of its button, and what an empty page without a
  /// message says where it offers this, null where that is nothing.
  ({String label, OsmlSign? sign, String? emptySentence}) get _words =>
      switch (this) {
        .uploadFiles => (
          label: 'Upload files',
          sign: .add,
          emptySentence: 'Upload files to fill your library.',
        ),
        .browseServer => (
          label: 'Browse server',
          sign: null,
          emptySentence: 'Nothing is downloaded to this device yet.',
        ),
        .playOffline => (
          label: 'Play offline',
          sign: null,
          emptySentence: null,
        ),
        .shuffleDownloaded => (
          label: shuffleLibraryLabel(isOffline: true),
          sign: .shuffle,
          emptySentence: null,
        ),
        .retrySync => (label: 'Retry sync', sign: null, emptySentence: null),
      };
}

/// What an empty page without a message of its own says below its headline: the
/// sentence of the first of [actions] that has one.
String? emptySentenceFor(List<PageAction> actions) =>
    actions.map((action) => action._words.emptySentence).nonNulls.firstOrNull;

/// A button for each of [actions], in their order.
List<Button> actionButtons(
  List<PageAction> actions, {
  required ValueChanged<PageAction> onAction,
  bool firstIsPrimary = false,
}) => [
  for (final (index, action) in actions.indexed)
    Button(
      label: action._words.label,
      sign: action._words.sign,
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
    narrows: true,
    firstOnTop: true,
    children: buttons,
  );
}
