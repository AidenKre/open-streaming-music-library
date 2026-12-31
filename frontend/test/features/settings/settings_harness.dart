import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:frontend/features/settings/settings_viewmodel.dart';
import 'package:frontend/features/settings/viewmodel/appearance_rows.dart';
import 'package:frontend/features/settings/viewmodel/sync_and_storage_rows.dart';
import 'package:frontend/models/app/library_tool.dart';
import 'package:frontend/services/library_tools.dart';
import 'package:frontend/services/settings_service.dart';

import '../../helpers/activity_fakes.dart';
import '../../helpers/logged_failures.dart';
import '../../helpers/test_container.dart';
import 'sync_and_storage_sources.dart';

/// One call of [SettingsNotifier.set] that is out until the test ends it.
class SettingWrite {
  SettingWrite._(this.setting, this.value);

  final Setting<Object> setting;
  final Object value;
  final _end = Completer<void>();

  void succeed() => _end.complete();

  void refuse() => _end.completeError(StateError('not saved'));
}

/// Settings whose writes wait for the test.
class HeldSettings extends SettingsNotifier {
  HeldSettings(this._loaded);

  final FutureOr<AppSettings> _loaded;

  /// Every write so far, oldest first.
  final writes = <SettingWrite>[];

  @override
  Future<AppSettings> build() async => _loaded;

  @override
  Future<void> set<T extends Object>(Setting<T> setting, T value) async {
    final write = SettingWrite._(setting, value);
    writes.add(write);
    await write._end.future;
    state = AsyncData(state.requireValue.withValue(setting, value));
  }
}

/// The Settings page's view model over [HeldSettings] and the rows of a
/// made-up feature. The server offers no library tool unless [tools] says so,
/// and the page has its own rows of Appearance only when [ownAppearance], and
/// those of Sync & storage only with [sync], which they are made from.
/// [contributed] stands for the rows of the made-up feature where it is given.
class SettingsHarness {
  SettingsHarness({
    Map<SettingsSection, List<SettingsRow>> rows = const {},
    List<LibraryTool> tools = const [],
    FutureOr<AppSettings> settings = const AppSettings(),
    bool ownAppearance = false,
    SyncAndStorageSources? sync,
    Override? contributed,
    List<Override> overrides = const [],
  }) : settings = HeldSettings(settings) {
    container = testContainer(
      overrides: [
        settingsProvider.overrideWith(() => this.settings),
        libraryToolsProvider.overrideWithValue(tools),
        contributed ??
            contributedSettingsRowsProvider.overrideWith(
              (ref) => ref.watch(_rows),
            ),
        if (!ownAppearance) appearanceRowsProvider.overrideWithValue(const []),
        if (sync == null)
          syncAndStorageRowsProvider.overrideWith(
            (ref) => ref.watch(_rows)[SettingsSection.syncAndStorage] ?? [],
          ),
        ...?sync?.overrides,
        failures.override,
        ...overrides,
      ],
    );
    container.read(_rows.notifier).set(rows);
    view = container.listen(settingsStateProvider, (_, _) {});
  }

  final HeldSettings settings;
  final failures = LoggedFailures();
  final _rows = testValue<Map<SettingsSection, List<SettingsRow>>>(const {});
  late final ProviderContainer container;

  /// Whoever shows the page, until a test closes it.
  late final ProviderSubscription<SettingsState> view;

  /// What the made-up feature adds to the page.
  set rows(Map<SettingsSection, List<SettingsRow>> value) =>
      container.read(_rows.notifier).set(value);

  SettingsState get state => view.read();

  SettingsCommands get commands => container.read(settingsCommandsProvider);

  List<SettingsRowState> get shownRows => [
    for (final section in state.sections) ...section.rows,
  ];

  List<String> get shownTitles => [for (final row in shownRows) row.title];

  RowControl controlOf(String rowId) =>
      shownRows.singleWhere((row) => row.id == rowId).control;

  bool? isOn(Setting<bool> setting) =>
      (controlOf(setting.key) as SwitchControl).isOn;

  int? chosenIndex(Setting<Object> setting) =>
      (controlOf(setting.key) as ChoiceControl).chosenIndex;

  /// Waits until the settings are loaded.
  Future<void> load() => container.read(settingsProvider.future);
}
