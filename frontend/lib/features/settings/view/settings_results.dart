import 'package:flutter/widgets.dart';
import 'package:frontend/features/settings/settings_viewmodel.dart';
import 'package:frontend/features/settings/view/settings_row_view.dart';
import 'package:frontend/ui/design/button.dart';
import 'package:frontend/ui/design/layout.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/section.dart';
import 'package:frontend/ui/design/spaced_capitals.dart';
import 'package:frontend/ui/design/tokens.dart';

/// The rows that a search for [searched] finds, each under the name of its
/// section, or that it finds none.
class SettingsResults extends StatelessWidget {
  const SettingsResults(
    this.sections, {
    super.key,
    required this.searched,
    required this.commands,
  });

  final List<SettingsSectionState> sections;
  final String searched;
  final SettingsCommands commands;

  @override
  Widget build(BuildContext context) {
    if (sections.isEmpty) {
      return _NothingFound(searched, onClear: () => commands.search(''));
    }
    final count = sections.fold(0, (sum, section) => sum + section.rows.length);
    final matches = count == 1 ? 'setting matches' : 'settings match';
    final osml = context.osml;
    return Column(
      crossAxisAlignment: .stretch,
      children: [
        Section('$count $matches “$searched”'),
        Padding(
          padding: EdgeInsets.only(left: osml.space(.xs)),
          child: Column(
            crossAxisAlignment: .stretch,
            children: [
              for (final SettingsSectionState(:section, :rows) in sections)
                for (final row in rows) ...[
                  SizedBox(height: osml.space(.sm)),
                  SpacedCapitals(section.title, ink: .secondInk),
                  SizedBox(height: osml.space(.xs)),
                  SettingsRowView(row, commands: commands, searched: searched),
                ],
            ],
          ),
        ),
      ],
    );
  }
}

class _NothingFound extends StatelessWidget {
  const _NothingFound(this.searched, {required this.onClear});

  final String searched;
  final VoidCallback onClear;

  @override
  Widget build(BuildContext context) => OsmlLayoutBuilder(
    builder: (context, layout) =>
        _build(context.osml, isWide: layout.atLeast(.wide)),
  );

  Widget _build(OsmlTokens osml, {required bool isWide}) {
    return Column(
      children: [
        const SizedBox(height: 72),
        Text(
          'No setting matches “$searched”.',
          textAlign: .center,
          style: osml
              .type(.title)
              .copyWith(color: osml.color(.text), fontWeight: FontWeight.w600),
        ),
        const SizedBox(height: 9),
        Text(
          isWide
              ? 'Check the spelling, or use a shorter word.'
              : 'Check the spelling or use a shorter word.',
          textAlign: .center,
          style: osml.type(.detail).copyWith(color: osml.color(.textMuted)),
        ),
        const SizedBox(height: 18),
        ConstrainedBox(
          constraints: const BoxConstraints(minWidth: 160),
          child: Button(label: 'Clear search', onTap: onClear),
        ),
      ],
    );
  }
}
