import 'dart:async';

import 'package:flutter_test/flutter_test.dart';

import 'album_harness.dart';

void main() {
  _heldSyncTests();
}

void _heldSyncTests() {
  test('a refresh is over once its sync has ended well; until then every '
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

    h.sync.userSyncs.single.complete();
    await pumpEventQueue();
    expect(ended, ['first', 'second']);

    unawaited(h.commands().pressRefresh());
    expect(h.sync.userSyncs, hasLength(2));
    h.sync.userSyncs.last.complete();
    await pumpEventQueue();
  });
}
