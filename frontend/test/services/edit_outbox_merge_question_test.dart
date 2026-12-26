// The rename of an artist that turns out to be a merge nobody agreed to: it is
// not saved, and asks the person.
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/models/artist_merge_preview.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/models/metadata_edit.dart';
import 'package:frontend/services/artist_merge_preview.dart';
import 'package:frontend/services/edit_outbox.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/edit_outbox_harness.dart';
import '../helpers/edit_server.dart';
import '../helpers/library_seed.dart';
import '../helpers/test_database.dart';

const _nonetAsks =
    'Another artist is now called Nonet. Renaming would merge the two.';
const _quintetAsks =
    'Another artist is now called Quintet. Renaming would merge the two.';

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));
  _knownArtistTests();
  _waitingPreviewTests();
  _unknownArtistTests();
  _agreedTests();
  _conflictTests();
  _laterEditTests();
  _ownNameTests();
  _propertyTests();
}

/// A track of artist [id], who is called [name].
SeedTrack _trackOf(int id, String name, {String uuid = 'x'}) => SeedTrack(
  uuid: uuid,
  title: 'Nine',
  artistId: id,
  artist: name,
  albumId: 50 + id,
  album: 'Album of $id',
);

/// An app that is offline and has the library of [server].
Future<EditOutboxHarness> _offlineApp(EditServer server) async {
  final h = await EditOutboxHarness.onServer(testDatabase(), server);
  await h.sync();
  h.offline = true;
  return h;
}

Future<void> _goOnline(EditOutboxHarness h) async {
  h.offline = false;
  await h.sync();
  await h.outbox.flush();
}

/// The merges the app told the server to expect, one per request.
List<Object?> _expected(EditServer server) => [
  for (final body in server.batches) body['expected_merge_artist_id'],
];

Future<void> _expectAsks(
  EditOutboxHarness h,
  String batchId,
  String question,
) async {
  final entry = await h.batchEntry(batchId);
  expect((entry.status, entry.rejectionReason), ('conflicted', question));
  h.container.listen(editQuestionsProvider, (_, _) {});
  expect(await h.container.read(editQuestionsProvider.future), [question]);
}

void _knownArtistTests() {
  for (final agrees in [true, false]) {
    test('a rename made offline to a name that an artist of the next sync has '
        'is not sent and asks; the person '
        '${agrees ? 'merges the two' : 'discards it'}', () async {
      final server = EditServer();
      final h = await _offlineApp(server);
      final id = await h.rename(theBand, 'nonet');
      server.add(_trackOf(3, 'Nonet'));

      await _goOnline(h);
      expect(server.batches, isEmpty);
      await _expectAsks(h, id, _nonetAsks);
      await h.outbox.flush();
      expect(server.batches, isEmpty);

      final entry = (await h.batchEntry(id)).id;
      if (agrees) {
        h.offline = true;
        await h.outbox.resolveKeepMine(entry);
        expect(await h.waitingSentences(), isEmpty);
        await _goOnline(h);
        expect(_expected(server), [3]);
        expect(server.merges, [(id: id, into: 3)]);
      } else {
        await h.outbox.resolveTakeServer(entry);
        expect(server.batches, isEmpty);
        expect(await h.artists(), {3: 'Nonet', 7: 'The Band'});
        expect(await h.shown('a', 'artist'), 'The Band');
      }
      expect(await h.entries(), isEmpty);
    });
  }
}

void _waitingPreviewTests() {
  group('a rename that asks', () {
    test('lists both artists and gives the numbers of the merge until the '
        'person agrees', () async {
      final server = EditServer();
      final h = await _offlineApp(server);
      final id = await h.rename(theBand, 'nonet');
      server
        ..add(placedTrack('x', (3, 'Nonet'), (53, 'Evening')))
        ..add(placedTrack('n', (7, 'The Band'), (3, 'Morning')));
      await _goOnline(h);
      final entry = (await h.batchEntry(id)).id;
      final previews = h.container.read(artistMergePreviewsProvider);

      expect(await h.artists(), {3: 'Nonet', 7: 'The Band'});
      expect(
        await previews.readWaiting(entry),
        ArtistMergePreview(
          into: const ArtistScope(artistId: 3),
          intoName: 'Nonet',
          changedTracks: 5, // its own a, b, c, s, and n that came since
          movedAlbums: 2,
          movedSingles: 1,
          tracksAfterwards: 6,
          renamedAlbums: const [
            RenamedAlbum(
              albumId: 2,
              oldName: 'Evening',
              newName: 'Evening (The Band)',
            ),
          ],
        ),
      );

      h.offline = true;
      await h.outbox.resolveKeepMine(entry);
      expect(await h.artists(), {3: 'Nonet'});
      expect(await previews.readWaiting(entry), isNull);
    });
  });
}

