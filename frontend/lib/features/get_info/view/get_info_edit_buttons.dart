import 'package:flutter/widgets.dart';
import 'package:frontend/features/get_info/get_info_viewmodel.dart';
import 'package:frontend/ui/design/button.dart';
import 'package:frontend/ui/design/layout.dart';
import 'package:frontend/ui/design/page_spec.dart';
import 'package:frontend/ui/design/text_scale_cap.dart';

/// Cancel, and right of it Edit, or Save in its place while the page is edited.
/// There are none where the tags cannot be edited.
class GetInfoEditButtons {
  const GetInfoEditButtons(this._state, this._commands);

  final GetInfoState _state;
  final GetInfoCommands _commands;

  /// The margins of the first line, the gaps between its four parts, and the
  /// width of the bell.
  static const _marginsAndGaps = 26.0 + 3 * 8;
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
  bool fitFirstLine(BuildContext context, OsmlLayout layout) {
    final room =
        MediaQuery.sizeOf(context).width -
        MediaQuery.paddingOf(context).horizontal -
        _marginsAndGaps -
        _bellWidth * textScaleOf(context);
    final back = Button(
      label: PageExit.back.label,
      sign: PageExit.back.sign,
      onTap: () {},
    );
    final needed = [
      back,
      _cancel,
      _save,
    ].fold(0.0, (sum, button) => sum + button.widthAt(context, layout));
    return needed <= room;
  }

  Button get _cancel => Button(
    label: 'Cancel',
    enabled: _state.isEditing && !_state.isSaving,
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
