import 'package:flutter/widgets.dart';
import 'package:frontend/features/settings/settings_viewmodel.dart';
import 'package:frontend/features/settings/view/settings_choices.dart';
import 'package:frontend/features/settings/view/settings_row_texts.dart';
import 'package:frontend/features/settings/view/settings_switch.dart';
import 'package:frontend/features/settings/view/settings_value_row.dart';
import 'package:frontend/ui/common/buttons_beside_texts.dart';
import 'package:frontend/ui/common/row_words.dart';
import 'package:frontend/ui/design/button.dart';
import 'package:frontend/ui/design/layout.dart';
import 'package:frontend/ui/design/reason_line.dart';

/// The key of the row [id], which its first button is found by.
Key settingsRowKey(String id) => ValueKey('settings.row.$id');

/// One row of the Settings page: its title, what else there is to say of it,
/// and at the right what its [SettingsRowState.control] asks for. What is not
/// known is left out.
///
/// The letters that were [searched] for are marked in its texts.
class SettingsRowView extends StatelessWidget {
  SettingsRowView(this.row, {required this.commands, this.searched = ''})
    : super(key: settingsRowKey(row.id));

  final SettingsRowState row;
  final SettingsCommands commands;
  final String searched;

  /// How far the place where the last button of [row] is pressed goes on below
  /// its texts.
  static double reachBelow(SettingsRowState row, OsmlLayout layout) =>
      switch (row.control) {
        ValueControl(link: _?) when layout.atLeast(.wide) =>
          SettingsValueRow.reachOfLink,
        _ => 0,
      };

  /// The least height, as that of a row with a button.
  static const _room = BoxConstraints(minHeight: 50);

  @override
  Widget build(BuildContext context) => OsmlLayoutBuilder(
    builder: (_, layout) => _rowIn(isWide: layout.atLeast(.wide)),
  );

  Widget _rowIn({required bool isWide}) {
    final SettingsRowState(:id, :title, :control) = row;
    final subtitle = _subtitle(isWide: isWide);
    switch (control) {
      case SwitchControl():
        return _switch(control, isWide: isWide);
      case ChoiceControl():
        return _choice(control, isWide: isWide);
      case LinkControl(:final label):
        return _beside(
          _texts([?subtitle], isWide: isWide, isSmall: label == null),
          Button(
            label: label ?? 'Open',
            spokenLabel: '${label ?? 'Open'} $title',
            kind: .textOnly,
            sign: .forward,
            onTap: () => commands.press(id),
          ),
        );
      case ActionControl(:final value?, :final isRunning):
        return _beside(
          _texts([value, ?subtitle], isWide: isWide),
          _ChangeButton(
            title,
            isWide: isWide,
            isBusy: isRunning,
            onTap: () => commands.press(id),
          ),
        );
      case ActionControl(value: null, :final isRunning):
        return _action(subtitle, isRunning: isRunning);
      case ValueControl():
        return _value(control, isWide: isWide);
    }
  }

  String? _subtitle({required bool isWide}) =>
      isWide ? row.subtitle : row.compactSubtitle ?? row.subtitle;

  Widget _switch(SwitchControl control, {required bool isWide}) {
    final SwitchControl(:isOn, :lockedReason) = control;
    return SwitchRowGround(
      control,
      row: _beside(
        _texts(
          [?_subtitle(isWide: isWide)],
          isWide: isWide,
          lockedReason: lockedReason,
        ),
        isOn == null
            ? null
            : SettingsSwitch(
                title: row.title,
                isOn: isOn,
                enabled: lockedReason == null,
                onToggle: () => commands.toggle(row.id),
              ),
      ),
    );
  }

  Widget _choice(ChoiceControl control, {required bool isWide}) {
    final ChoiceControl(:labels, :chosenIndex, :lockedReason) = control;
    final chosen = chosenIndex == null ? null : labels[chosenIndex];
    return _beside(
      _texts(
        [?chosen, ?_subtitle(isWide: isWide)],
        isWide: isWide,
        lockedReason: lockedReason,
      ),
      Builder(
        builder: (context) => _ChangeButton(
          row.title,
          isWide: isWide,
          enabled: lockedReason == null,
          onTap: () => openChoices(
            context,
            isWide: isWide,
            title: row.title,
            control: control,
            onChosen: (index) => commands.choose(row.id, index),
          ),
        ),
      ),
    );
  }

  Widget _texts(
    List<String> facts, {
    required bool isWide,
    bool isSmall = false,
    String? lockedReason,
  }) => Padding(
    padding: const EdgeInsets.only(top: _aboveTitle),
    child: Column(
      crossAxisAlignment: .stretch,
      children: [
        MergeSemantics(
          child: Column(
            crossAxisAlignment: .stretch,
            children: [
              SettingsRowTitle(row.title, searched: searched, isSmall: isSmall),
              if (facts.isNotEmpty)
                SettingsRowNote(
                  facts.join(isWide ? RowWords.betweenFacts : ' · '),
                  searched: searched,
                ),
            ],
          ),
        ),
        if (lockedReason != null) ReasonLine(lockedReason),
      ],
    ),
  );

  Widget _beside(Widget texts, Widget? control) => ButtonsBesideTexts(
    place: const (
      leastTexts: 130,
      gap: 12,
      textsEnd: 0,
      belowTexts: 6,
      isInMiddle: false,
    ),
    texts: texts,
    buttons: [?control],
  );

  /// An action that has nothing to show is its button.
  Widget _action(String? subtitle, {required bool isRunning}) => ConstrainedBox(
    constraints: _room,
    child: Column(
      crossAxisAlignment: .start,
      children: [
        Button(
          label: row.title,
          isBusy: isRunning,
          onTap: () => commands.press(row.id),
        ),
        if (subtitle != null) SettingsRowNote(subtitle, searched: searched),
      ],
    ),
  );

  /// On a compact layout the link of the value is a row of its own.
  Widget _value(ValueControl control, {required bool isWide}) {
    final link = control.link;
    final value = SettingsValueRow(
      row,
      control,
      subtitle: _subtitle(isWide: isWide),
      searched: searched,
      link: link == null || !isWide
          ? null
          : Button(
              key: settingsRowKey(link.id),
              label: link.title,
              kind: .textOnly,
              sign: .forward,
              onTap: () => commands.press(link.id),
            ),
    );
    if (link == null || isWide) return value;
    return Column(
      crossAxisAlignment: .stretch,
      spacing: 4,
      children: [
        value,
        SettingsRowView(link, commands: commands, searched: searched),
      ],
    );
  }
}

const _aboveTitle = 2.0;

/// 'Change', on a wide layout in a frame.
class _ChangeButton extends StatelessWidget {
  const _ChangeButton(
    this.title, {
    required this.isWide,
    this.enabled = true,
    this.isBusy = false,
    required this.onTap,
  });

  final String title;
  final bool isWide;
  final bool enabled;
  final bool isBusy;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => ConstrainedBox(
    constraints: BoxConstraints(minWidth: isWide ? 118 : 0),
    child: Button(
      label: 'Change',
      spokenLabel: 'Change $title',
      kind: isWide ? .outlined : .textOnly,
      sign: isWide ? null : .forward,
      enabled: enabled,
      isBusy: isBusy,
      onTap: onTap,
    ),
  );
}
