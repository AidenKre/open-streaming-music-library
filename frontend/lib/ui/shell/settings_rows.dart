import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:frontend/features/settings/settings_viewmodel.dart';

/// The rows that features add to the Settings page: for each section the row
/// providers of those features, in display order.
final Override settingsRowsOverride = contributedSettingsRowsProvider
    .overrideWith((ref) => const {});
