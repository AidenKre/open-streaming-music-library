import 'package:frontend/features/settings/viewmodel/settings_row.dart';
import 'package:frontend/models/app/value_equal.dart';

/// The Settings page as a view draws it.
final class SettingsState extends ValueEqual {
  SettingsState({
    required this.searchText,
    required List<SettingsSectionState> sections,
    required List<SettingsRowState> serverRows,
  }) : sections = List.unmodifiable(sections),
       serverRows = List.unmodifiable(serverRows);

  /// As the user typed it.
  final String searchText;

  /// The sections with a row that the search finds, in display order.
  final List<SettingsSectionState> sections;

  /// Every row of Server & account, whatever is searched for.
  final List<SettingsRowState> serverRows;

  @override
  List<Object?> get fields => [searchText, sections, serverRows];
}

final class SettingsSectionState extends ValueEqual {
  SettingsSectionState(this.section, List<SettingsRowState> rows)
    : rows = List.unmodifiable(rows);

  final SettingsSection section;

  /// Never empty.
  final List<SettingsRowState> rows;

  @override
  List<Object?> get fields => [section, rows];
}

final class SettingsRowState extends ValueEqual {
  const SettingsRowState({
    required this.id,
    required this.title,
    this.subtitle,
    this.compactSubtitle,
    required this.control,
  });

  /// What the commands call the row.
  final String id;
  final String title;
  final String? subtitle;

  /// Said in place of [subtitle] on a compact layout; null when that says the
  /// same.
  final String? compactSubtitle;
  final RowControl control;

  @override
  List<Object?> get fields => [id, title, subtitle, compactSubtitle, control];
}

/// What a row shows beside its title, and which command it takes.
sealed class RowControl extends ValueEqual {
  const RowControl();
}

/// Takes `toggle`.
final class SwitchControl extends RowControl {
  const SwitchControl({
    required this.isOn,
    this.lockedReason,
    this.standsOut = false,
  });

  /// Null: not known.
  final bool? isOn;

  /// Why it cannot be changed now; null when it can.
  final String? lockedReason;

  /// Whether the row is marked.
  final bool standsOut;

  @override
  List<Object?> get fields => [isOn, lockedReason, standsOut];
}

/// Takes `choose`.
final class ChoiceControl extends RowControl {
  ChoiceControl({
    required List<String> labels,
    required this.chosenIndex,
    this.lockedReason,
  }) : labels = List.unmodifiable(labels);

  final List<String> labels;

  /// The place in [labels]; null when it is not known or not one of them.
  final int? chosenIndex;

  /// Why it cannot be changed now; null when it can.
  final String? lockedReason;

  @override
  List<Object?> get fields => [labels, chosenIndex, lockedReason];
}

/// Takes `press`, which opens another page.
final class LinkControl extends RowControl {
  const LinkControl({this.label});

  /// What the link says in place of 'Open'; null when it says that.
  final String? label;

  @override
  List<Object?> get fields => [label];
}

/// Takes `press`, but not while it runs or is locked.
final class ActionControl extends RowControl {
  const ActionControl({
    this.label,
    this.value,
    this.isRunning = false,
    this.lockedReason,
    this.failure,
  });

  /// What the button beside the title says. Without one it is 'Change' beside a
  /// [value], and else the title itself is the button.
  final String? label;

  /// Null: there is none to show.
  final String? value;
  final bool isRunning;

  /// Why it cannot be done now; null when it can.
  final String? lockedReason;

  /// That it did not go well the last time, as a sentence; null for none.
  final String? failure;

  @override
  List<Object?> get fields => [label, value, isRunning, lockedReason, failure];
}

/// Takes no command itself. Its [link] is a row that takes `press`.
final class ValueControl extends RowControl {
  const ValueControl({required this.value, this.share, this.link});

  /// Null: not known.
  final String? value;

  /// From 0 to 1; null when there is none to show.
  final double? share;

  /// The row that leads to more about the value, with a [LinkControl]; null for
  /// none. A wide layout has it at the right end of the value's own row, by its
  /// title.
  final SettingsRowState? link;

  @override
  List<Object?> get fields => [value, share, link];
}

final class ServerControl extends RowControl {
  const ServerControl({required this.address, required this.isOnline});

  final String? address;
  final bool isOnline;

  @override
  List<Object?> get fields => [address, isOnline];
}
