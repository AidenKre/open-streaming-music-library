// An edit that is open while the tracks of the page go to another album or
// artist.
import 'package:drift/drift.dart' show Value;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/models/library_scope.dart';

import '../../helpers/edit_outbox_harness.dart';
import '../../helpers/edit_server.dart';
import '../../helpers/library_seed.dart';
import '../../helpers/short_timers.dart';
import 'get_info_harness.dart';

String _ended(String name) =>
    'The tracks are now under "$name", so your changes were not saved.';

void main() {
  test(
    'an edit ends and says so once when a sync puts the tracks under another '
    'album or artist, and nothing of it is sent there',
    withoutShortWaits(() async {
      for (final (opened, typed, uuids, name) in const [
        (firstAlbum, {'genre': 'Jazz'}, ['a', 'b'], 'Night'),
        (theBand, {'artist': 'Trio'}, ['a', 'b', 'c', 's'], 'Quintet'),
      ]) {
        final h = await GetInfoCollectionHarness.create(
          opened,
          otherTracks: [
            placedTrack('q', (5, 'Quintet'), (30, 'Night')),
            placedTrack('r', (5, 'Quintet'), (30, 'Night')),
          ],
        );
        await h.edit(typed);
        await h.db.transaction(() async {
          for (final uuid in uuids) {
            await h.writeMetadata(
              uuid,
              TrackmetadataCompanion(
                artistId: const Value(5),
                albumId: opened is AlbumScope
                    ? const Value(30)
                    : const Value.absent(),
              ),
            );
          }
        });
        final state = await h.shows((state) => state.title == name);
        expect(state.isEditing, isFalse);
        expect(state.edit.isNotEmpty, isFalse);
        expect(await h.told(1), [_ended(name)]);
        h.commands.pressSave();
        expect(h.messages, [_ended(name)]);
        expect(await h.queued(), isEmpty);
        expect(h.server.batches, isEmpty);
      }
    }),
  );

  test(
    'an edit of the artist of a merge that the server then refuses ends, and '
    'nothing of it is queued for the artist from before',
    withoutShortWaits(() async {
      final h = await GetInfoCollectionHarness.create(
        theBand,
        otherTracks: [placedTrack('q', (5, 'Quintet'), (30, 'Night'))],
      );
      final held = h.server.holdOnce();
      await h.edit({'artist': 'Quintet'});
      await h.save();
      await h.agree();
      await h.shows((state) => state.title == 'Quintet');
      h.commands.pressEdit();
      h.type({'artist': 'Trio'});
      expect(h.state.isEditing, isTrue);
      held.release(nameInUse);
      final state = await h.shows((state) => state.title == 'The Band');
      expect(state.isEditing, isFalse);
      expect(await h.told(2), contains(_ended('The Band')));
      h.commands.pressSave();
      // Only the refused merge is left, which waits to be answered.
      expect((await h.queued()).single.newArtistName, 'Quintet');
      expect(h.server.batches, hasLength(1));
    }),
  );

  test(
    'a save that waits for an answer keeps its artist, and after a no the '
    'edit ends',
    withoutShortWaits(() async {
      final h = await GetInfoCollectionHarness.create(
        theBand,
        otherTracks: [placedTrack('q', (5, 'Quintet'), (30, 'Night'))],
      );
      await h.edit({'artist': 'Quintet'});
      await h.save();
      await h.db.transaction(() async {
        for (final uuid in const ['a', 'b', 'c', 's']) {
          await h.writeMetadata(
            uuid,
            const TrackmetadataCompanion(artistId: Value(5)),
          );
        }
      });
      await h.shows((state) => state.facts?.trackCount == 5);
      expect(h.state.isEditing, isTrue);
      expect(h.messages, isEmpty);
      h.answer(yes: false);
      await h.shows((state) => !state.isEditing);
      expect(await h.told(1), [_ended('Quintet')]);
      expect(await h.queued(), isEmpty);
    }),
  );
}
