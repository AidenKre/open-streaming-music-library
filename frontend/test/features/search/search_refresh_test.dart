// The refresh of Search while its sync is under way.
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/app/sync_line.dart';

import '../../helpers/short_timers.dart';
import 'search_harness.dart';

void main() {
  _heldSyncTests();
}

void _heldSyncTests() {
  for (final (how, end) in <(String, void Function(Completer<SyncLine?>))>[
    ('well', (sync) => sync.complete(const NoSyncLine())),
    ('with a failure', (sync) => sync.complete(const SyncFailedLine())),
    ('with an error', (sync) => sync.completeError(StateError('no server'))),
  ]) {
    test(
      'a refresh of Search is over once its sync has ended $how, and a '
      'second press starts none',
      withoutShortWaits(() async {
        final h = await SearchHarness.create();
        await h.search('moth');
        final ended = <String>[];
        final presses = [
          for (final press in ['first', 'second'])
            h.commands.pressRefresh().then((_) => ended.add(press)),
        ];
        await h.container.pump();
        expect(h.sync.userSyncs, hasLength(1));
        expect(ended, isEmpty);

        end(h.sync.userSyncs.single);
        await Future.wait(presses);
        expect(ended, ['first', 'second']);

        final next = h.commands.pressRefresh();
        expect(h.sync.userSyncs, hasLength(2));
        h.sync.userSyncs.last.complete(const NoSyncLine());
        await next;
      }),
    );
  }
}
