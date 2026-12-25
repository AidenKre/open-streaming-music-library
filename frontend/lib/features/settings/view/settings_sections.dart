import 'package:flutter/widgets.dart';
import 'package:frontend/features/settings/settings_viewmodel.dart';
import 'package:frontend/features/settings/view/settings_row_view.dart';
import 'package:frontend/ui/design/layout.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/pulled_up.dart';
import 'package:frontend/ui/design/section.dart';

/// The [sections] with their headings and rows, in one column or in two.
class SettingsSections extends StatelessWidget {
  const SettingsSections(
    this.sections, {
    super.key,
    required this.isInTwoColumns,
    required this.keyOf,
    required this.commands,
  });

  final List<SettingsSectionState> sections;
  final bool isInTwoColumns;
  final Key Function(SettingsSection section) keyOf;
  final SettingsCommands commands;

  @override
  Widget build(BuildContext context) {
    if (!isInTwoColumns) return _column(sections);
    bool isFirst(SettingsSectionState section) =>
        _isInFirstColumn(section.section);
    return Row(
      crossAxisAlignment: .start,
      spacing: 52,
      children: [
        Expanded(child: _column([...sections.where(isFirst)])),
        Expanded(
          child: _column([...sections.where((section) => !isFirst(section))]),
        ),
      ],
    );
  }

  Widget _column(List<SettingsSectionState> sections) => OsmlLayoutBuilder(
    builder: (_, layout) => Column(
      crossAxisAlignment: .stretch,
      children: [
        for (final (index, section) in sections.indexed)
          PulledUp(
            by: index == 0
                ? 0
                : _raisedBy(sections[index - 1].rows.last, layout),
            child: _section(section),
          ),
      ],
    ),
  );

  /// Nearer to the row above it, [last], than two rows are to each other.
  static double _raisedBy(SettingsRowState last, OsmlLayout layout) =>
      6 + SettingsRowView.reachBelow(last, layout);

  Widget _section(SettingsSectionState section) => Column(
    key: keyOf(section.section),
    crossAxisAlignment: .stretch,
    children: [
      Section(section.section.title),
      const SizedBox(height: 2),
      Builder(
        builder: (context) => Padding(
          padding: EdgeInsets.only(left: context.osml.space(.xs)),
          child: SettingsRows(section.rows, commands: commands),
        ),
      ),
    ],
  );
}

bool _isInFirstColumn(SettingsSection section) => switch (section) {
  .playback || .downloads || .home => true,
  .appearance ||
  .syncAndStorage ||
  .libraryTools ||
  .serverAndAccount ||
  .about => false,
};

/// The [rows] of a section below each other.
class SettingsRows extends StatelessWidget {
  const SettingsRows(this.rows, {super.key, required this.commands});

  final List<SettingsRowState> rows;
  final SettingsCommands commands;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: .stretch,
    spacing: 4,
    children: [
      for (final row in rows) SettingsRowView(row, commands: commands),
    ],
  );
}
