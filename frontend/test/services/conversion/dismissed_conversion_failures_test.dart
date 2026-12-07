import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:frontend/services/conversion/dismissed_conversion_failures.dart';

void main() {
  test('dismissed failures are kept under one SharedPreferences key and read '
      'back', () async {
    SharedPreferences.setMockInitialValues({});
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final dismissed = container.read(dismissedConversionFailuresProvider);

    await dismissed.add(3);
    await dismissed.add(5);

    expect(await dismissed.read(), {3, 5});
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getStringList(dismissedConversionFailuresKey), ['3', '5']);
  });
}
