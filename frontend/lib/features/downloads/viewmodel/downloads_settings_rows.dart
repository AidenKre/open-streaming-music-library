import 'package:frontend/features/settings/settings_viewmodel.dart';
import 'package:riverpod/riverpod.dart';

/// The rows about the downloads in the Downloads section of the Settings page:
/// the room they take, which carries the link to their page, or that link alone
/// while there is no download.
final downloadsSettingsRowsProvider = Provider.autoDispose<List<SettingsRow>>(
  (ref) => throw UnimplementedError(),
);
