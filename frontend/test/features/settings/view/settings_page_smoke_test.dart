import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/settings/settings.dart';
import 'package:frontend/features/settings/settings_viewmodel.dart';

import '../../../helpers/page_smoke.dart';
import 'settings_page_stage.dart';
import 'settings_samples.dart';

void main() {
  _smokeTests();
}

void _smokeTests() {
  testWidgets('the Settings page holds in each state, at every width and size '
      'of text', (tester) async {
    await smokePage<SettingsState>(
      tester,
      page: openSettings(),
      states: _states,
      statusOf: null,
      moreWidths: const [320, 1000],
      overridesFor: settingsFakes,
    );
  });
}

final _states = {
  'without a row': settingsState(const {}),
  'the whole list': approvedSettings(isWide: true),
  for (final MapEntry(key: name, value: rows) in rowKinds.entries)
    name: settingsState(rows),
  'every row found': settingsState(rowKinds['values']!, searchText: 'o'),
  'nothing found': settingsState(
    const {},
    searchText: 'a word that is longer than any setting has',
  ),
};
