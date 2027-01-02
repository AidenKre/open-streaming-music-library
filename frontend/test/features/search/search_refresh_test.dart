// The refresh of Search while its sync is under way.
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/held_sync_refresh.dart';
import '../../helpers/short_timers.dart';
import 'search_harness.dart';

void main() {
  _heldSyncTests();
}

void _heldSyncTests() {
  for (final (how, end) in syncEnds) {
    test(
      'a refresh of Search is over once its sync has ended $how, and a '
      'second press starts none',
      withoutShortWaits(() async {
        final h = await SearchHarness.create();
        await h.search('moth');
        await expectRefreshLastsAsItsSync(
          h.commands.pressRefresh,
          end,
          container: h.container,
          sync: h.sync,
          session: h.session,
        );
      }),
    );
  }
}
