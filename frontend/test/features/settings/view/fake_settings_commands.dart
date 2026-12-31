import 'package:frontend/features/settings/settings_viewmodel.dart';

/// Records what the views of the Settings page report.
class FakeSettingsCommands implements SettingsCommands {
  final calls = <String>[];

  @override
  void search(String text) => calls.add('search "$text"');

  @override
  void toggle(String rowId) => calls.add('toggle $rowId');

  @override
  void choose(String rowId, int index) => calls.add('choose $rowId $index');

  @override
  void press(String rowId) => calls.add('press $rowId');
}
