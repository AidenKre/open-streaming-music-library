// A deletion job read from the server keeps the title, artist and album the
// server copied when it accepted the job, so Deletion history can name a
// track that is no longer on this device. A name the server did not send
// stays null (unknown, never an empty string).
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/delete_jobs_harness.dart';

void main() {
  late DeleteJobsHarness h;
  setUp(() async {
    h = await DeleteJobsHarness.create();
    await h.verify();
  });
  tearDown(() => h.dispose());

  Map<String, dynamic> named(
    String uuid, {
    String? title,
    String? artist,
    String? album,
  }) => {
    ...deletionItemJson(uuid, status: 'deleted', tombstoneRevision: 5),
    'title': title,
    'artist': artist,
    'album': album,
  };

  test(
    'a job known only from the server keeps the names of its items',
    () async {
      h.api.serverJobs['op-1'] = deletionJobJson('op-1', [
        named('a', title: 'Song', artist: 'Artist', album: 'Album'),
        named('b', title: 'Only a title'),
        deletionItemJson('c', status: 'deleted', tombstoneRevision: 6),
      ], status: 'succeeded');

      h.manager.follow('op-1');
      await h.settlePass();

      final items = h.job('op-1')!.items;
      expect(items[0].serverTitle, 'Song');
      expect(items[0].serverArtist, 'Artist');
      expect(items[0].serverAlbum, 'Album');
      expect(items[1].serverTitle, 'Only a title');
      expect(items[1].serverArtist, isNull);
      expect(items[1].serverAlbum, isNull);
      expect(items[2].serverTitle, isNull);
      expect(items[2].serverArtist, isNull);
      expect(items[2].serverAlbum, isNull);
    },
  );

  test(
    'the names of a job this device submitted come from the answer',
    () async {
      h.api.serverJobs['op-1'] = deletionJobJson('op-1', [
        named('a', title: 'Song', artist: 'Artist', album: 'Album'),
      ], status: 'succeeded');

      await h.submitAll([('a', 1)]);
      await h.settlePass();

      final item = h.job('op-1')!.items.single;
      expect(item.serverTitle, 'Song');
      expect(item.serverArtist, 'Artist');
      expect(item.serverAlbum, 'Album');
    },
  );
}
