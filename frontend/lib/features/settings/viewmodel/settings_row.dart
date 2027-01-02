import 'package:flutter/foundation.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/services/app_settings.dart';

/// The parts of the Settings page, in display order.
enum SettingsSection {
  playback('Playback'),
  downloads('Downloads'),
  home('Home'),
  appearance('Appearance'),
  syncAndStorage('Sync & storage'),
  libraryTools('Library tools'),
  serverAndAccount('Server & account'),
  about('About');

  const SettingsSection(this.title);

  final String title;
}

/// One row of the Settings page as it is now. The provider that makes a row
/// watches what the row depends on and makes a new one when that changes, or
/// leaves it out while the page has none.
@immutable
sealed class SettingsRow {
  const SettingsRow({
    required this.title,
    this.subtitle,
    this.compactSubtitle,
    this.keywords = const [],
  });

  /// Its own on the whole page, and the same for as long as the row is there.
  String get id;

  final String title;
  final String? subtitle;

  /// Said in place of [subtitle] on a compact layout, where that would not end
  /// before the control; null when it does.
  final String? compactSubtitle;

  /// Words that a search finds the row by, beside its title, its subtitles and
  /// the name of its section.
  final List<String> keywords;
}

/// Shows and changes a [Setting].
sealed class DeviceSettingRow<T extends Object> extends SettingsRow {
  const DeviceSettingRow(
    this.setting, {
    required super.title,
    super.subtitle,
    super.compactSubtitle,
    super.keywords,
    this.lockedReason,
  });

  final Setting<T> setting;

  /// Why the setting cannot be changed now; null when it can.
  final String? lockedReason;

  @override
  String get id => setting.key;
}

final class SwitchRow extends DeviceSettingRow<bool> {
  const SwitchRow(
    super.setting, {
    required super.title,
    super.subtitle,
    super.compactSubtitle,
    super.keywords,
    super.lockedReason,
    this.forcedValue,
    this.standsOutWhenOn = false,
  }) : assert(
         forcedValue == null || lockedReason != null,
         'A row says why it does not show what is stored.',
       );

  /// What holds in place of the stored value while the row is locked; null when
  /// the stored one does.
  final bool? forcedValue;

  /// Whether the row is marked while it is on, as it holds the whole app still.
  final bool standsOutWhenOn;
}

/// Offers [values] in their order, each under the label [labelOf] gives it.
final class ChoiceRow<T extends Object> extends DeviceSettingRow<T> {
  const ChoiceRow(
    super.setting, {
    required super.title,
    super.subtitle,
    super.compactSubtitle,
    super.keywords,
    super.lockedReason,
    required this.values,
    required String Function(T value) labelOf,
  }) : _labelOf = labelOf;

  final List<T> values;
  final String Function(T value) _labelOf;

  List<String> get labels => [for (final value in values) _labelOf(value)];
}

/// Opens [destination].
final class LinkRow extends SettingsRow {
  const LinkRow({
    required this.id,
    required super.title,
    super.subtitle,
    super.compactSubtitle,
    super.keywords,
    this.label,
    required this.destination,
  });

  @override
  final String id;

  /// What the link says in place of 'Open', such as 'Details' where it leads to
  /// more about what the row itself tells.
  final String? label;
  final Destination destination;
}

/// Does something when it is pressed.
final class ActionRow extends SettingsRow {
  const ActionRow({
    required this.id,
    required super.title,
    super.subtitle,
    super.compactSubtitle,
    super.keywords,
    this.label,
    this.value,
    this.isRunning = false,
    this.lockedReason,
    this.failure,
    required this.onPressed,
  });

  @override
  final String id;

  /// What the button beside the title says, such as 'Clear'. Without one it is
  /// 'Change' beside a [value], and else the title itself is the button.
  final String? label;

  /// What the action changes, as it is now; null when it is not known or there
  /// is no such thing.
  final String? value;

  /// While it runs or is locked, a press does nothing.
  final bool isRunning;

  /// Why it cannot be done now; null when it can.
  final String? lockedReason;

  /// That it did not go well the last time, as a sentence; null when it did, or
  /// was not done.
  final String? failure;
  final void Function() onPressed;
}

/// Something to read.
final class ValueRow extends SettingsRow {
  const ValueRow({
    required this.id,
    required super.title,
    super.subtitle,
    super.compactSubtitle,
    super.keywords,
    required this.value,
    this.share,
    this.link,
  }) : assert(share == null || (share >= 0 && share <= 1), 'not a share');

  @override
  final String id;

  /// Null: not known.
  final String? value;

  /// How much of a whole the value is, from 0 to 1; null when that is not known
  /// or it is no part of one.
  final double? share;

  /// Leads to more about the value; null for none. On a wide layout it stands
  /// at the end of the row, else as a row of its own below.
  final LinkRow? link;
}

/// The server this device is signed in to, and whether it is reached.
final class ServerRow extends SettingsRow {
  const ServerRow({
    required this.id,
    required super.title,
    super.keywords,
    required this.address,
    required this.isOnline,
  });

  @override
  final String id;

  /// What a person knows the server by; null when it is not known.
  final String? address;
  final bool isOnline;
}
