import 'dart:async';
import 'dart:developer' as developer;

import 'package:collection/collection.dart';
import 'package:frontend/features/settings/viewmodel/settings_row.dart';
import 'package:frontend/features/settings/viewmodel/settings_rows.dart';
import 'package:frontend/features/settings/viewmodel/settings_state.dart';
import 'package:frontend/models/app/effects_queue.dart';
import 'package:frontend/models/app/toast_message.dart';
import 'package:frontend/models/app/view_model.dart';
import 'package:frontend/services/settings_service.dart';
import 'package:riverpod/riverpod.dart';

/// What the user can do on the Settings page. A row is named by its id; one
/// that is gone, or that does not take the command, does nothing.
abstract interface class SettingsCommands {
  /// Shows only the rows that [text] is found in; every row when it is blank.
  void search(String text);

  /// Turns the switch of a row over.
  void toggle(String rowId);

  /// Picks the value at [index] of a row's labels.
  void choose(String rowId, int index);

  /// Follows a row's link or runs its action.
  void press(String rowId);
}

class SettingsViewModel extends ViewModel<SettingsState>
    implements SettingsCommands {
  String _searchText = '';

  /// The values that are being stored. A row shows its own until the write
  /// ends.
  final _beingStored = <Setting<Object>, Object>{};

  @override
  SettingsState build() {
    final rows = ref.watch(settingsRowsProvider);
    final settings = ref.watch(settingsProvider);
    return SettingsState(
      searchText: _searchText,
      sections: [
        for (final MapEntry(key: section, value: rows) in rows.entries)
          if (rows.where((row) => _isShown(section, row)).toList()
              case final shown when shown.isNotEmpty)
            SettingsSectionState(section, [
              for (final row in shown) _stateOf(row, settings),
            ]),
      ],
      serverRows: [
        for (final row
            in rows[SettingsSection.serverAndAccount] ?? const <SettingsRow>[])
          _stateOf(row, settings),
      ],
    );
  }

  bool _isShown(SettingsSection section, SettingsRow row) {
    final wanted = _searchText.trim().toLowerCase();
    return [
      section.title,
      for (final SettingsRow(:title, :subtitle, :compactSubtitle, :keywords)
          in _withLink(row)) ...[
        title,
        ?subtitle,
        ?compactSubtitle,
        ...keywords,
      ],
    ].any((text) => text.toLowerCase().contains(wanted));
  }

  /// [row] and the link that it carries.
  static List<SettingsRow> _withLink(SettingsRow row) => [
    row,
    if (row case ValueRow(:final link?)) link,
  ];

  SettingsRowState _stateOf(
    SettingsRow row,
    AsyncValue<AppSettings> settings,
  ) => SettingsRowState(
    id: row.id,
    title: row.title,
    subtitle: row.subtitle,
    compactSubtitle: row.compactSubtitle,
    control: _controlOf(row, settings),
  );

  RowControl _controlOf(SettingsRow row, AsyncValue<AppSettings> settings) =>
      switch (row) {
        SwitchRow() => _switchOf(row, settings),
        ChoiceRow() => ChoiceControl(
          labels: row.labels,
          chosenIndex: _chosenIndexOf(row, settings),
          lockedReason: _lockedReasonOf(row, settings),
        ),
        LinkRow(:final label) => LinkControl(label: label),
        ActionRow() => ActionControl(
          label: row.label,
          value: row.value,
          isRunning: row.isRunning,
          lockedReason: row.lockedReason,
          failure: row.failure,
        ),
        ValueRow(:final value, :final share, :final link) => ValueControl(
          value: value,
          share: share,
          link: link == null ? null : _stateOf(link, settings),
        ),
      };

  SwitchControl _switchOf(SwitchRow row, AsyncValue<AppSettings> settings) {
    final isOn = row.forcedValue ?? _valueOf(row, settings);
    return SwitchControl(
      isOn: isOn,
      lockedReason: _lockedReasonOf(row, settings),
      standsOut: row.standsOutWhenOn && (isOn ?? false),
    );
  }

  /// The stored value, or the one being stored. Null until the settings are
  /// read.
  T? _valueOf<T extends Object>(
    DeviceSettingRow<T> row,
    AsyncValue<AppSettings> settings,
  ) => (_beingStored[row.setting] ?? settings.value?.get(row.setting)) as T?;

  int? _chosenIndexOf(ChoiceRow row, AsyncValue<AppSettings> settings) {
    final value = _valueOf(row, settings);
    final index = value == null ? -1 : row.values.indexOf(value);
    return index == -1 ? null : index;
  }

  String? _lockedReasonOf(
    DeviceSettingRow row,
    AsyncValue<AppSettings> settings,
  ) =>
      row.lockedReason ??
      (settings.hasError && !settings.hasValue
          ? settingsUnreadableMessage
          : null);

  @override
  void search(String text) {
    _searchText = text;
    ref.invalidateSelf();
  }

  @override
  void toggle(String rowId) {
    final row = _rowOf<SwitchRow>(rowId);
    if (row == null) return;
    final isOn = _valueOf(row, ref.read(settingsProvider));
    if (isOn != null) _change(row, !isOn);
  }

  @override
  void choose(String rowId, int index) {
    final row = _rowOf<ChoiceRow>(rowId);
    if (row != null) _change(row, row.values[index]);
  }

  @override
  void press(String rowId) {
    switch (_rowOf<SettingsRow>(rowId)) {
      case LinkRow(:final destination):
        ref.read(effectsCommandsProvider).open(destination);
      case ActionRow(isRunning: false, lockedReason: null, :final onPressed):
        onPressed();
      case ActionRow() || DeviceSettingRow() || ValueRow() || null:
        break;
    }
  }

  R? _rowOf<R extends SettingsRow>(String id) => ref
      .read(settingsRowsProvider)
      .values
      .flattened
      .expand(_withLink)
      .whereType<R>()
      .firstWhereOrNull((row) => row.id == id);

  /// Does nothing while the row is locked, the settings are not read or an
  /// earlier change of the same setting is being stored.
  void _change(DeviceSettingRow row, Object value) {
    if (row.lockedReason != null ||
        !ref.read(settingsProvider).hasValue ||
        _beingStored.containsKey(row.setting)) {
      return;
    }
    unawaited(_store(row.setting, value));
  }

  Future<void> _store(Setting<Object> setting, Object value) async {
    // Also told when the page is closed by then.
    final effects = ref.read(effectsCommandsProvider);
    _beingStored[setting] = value;
    ref.invalidateSelf();
    try {
      await ref.read(settingsProvider.notifier).set(setting, value);
    } catch (error) {
      developer.log(
        '${setting.name} not saved: ${error.runtimeType}',
        name: 'SettingsViewModel',
      );
      effects.showToast(const ToastMessage(settingNotSavedMessage));
    }
    _beingStored.remove(setting);
    if (ref.mounted) ref.invalidateSelf();
  }
}

final settingsStateProvider =
    NotifierProvider.autoDispose<SettingsViewModel, SettingsState>(
      SettingsViewModel.new,
    );

final settingsCommandsProvider = Provider.autoDispose<SettingsCommands>(
  (ref) => ref.watch(settingsStateProvider.notifier),
);
