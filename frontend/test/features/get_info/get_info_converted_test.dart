// A form that is open while the server converts a track of its page.
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/library_scope.dart';

import '../../helpers/edit_outbox_harness.dart';
import '../../helpers/short_timers.dart';
import 'get_info_harness.dart';

void main() {
  test(
    'a title typed while the track was converted is saved without a question',
    withoutShortWaits(() async {
      final h = await GetInfoHarness.create();
      await h.edit({'title': 'Mine'});
      h.server.convert('a');
      await h.syncFromServer();

      await h.save();
      expect(await h.told(1), ['Saved']);
      expect(h.server.valuesOf('title')['a'], 'Mine');
      expect(h.server.conflicts, 0);
    }),
  );

  for (final (CollectionScope opened, key) in const [
    (firstAlbum, 'genre'),
    (theBand, 'artist'),
  ]) {
    test(
      'the $key typed for all tracks while one was converted is saved without '
      'a question',
      withoutShortWaits(() async {
        final h = await GetInfoCollectionHarness.create(opened);
        await h.edit({key: 'Mine'});
        h.server.convert('a');
        await h.syncFromServer();

        await h.save();
        expect(await h.told(1), ['Saved']);
        expect(h.server.valuesOf(key)['a'], 'Mine');
        expect(h.server.conflicts, 0);
      }),
    );
  }
}
