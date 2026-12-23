import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/sign.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/pressables.dart';

void main() {
  setUpAll(loadAppFonts);

  testWidgets('a sign looks the same where it has less room than it needs', (
    tester,
  ) async {
    for (final sign in OsmlSign.values) {
      await showPressables(tester, [Sign(sign, label: 'A sign')]);
      final painted = await paintedBounds(tester);

      await showPressables(tester, [
        SizedBox.square(dimension: 6, child: Sign(sign, label: 'A sign')),
      ]);

      expect(await paintedBounds(tester), painted, reason: sign.name);
      expect(tester.takeException(), isNull);
    }
  });
}
