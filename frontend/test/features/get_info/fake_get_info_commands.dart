import 'package:frontend/features/get_info/get_info_viewmodel.dart';

/// Records every command the page sends, for widget tests that override
/// `getInfoCommandsProvider`.
class FakeGetInfoCommands implements GetInfoCommands {
  final calls = <String>[];

  /// What [pressBack] answers.
  bool staysOnBack = false;

  @override
  void pressEdit() => calls.add('edit');

  @override
  void pressCancel() => calls.add('cancel');

  @override
  void changeTag(String key, Object? value) => calls.add('$key: $value');

  @override
  void setWritesFile({required bool writesFile}) =>
      calls.add('writes the file: $writesFile');

  @override
  void pressSave() => calls.add('save');

  @override
  void pressConvert() => calls.add('convert');

  @override
  bool pressBack() {
    calls.add('back');
    return staysOnBack;
  }
}
