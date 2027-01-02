// The refresh of the page while its sync is under way.
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/held_sync_refresh.dart';
import 'recently_added_harness.dart';

void main() {
  _heldSyncTests();
}

void _heldSyncTests() {
  for (final (how, end) in syncEnds) {
    test('a refresh is over once its sync has ended $how, and a '
        'second press starts none', () async {
      final h = await RecentlyAddedHarness.create();
      await h.open();
      await expectRefreshLastsAsItsSync(
        h.commands().pressRefresh,
        end,
        container: h.container,
        sync: h.sync,
        session: h.session,
      );
    });
  }
}