void _unknownArtistTests() {
  for (final inBackground in [false, true]) {
    test('a rename to the name of an artist only the server knows changes '
        'nothing there and asks; agreed to, it is saved once '
        '(${inBackground ? 'refused later' : 'refused at once'})', () async {
      final server = EditServer();
      final h = await EditOutboxHarness.onServer(testDatabase(), server);
      await h.sync();
      server.add(_trackOf(3, 'Nonet'));
      final before = server.valuesOf('artist');
      final running = inBackground ? server.acceptOnce() : null;

      final id = await h.rename(theBand, 'nonet');
      await h.outbox.flush();
      if (running != null) {
        running.save();
        await h.outbox.sendBatches();
      }
      expect(_expected(server), [null]);
      expect(server.saved, isEmpty);
      expect(server.valuesOf('artist'), before);
      await _expectAsks(h, id, _nonetAsks);

      await h.outbox.resolveKeepMine((await h.batchEntry(id)).id);
      await h.outbox.flush();
      expect(_expected(server), [null, 3]);
      expect(server.merges, [(id: id, into: 3)]);
      expect(await h.entries(), isEmpty);
    });
  }

  test('a rename that the server refuses as a merge is not asked about while '
      'the library cannot be read, and is sent again', () async {
    final server = EditServer();
    final h = await EditOutboxHarness.onServer(testDatabase(), server);
    await h.sync();
    server.add(_trackOf(3, 'Nonet'));
    final changes = server.http.onChanges;
    server.http.onChanges = (_) => throw httpDown;

    final id = await h.rename(theBand, 'Nonet');
    await h.outbox.flush();
    expect(server.batches, hasLength(1));
    final entry = await h.batchEntry(id);
    expect((entry.status, entry.rejectionReason), ('pending', null));

    server.http.onChanges = changes;
    await _goOnline(h);
    await _expectAsks(h, id, _nonetAsks);
    expect(server.saved, isEmpty);
  });
}

void _agreedTests() {
  test('a rename whose answer was lost is sent again as it was, and asks only '
      'once the server refuses it', () async {
    final server = EditServer()..loseAnswerOnce(saved: false);
    final h = await EditOutboxHarness.onServer(testDatabase(), server);
    await h.sync();
    final id = await h.rename(theBand, 'Nonet');
    await h.outbox.flush();
    server.add(_trackOf(3, 'Nonet'));

    await _goOnline(h);
    expect(server.batches, hasLength(2));
    expect(server.batches.last, server.batches.first);
    await _expectAsks(h, id, _nonetAsks);
  });

  test('a merge agreed to before going offline is sent without asking '
      'again', () async {
    final server = EditServer()..add(_trackOf(4, 'Quintet', uuid: 'q'));
    final h = await _offlineApp(server);
    final id = await h.rename(theBand, 'quintet');

    await _goOnline(h);
    expect(_expected(server), [4]);
    expect(server.merges, [(id: id, into: 4)]);
    expect(await h.entries(), isEmpty);
  });

  for (final isSynced in [true, false]) {
    test('a merge that would now be with another artist than the one agreed to '
        'asks, and is sent once the person agrees (that artist is '
        '${isSynced ? 'synced' : 'known only to the server'})', () async {
      final server = EditServer()..add(_trackOf(4, 'Quintet', uuid: 'q'));
      final h = await _offlineApp(server);
      final id = await h.rename(theBand, 'Quintet');
      server
        ..change('q', {'artist': 'Sextet', 'album_artist': 'Sextet'})
        ..add(_trackOf(3, 'Quintet'));

      h.offline = false;
      if (isSynced) await h.sync();
      await h.outbox.flush();
      expect(_expected(server), isSynced ? isEmpty : [4]);
      expect(server.saved, isEmpty);
      await _expectAsks(h, id, _quintetAsks);

      await h.outbox.resolveKeepMine((await h.batchEntry(id)).id);
      expect(_expected(server).last, 3);
      expect(server.merges, [(id: id, into: 3)]);
      expect(await h.entries(), isEmpty);
    });
  }
}

void _conflictTests() {
  test('a merge agreed to stays agreed when the person keeps it after a newer '
      'version of a track', () async {
    final server = EditServer()..add(_trackOf(4, 'Quintet', uuid: 'q'));
    final h = await _offlineApp(server);
    final id = await h.rename(theBand, 'Quintet');
    server.change('b', {'genre': 'Jazz'});

    await _goOnline(h);
    final entry = await h.batchEntry(id);
    expect((entry.status, entry.rejectionReason), ('conflicted', null));

    await h.outbox.resolveKeepMine(entry.id);
    expect(_expected(server), [4, 4]);
    expect(server.merges, [(id: id, into: 4)]);
    expect(await h.entries(), isEmpty);
  });
}

void _laterEditTests() {
  test('a rename that asks does not keep a later edit of another artist from '
      'being saved', () async {
    final server = EditServer()
      ..add(_trackOf(4, 'Quintet', uuid: 'q'))
      ..add(_trackOf(5, 'Trio', uuid: 'v'));
    final h = await EditOutboxHarness.onServer(testDatabase(), server);
    await h.sync();
    final rename = await h.outbox.enqueueArtistRename(
      theBand,
      'Quintet',
      mergeWith: null,
      writeMode: EditWriteMode.dbOnly,
    );
    final later = await h.editAll(
      const ArtistScope(artistId: 5),
      ['v'],
      {'genre': 'Jazz'},
      revisions: {'v': server.tracks['v']!.revision},
    );

    // Once: a second pass would send what the first one left.
    await h.outbox.flush();
    await _expectAsks(h, rename!, _quintetAsks);
    expect(server.saved, [later]);
  });
}

