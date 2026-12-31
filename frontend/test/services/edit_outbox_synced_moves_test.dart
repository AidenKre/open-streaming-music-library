// An edit that moves tracks to another artist or album: the app reads the
// library again by itself, so they are listed in their new place.
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/edit_outbox_harness.dart';
import '../helpers/edit_server.dart';
import '../helpers/test_database.dart';
import '../helpers/upload_manager_harness.dart' show ManualTimers;

void main() {
  late EditServer server;
  late EditOutboxHarness h;
  late ManualTimers timers;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    server = EditServer();
    timers = ManualTimers();
    h = await EditOutboxHarness.onServer(
      testDatabase(),
      server,
      timers: timers,
    );
    await h.sync();
    await h.outbox.sendBatches();
    server.http.requests.clear();
  });

  _savedTests(() => h, () => server);
  _laterAnswerTests(() => h, () => server, () => timers);
  _restartTests(() => h, () => server);
  _quietTests(() => h, () => server);
  _failedSyncTests(() => h, () => server);
}

typedef _App = EditOutboxHarness Function();
typedef _Server = EditServer Function();

const _move = {'artist': 'Quintet', 'album_artist': 'Quintet', 'album': 'Dawn'};

/// The track 'a' is listed alone under a new artist and album.
Future<void> _expectTrackMoved(EditOutboxHarness h) async {
  final catalog = await h.catalog();
  expect(catalog['artists'], {7: 'The Band', 100: 'Quintet'});
  expect(catalog['albums'], containsPair(101, 'Dawn by Quintet'));
  expect(catalog['albums'], containsPair(3, 'Morning by The Band'));
  expect(
    catalog['tracks'],
    containsPair('a', '100/101 Quintet, Quintet, Dawn'),
  );
}

/// The whole first album is listed under a new artist and keeps its row.
Future<void> _expectAlbumMoved(EditOutboxHarness h) async {
  final catalog = await h.catalog();
  expect(catalog['artists'], {7: 'The Band', 100: 'Quintet'});
  expect(catalog['albums'], containsPair(3, 'Dawn by Quintet'));
  expect(
    catalog['tracks'],
    allOf(
      containsPair('a', '100/3 Quintet, Quintet, Dawn'),
      containsPair('b', '100/3 Quintet, Quintet, Dawn'),
    ),
  );
}

/// Completes when a sync has brought the artist 'Quintet'.
Future<void> _newArtistListed(EditOutboxHarness h) => h.db
    .select(h.db.artists)
    .watch()
    .firstWhere((rows) => rows.any((a) => a.name == 'Quintet'));

void _savedTests(_App app, _Server server) {
  group('a saved move is listed without a sync by hand', () {
    test('of one track', () async {
      final h = app();
      await h.editTrack('a', _move);

      await h.outbox.flush();

      expect(server().http.requests, ['PATCH /tracks/a', 'GET /changes']);
      await _expectTrackMoved(h);
    });

    test('of a whole album', () async {
      final h = app();
      await h.editAll(firstAlbum, ['b', 'a'], _move);

      await h.outbox.flush();

      expect(server().http.requests, [
        'POST /tracks/batch-edit',
        'GET /changes',
      ]);
      await _expectAlbumMoved(h);
    });
  });
}

void _laterAnswerTests(
  _App app,
  _Server server,
  ManualTimers Function() timers,
) {
  group('a move that is saved later is listed too', () {
    test('when the server saves it in the background', () async {
      final h = app();
      final background = server().acceptOnce();
      await h.editAll(firstAlbum, ['b', 'a'], _move);
      final asked = timers().nextStart;
      await h.outbox.flush();
      await asked;
      final listed = _newArtistListed(h);

      background.save();
      timers().fire();
      await listed;

      expect(server().http.requestsMatching('GET /changes'), hasLength(1));
      await _expectAlbumMoved(h);
    });

    test('when it was made offline and is sent after the sync of the '
        'reconnect', () async {
      final h = app();
      h.offline = true;
      await h.editAll(firstAlbum, ['b', 'a'], _move);
      h.offline = false;
      final listed = _newArtistListed(h);

      await h.sync();
      await listed;

      expect(server().http.requests, [
        'GET /changes',
        'POST /tracks/batch-edit',
        'GET /changes',
      ]);
      await _expectAlbumMoved(h);
    });
  });
}

void _restartTests(_App app, _Server server) {
  group('the app closed before it has read a saved move', () {
    test('reads it when the next start sends what waits', () async {
      final h = app();
      server().http.changesStatus = 403;
      await h.editTrack('a', _move);
      await h.outbox.flush();
      expect((await h.catalog())['artists'], {7: 'The Band'});
      server().http.changesStatus = 200;
      final next = EditOutboxHarness.online(h.db, server());

      await next.outbox.sendBatches();

      await _expectTrackMoved(next);
    });
  });
}

void _quietTests(_App app, _Server server) {
  group('only an edit that can move a track is followed by a sync', () {
    test('and edits of a title or a genre are not', () async {
      final h = app();
      await h.editTrack('a', {'title': 'New'});
      await h.outbox.flush();
      await h.editAll(otherAlbum, ['c'], {'genre': 'Jazz'});
      await h.outbox.flush();
      expect(server().http.requests, [
        'PATCH /tracks/a',
        'POST /tracks/batch-edit',
      ]);

      await h.editTrack('b', {'album': 'Dawn'});
      await h.outbox.flush();

      expect(server().http.requests.skip(2), [
        'PATCH /tracks/b',
        'GET /changes',
      ]);
    });
  });
}

void _failedSyncTests(_App app, _Server server) {
  group('a sync for a saved move that fails', () {
    test('is made again only by a later send, until one reads the '
        'move', () async {
      final h = EditOutboxHarness.counted(app().db, server());
      List<String> reads() => server().http.requestsMatching('GET /changes');
      server().http.changesStatus = 403;
      await h.editTrack('a', _move);

      await h.outbox.flush();
      expect(reads(), hasLength(1));
      expect((h.outbox as CountedOutbox).sends, 0);

      await h.outbox.flush();
      expect(reads(), hasLength(2));

      server().http.changesStatus = 200;
      await h.outbox.flush();
      await h.outbox.flush();
      expect(reads(), hasLength(3));
      expect((h.outbox as CountedOutbox).sends, 0);
      await _expectTrackMoved(h);
    });
  });
}
