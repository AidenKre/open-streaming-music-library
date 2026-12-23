import 'package:frontend/features/settings/viewmodel/settings_state.dart';
import 'package:frontend/models/app/view_model.dart';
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
  @override
  SettingsState build() => throw UnimplementedError();

  @override
  void search(String text) => throw UnimplementedError();

  @override
  void toggle(String rowId) => throw UnimplementedError();

  @override
  void choose(String rowId, int index) => throw UnimplementedError();

  @override
  void press(String rowId) => throw UnimplementedError();
}

final settingsStateProvider =
    NotifierProvider.autoDispose<SettingsViewModel, SettingsState>(
      SettingsViewModel.new,
    );

final settingsCommandsProvider = Provider.autoDispose<SettingsCommands>(
  (ref) => ref.watch(settingsStateProvider.notifier),
);
