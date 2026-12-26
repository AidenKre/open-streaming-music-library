import 'package:flutter/widgets.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/switch.dart';
import 'package:frontend/ui/design/text_scale_cap.dart';

/// A switch with its [name] and a line that says what it does.
class SwitchWithNote extends StatelessWidget {
  const SwitchWithNote({
    super.key,
    required this.name,
    required this.note,
    required this.isOn,
    required this.enabled,
    required this.onChanged,
    this.isSwitchBesideNote = false,
  });

  /// What is drawn beside the switch and spoken for it.
  final String name;
  final String note;
  final bool isOn;
  final bool enabled;
  final ValueChanged<bool> onChanged;

  /// Whether name and note stand in one column with the switch at its right, a
  /// little below the middle of their height, as on a page that is short of
  /// width. Else the switch stands beside the name, and the note below them.
  final bool isSwitchBesideNote;

  /// The most that the note is wide, at its plain size.
  static const _noteWidth = 520.0;

  /// The room between the name and the note below it.
  static const _aboveNote = 7.0;

  /// How far a switch beside both lines is drawn below their middle.
  static const _belowMiddle = 9.0;

  /// The room after a switch that stands beside the name alone.
  static const _afterSwitch = 11.0;

  @override
  Widget build(BuildContext context) {
    final toggle = Switch(
      label: name,
      isOn: isOn,
      enabled: enabled,
      onChanged: onChanged,
    );
    return Padding(
      padding: EdgeInsets.only(left: context.osml.space(.xs)),
      child: isSwitchBesideNote
          ? Row(
              spacing: context.osml.space(.md),
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: .start,
                    children: [_name(context), _note(context)],
                  ),
                ),
                Transform.translate(
                  offset: const Offset(0, _belowMiddle),
                  child: toggle,
                ),
              ],
            )
          : _switchBesideName(context, toggle),
    );
  }

  Widget _switchBesideName(BuildContext context, Widget toggle) => Column(
    crossAxisAlignment: .stretch,
    children: [
      Row(
        spacing: context.osml.space(.md),
        children: [
          Expanded(child: _name(context)),
          Padding(
            padding: const EdgeInsets.only(right: _afterSwitch),
            child: toggle,
          ),
        ],
      ),
      const SizedBox(height: _aboveNote),
      Align(alignment: .centerLeft, child: _note(context)),
    ],
  );

  /// The switch is read out with this name.
  Widget _name(BuildContext context) => ExcludeSemantics(
    child: OsmlTextScaleCap(
      child: Text(
        name,
        style: context.osml
            .type(isSwitchBesideNote ? .detail : .body)
            .copyWith(
              color: context.osml.color(.text),
              fontWeight: FontWeight.w600,
            ),
      ),
    ),
  );

  Widget _note(BuildContext context) => ConstrainedBox(
    constraints: BoxConstraints(maxWidth: _noteWidth * textScaleOf(context)),
    child: OsmlTextScaleCap(
      child: Text(
        note,
        style: context.osml
            .type(.detail)
            .copyWith(color: context.osml.color(.textMuted)),
      ),
    ),
  );
}
