import 'package:frontend/features/settings/settings_viewmodel.dart';
import 'package:riverpod/riverpod.dart';

/// The rows of Appearance in display order, those of other features first.
final appearanceRowsProvider = Provider.autoDispose<List<SettingsRow>>(
  (ref) => throw UnimplementedError(),
);