void _ownNameTests() {
  test("a name that differs from the artist's own only in case and spaces is "
      'sent as a plain rename and asks nothing', () async {
    final server = EditServer();
    final h = await _offlineApp(server);
    final id = await h.rename(theBand, '  THE band ');

    await _goOnline(h);
    expect(_expected(server), [null]);
    expect(server.saved, [id]);
    expect(server.merges, isEmpty);
    expect(await h.entries(), isEmpty);
    expect(await h.shown('a', 'artist'), 'THE band');
  });
}

/// Renames here and on the server, with syncs, lost answers and the person's
/// answers in between.
void _propertyTests() {
  for (var seed = 0; seed < 8; seed++) {
    test('the server saves no merge that the person did not agree to, and each '
        'edit ends (run $seed)', () async {
      final server = EditServer()
        ..add(_trackOf(4, 'Quintet', uuid: 'q'))
        ..add(_trackOf(5, 'Trio', uuid: 'v'));
      final run = _RandomRun(server, await _offlineApp(server), Random(seed));
      for (var step = 0; step < 25; step++) {
        await run.step();
        await run.noteQuestions();
        run.expectOnlyAgreed('step $step');
      }

      final h = run.h;
      for (var i = 0; i < 40 && (await h.entries()).isNotEmpty; i++) {
        await _goOnline(h);
        await run.answerAll(agrees: () => true);
      }
      run.expectOnlyAgreed('the end');
      expect(run.hasAsked, isTrue);
      expect(await h.entries(), isEmpty);
    });
  }
}

class _RandomRun {
  _RandomRun(this.server, this.h, this.random);

  static const _names = ['The Band', 'quintet', 'Quintet', 'Octet', 'Nonet'];

  final EditServer server;
  final EditOutboxHarness h;
  final Random random;

  /// The artist the person last agreed to merge with, per batch.
  final _agreed = <String, int?>{};

  /// Whether a rename asked at all. Another device can make the merge before
  /// the person answers, and the question goes.
  bool hasAsked = false;

  Future<void> noteQuestions() async => hasAsked |= (await h.entries()).any(
    (entry) => entry.askedMergeArtistId != null,
  );

  T _pick<T>(Iterable<T> from) => from.elementAt(random.nextInt(from.length));

  Future<void> step() async {
    switch (random.nextInt(8)) {
      case 0 || 1:
        await _rename();
      case 2:
        final name = _pick(_names);
        server.change(_pick(server.tracks.keys), {
          'artist': name,
          'album_artist': name,
        });
      case 3:
        server.loseAnswerOnce(saved: random.nextBool());
        await _goOnline(h);
      case 4:
        await _goOnline(h);
      case 5 || 6:
        await _addArtistOfAQueuedName();
      case _:
        h.offline = false;
        await answerAll(agrees: random.nextBool);
    }
    h.offline = true;
  }

  /// Another device adds an artist with the name that a queued rename gives,
  /// when the server has none.
  Future<void> _addArtistOfAQueuedName() async {
    final taken = server.valuesOf('album_artist').values.map(_keyOf).toSet();
    final free = [
      for (final entry in await h.entries())
        if (entry.newArtistName case final name?
            when !taken.contains(_keyOf(name)))
          name,
    ];
    if (free.isEmpty) return;
    final id = 200 + server.tracks.length;
    server.add(_trackOf(id, _pick(free), uuid: 'n$id'));
  }

  static String? _keyOf(Object? name) => (name as String?)?.toLowerCase();

  Future<void> _rename() async {
    final id = _pick((await h.artists()).keys);
    if ((await h.db.tracksNamingArtist(id)).isEmpty) return;
    final batch = await h.rename(ArtistScope(artistId: id), _pick(_names));
    _agreed[batch] = (await h.batchEntry(batch)).agreedMergeArtistId;
  }

  Future<void> answerAll({required bool Function() agrees}) async {
    for (final entry in await h.entries()) {
      switch (entry.status) {
        case PendingEditStatus.rejected:
          await h.outbox.dismissRejected(entry.id);
        case PendingEditStatus.conflicted when agrees():
          final asked = entry.askedMergeArtistId;
          if (asked != null) {
            _agreed[entry.batchId!] = asked;
            hasAsked = true;
          }
          await h.outbox.resolveKeepMine(entry.id);
        case PendingEditStatus.conflicted:
          await h.outbox.resolveTakeServer(entry.id);
      }
    }
  }

  void expectOnlyAgreed(String after) {
    for (final (:id, :into) in server.merges) {
      expect(into, _agreed[id], reason: after);
    }
  }
}
