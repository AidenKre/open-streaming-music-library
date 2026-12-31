import 'package:flutter/widgets.dart';
import 'package:frontend/features/settings/settings_viewmodel.dart';
import 'package:frontend/features/settings/view/settings_row_view.dart';
import 'package:frontend/ui/common/connection_word.dart';
import 'package:frontend/ui/design/button.dart';
import 'package:frontend/ui/design/osml_theme.dart';

/// The rows of Server & account at the foot of the wide page's left column: the
/// server, below it what can be done, side by side where there is room, and
/// then any further row.
class ServerFoot extends StatelessWidget {
  const ServerFoot(this.rows, {super.key, required this.commands});

  final List<SettingsRowState> rows;
  final SettingsCommands commands;

  /// How wide the first action is, as drawn.
  static const _firstWidth = 140.0;

  @override
  Widget build(BuildContext context) {
    final indent = EdgeInsets.only(left: context.osml.space(.sm));
    final actions = [
      for (final row in rows)
        if (row.control case final ActionControl control) (row, control),
    ];
    return Column(
      crossAxisAlignment: .start,
      children: [
        for (final row in rows)
          if (row.control case final ServerControl server)
            Padding(
              key: settingsRowKey(row.id),
              padding: indent,
              child: _Server(server),
            ),
        if (actions.isNotEmpty) ...[
          const SizedBox(height: 9),
          _actions(context, actions),
        ],
        for (final row in rows)
          if (row.control is! ServerControl && row.control is! ActionControl)
            Padding(
              padding: indent,
              child: SettingsRowView(row, commands: commands),
            ),
      ],
    );
  }

  Widget _actions(
    BuildContext context,
    List<(SettingsRowState, ActionControl)> actions,
  ) => Wrap(
    crossAxisAlignment: .center,
    children: [
      for (final (index, (row, control)) in actions.indexed)
        ConstrainedBox(
          key: settingsRowKey(row.id),
          constraints: BoxConstraints(minWidth: index == 0 ? _firstWidth : 0),
          child: Button(
            label: row.title,
            kind: index == 0 ? .quiet : .textOnly,
            enabled: control.lockedReason == null,
            isBusy: control.isRunning,
            onTap: () => commands.press(row.id),
          ),
        ),
    ],
  );
}

class _Server extends StatelessWidget {
  const _Server(this.server);

  final ServerControl server;

  @override
  Widget build(BuildContext context) => MergeSemantics(
    child: Column(
      crossAxisAlignment: .start,
      spacing: 2,
      children: [
        if (server.address case final address?)
          Text(
            address,
            style: context.osml
                .type(.detail)
                .copyWith(color: context.osml.color(.textMuted)),
          ),
        ConnectionWord(isOnline: server.isOnline, step: .detail),
      ],
    ),
  );
}
