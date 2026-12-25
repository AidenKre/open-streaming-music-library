import 'package:frontend/features/settings/settings_viewmodel.dart';
import 'package:riverpod/riverpod.dart';

/// The rows of Sync & storage in display order, those of other features among
/// them.
final syncAndStorageRowsProvider = Provider.autoDispose<List<SettingsRow>>(
  (ref) => throw UnimplementedError(),
);
