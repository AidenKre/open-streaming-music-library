import 'package:flutter/widgets.dart';
import 'package:frontend/features/settings/settings_viewmodel.dart';
import 'package:frontend/features/settings/view/matched_text.dart';
import 'package:frontend/features/settings/view/settings_choices.dart';
import 'package:frontend/ui/common/buttons_beside_texts.dart';
import 'package:frontend/ui/common/row_words.dart';
import 'package:frontend/ui/design/button.dart';
import 'package:frontend/ui/design/layout.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/progress_bar.dart';
import 'package:frontend/ui/design/reason_line.dart';
import 'package:frontend/ui/design/switch.dart';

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

  /// The least height, as that of a row with a button.
  static const _room = BoxConstraints(minHeight: 50);

  @override
  Widget build(BuildContext context) => OsmlLayoutBuilder(
    builder: (_, layout) => _rowIn(isWide: layout.atLeast(.wide)),
  );

  Widget _rowIn({required bool isWide}) {
    final SettingsRowState(:id, :title, :subtitle, :control) = row;
    switch (control) {
      case SwitchControl(:final isOn, :final lockedReason):
        return _beside(
          _texts([?subtitle], isWide: isWide, lockedReason: lockedReason),
          isOn == null
              ? null
              : _InSwitchPlace(
                  child: Switch(
                    label: title,
                    isOn: isOn,
                    enabled: lockedReason == null,
                    onChanged: (_) => commands.toggle(id),
                  ),
                ),
        );
      case ChoiceControl():
        return _choice(control, isWide: isWide);
      case LinkControl():
        return _beside(
          _texts([?subtitle], isWide: isWide, isSmall: true),
          Button(
            label: 'Open',
            spokenLabel: 'Open $title',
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
        return _action(isRunning: isRunning);
      case ValueControl(:final value, :final share):
        return _value(value, share);
    }
  }

  Widget _choice(ChoiceControl control, {required bool isWide}) {
    final ChoiceControl(:labels, :chosenIndex, :lockedReason) = control;
    final chosen = chosenIndex == null ? null : labels[chosenIndex];
    return _beside(
      _texts(
        [?chosen, ?row.subtitle],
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
              _Title(row.title, searched: searched, isSmall: isSmall),
              if (facts.isNotEmpty)
                _Note(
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
  Widget _action({required bool isRunning}) => ConstrainedBox(
    constraints: _room,
    child: Column(
      crossAxisAlignment: .start,
      children: [
        Button(
          label: row.title,
          isBusy: isRunning,
          onTap: () => commands.press(row.id),
        ),
        if (row.subtitle case final subtitle?)
          _Note(subtitle, searched: searched),
      ],
    ),
  );

  Widget _value(String? value, double? share) => Container(
    constraints: _room,
    padding: EdgeInsets.only(top: share == null ? _aboveTitle : _aboveShared),
    child: Column(
      crossAxisAlignment: .stretch,
      children: [
        MergeSemantics(
          child: Wrap(
            alignment: .spaceBetween,
            crossAxisAlignment: .end,
            spacing: 12,
            children: [
              _Title(row.title, searched: searched),
              if (value != null) _Value(value),
            ],
          ),
        ),
        if (share != null) ...[
          const SizedBox(height: 5),
          ProgressBar(label: row.title, value: share, look: .typed),
          const SizedBox(height: 4),
        ],
        if (row.subtitle case final subtitle?)
          _Note(subtitle, searched: searched),
      ],
    ),
  );
}

const _aboveTitle = 2.0;

/// Above the title of a value with a bar.
const _aboveShared = 4.0;

/// Holds a switch as far from the right end of a row as the others. Its target
/// is a little higher than a button beside the texts of a row.
class _InSwitchPlace extends StatelessWidget {
  const _InSwitchPlace({required this.child});

  final Widget child;

  static const _right = 11.0;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(right: _right),
    child: OverflowBox(
      fit: .deferToChild,
      minHeight: 0,
      maxHeight: double.infinity,
      child: child,
    ),
  );
}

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

class _Title extends StatelessWidget {
  const _Title(this.title, {required this.searched, this.isSmall = false});

  final String title;
  final String searched;
  final bool isSmall;

  @override
  Widget build(BuildContext context) => MatchedText(
    title,
    searched: searched,
    style: context.osml
        .type(isSmall ? .body : .title)
        .copyWith(
          color: context.osml.color(.text),
          fontWeight: FontWeight.w600,
        ),
  );
}

class _Note extends StatelessWidget {
  const _Note(this.note, {required this.searched});

  final String note;
  final String searched;

  @override
  Widget build(BuildContext context) => MatchedText(
    note,
    searched: searched,
    style: context.osml
        .type(.detail)
        .copyWith(color: context.osml.color(.textMuted)),
  );
}

class _Value extends StatelessWidget {
  const _Value(this.value);

  final String value;

  @override
  Widget build(BuildContext context) => Text(
    value,
    style: context.osml.type(.body).copyWith(color: context.osml.color(.text)),
  );
}
