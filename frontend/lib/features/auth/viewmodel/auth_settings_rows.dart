import 'package:frontend/features/settings/settings_viewmodel.dart';
import 'package:riverpod/riverpod.dart';

final authServerRowsProvider = Provider.autoDispose<List<SettingsRow>>(
  (ref) => throw UnimplementedError(),
);

final authResetRowsProvider = Provider.autoDispose<List<SettingsRow>>(
  (ref) => throw UnimplementedError(),
);
