import 'dart:async';

import 'package:flutter_test/flutter_test.dart';

import 'album_harness.dart';

void main() {
  _heldSyncTests();
}

void _heldSyncTests() {
  for (final (how, end) in <(String, void Function(Completer<void>))>[
    ('well', (sync) => sync.complete()),
    ('with an error', (sync) => sync.completeError(StateError('no server'))),
  ]) {
    test('a refresh is over once its sync has ended $how; until then every '
        'press waits for that one', () async {
      final h = await AlbumHarness.create();
      await h.open();
      final ended = <String>[];
      for (final press in ['first', 'second']) {
        unawaited(h.commands().pressRefresh().then((_) => ended.add(press)));
      }
      await pumpEventQueue();
      expect(h.sync.userSyncs, hasLength(1));
      expect(ended, isEmpty);

      end(h.sync.userSyncs.single);
      await pumpEventQueue();
      expect(ended, ['first', 'second']);

      unawaited(h.commands().pressRefresh());
      expect(h.sync.userSyncs, hasLength(2));
      h.sync.userSyncs.last.complete();
      await pumpEventQueue();
    });
  }
}
