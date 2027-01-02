import 'package:flutter/widgets.dart';
import 'package:frontend/features/get_info/get_info_viewmodel.dart';
import 'package:frontend/ui/design/button.dart';
import 'package:frontend/ui/design/layout.dart';
import 'package:frontend/ui/design/page_header.dart';
import 'package:frontend/ui/design/text_scale_cap.dart';

/// Cancel, and right of it Edit, or Save in its place while the page is edited.
/// Until then Cancel looks as ever, and a press changes nothing. There are none
/// where the tags cannot be edited.
class GetInfoEditButtons {
  const GetInfoEditButtons(this._state, this._commands);

  final GetInfoEditState _state;
  final GetInfoCommands _commands;

  static const _bellWidth = 64.0;

  List<Button> get all => [
    if (_state.offersEdit) ...[_cancel, if (_state.isEditing) _save else _edit],
  ];

  /// [all] of them, each at least as wide as said.
  List<Widget> atLeastWide({required double cancel, required double edit}) => [
    for (final (index, button) in all.indexed)
      ConstrainedBox(
        constraints: BoxConstraints(minWidth: index == 0 ? cancel : edit),
        child: button,
      ),
  ];

  /// Whether the first line of a compact page has room for them beside Back and
  /// the bell, also once the page is edited. The [context] is below an
  /// [OsmlTextScaleCap].
  bool fitFirstLine(BuildContext context, OsmlLayout layout) =>
      PageHeader.hasRoomFor(
        [_cancel, _save],
        context,
        layout,
        exit: .back,
        bellWidth: _bellWidth * textScaleOf(context),
      );

  Button get _cancel => Button(
    label: 'Cancel',
    enabled: !_state.isSaving,
    onTap: _commands.pressCancel,
  );

  Button get _edit =>
      Button(label: 'Edit', kind: .primary, onTap: _commands.pressEdit);

  Button get _save => Button(
    label: 'Save',
    kind: .primary,
    isBusy: _state.isSaving,
    onTap: _commands.pressSave,
  );
}
