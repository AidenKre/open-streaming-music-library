import 'package:flutter/widgets.dart';
import 'package:frontend/features/settings/settings_viewmodel.dart';
import 'package:frontend/ui/common/row_ground.dart';
import 'package:frontend/ui/design/switch.dart';

/// The switch of a row that is called [title], as far from the right end of the
/// row as the others.
class SettingsSwitch extends StatelessWidget {
  const SettingsSwitch({
    super.key,
    required this.title,
    required this.isOn,
    required this.enabled,
    required this.onToggle,
  });

  final String title;
  final bool isOn;
  final bool enabled;
  final VoidCallback onToggle;

  static const _right = 11.0;

  /// The target of a switch is a little higher than a button beside the texts
  /// of a row.
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(right: _right),
    child: OverflowBox(
      fit: .deferToChild,
      minHeight: 0,
      maxHeight: double.infinity,
      child: Switch(
        label: title,
        isOn: isOn,
        enabled: enabled,
        onChanged: (_) => onToggle(),
      ),
    ),
  );
}

/// The paper under the [row] of a switch that stands out, a little larger than
/// the row at the sides and above.
class SwitchRowGround extends StatelessWidget {
  const SwitchRowGround(this.control, {super.key, required this.row});

  final SwitchControl control;
  final Widget row;

  static const _leftOfRow = 10.0;

  /// Above the row, right of it, and inside its lower end.
  static const _edge = 6.0;

  @override
  Widget build(BuildContext context) => RowGround(
    emphasis: control.standsOut ? .full : .none,
    // The line that says why a switch is locked ends lower than the others.
    insets: EdgeInsets.fromLTRB(
      -_leftOfRow,
      -_edge,
      -_edge,
      control.lockedReason == null ? _edge : 0,
    ),
    seed: 12,
    child: row,
  );
}
