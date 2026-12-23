import 'package:frontend/features/settings/viewmodel/settings_row.dart';
import 'package:riverpod/riverpod.dart';

/// Every row of each section in display order, also those not available.
final settingsRowsProvider =
    Provider.autoDispose<Map<SettingsSection, List<SettingsRow>>>(
      (ref) => throw UnimplementedError(),
    );
