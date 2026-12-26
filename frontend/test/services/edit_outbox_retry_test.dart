// What the outbox sends again by itself after a batch could not be saved, and
// the edits of single tracks that a waiting batch does not hold back.
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/models/metadata_edit.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/edit_outbox_harness.dart';
import '../helpers/edit_server.dart';
import '../helpers/test_database.dart';
import '../helpers/upload_manager_harness.dart' show ManualTimers;

typedef _App = ({
  AppDatabase db,
  EditServer server,
  ManualTimers timers,
  EditOutboxHarness h,
});

Future<_App> _app() async {
  final db = testDatabase();
  final server = EditServer();
  final timers = ManualTimers();
  final h = await EditOutboxHarness.onServer(db, server, timers: timers);
  return (db: db, server: server, timers: timers, h: h);
}

void main() {
  late _App app;
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    app = await _app();
  });

  _busyTests(() => app);
  _faultTests(() => app);
  _unansweredTests(() => app);
  _lostAnswerTests(() => app);
  _movedTrackTests(() => app);
}

typedef _Get = _App Function();

Future<void> _emptied(AppDatabase db) =>
    db.select(db.pendingEdits).watch().firstWhere((entries) => entries.isEmpty);

void _busyTests(_Get get) {
  group('a batch the server did not take', () {
    test('batches a busy server did not take are sent again together after the '
        'wait it asked for', () async {
      final (:db, :server, :timers, :h) = get();
      final first = await h.editAll(firstAlbum, ['b', 'a'], {'genre': 'Jazz'});
      final second = await h.editAll(otherAlbum, ['c'], {'genre': 'Rock'});
      server
        ..answerOnce(busyFor(45))
        ..answerOnce(busyFor(45));
      await h.outbox.flush();
      expect(server.saved, isEmpty);
      expect(timers.active.single.duration, const Duration(seconds: 45));

      final sent = _emptied(db);
      timers.fire();
      await sent;
      expect(server.saved, [first, second]);
    });

    test('a batch the server has forgotten is sent again by itself', () async {
      final (:db, :server, :timers, :h) = get();
      final id = await h.editAll(firstAlbum, ['b', 'a'], {'genre': 'Jazz'});
      server.acceptOnce();
      final asked = timers.nextStart;
      await h.outbox.flush();
      await asked;

      server.statusAnswers.add(batchNotFound);
      final sent = _emptied(db);
      timers.fire();
      await sent;
      expect(server.batches, hasLength(2));
      expect(server.saved, [id]);
    });
  });
}

const ServerAnswer _fault = (500, {'detail': 'Internal Server Error'});

void _faultTests(_Get get) {
  group('a batch the server met a fault of its own with', () {
    test('a batch answered with a 500 is not sent again by itself', () async {
      final (db: _, :server, :timers, :h) = get();
      for (var i = 0; i < 6; i++) {
        server.answerOnce(_fault);
      }
      await h.editAll(
        firstAlbum,
        ['b', 'a'],
        {'genre': 'Jazz'},
        mode: EditWriteMode.dbAndMaster,
      );
      await h.outbox.flush();
      for (var round = 0; round < 5 && timers.active.isNotEmpty; round++) {
        final next = timers.nextStart;
        timers.fire();
        await next;
      }

      expect(server.batches, hasLength(1));
      expect(timers.active, isEmpty);
    });

    test('a batch whose save in the background ended with a 500 is not sent '
        'again by itself', () async {
      final (:db, :server, :timers, :h) = get();
      await h.editAll(
        firstAlbum,
        ['b', 'a'],
        {'genre': 'Jazz'},
        mode: EditWriteMode.dbAndMaster,
      );
      final background = server.acceptOnce();
      final asked = timers.nextStart;
      await h.outbox.flush();
      await asked;

      background.refuse(_fault);
      final ended = db
          .select(db.pendingEdits)
          .watch()
          .firstWhere((entries) => entries.single.status != 'sent');
      timers.fire();
      await ended;

      expect(server.batches, hasLength(1));
      expect(timers.active, isEmpty);
    });

    test('a 503 without a wait is sent again by itself only when the server '
        'does not say to stop trying', () async {
      final (:db, :server, :timers, :h) = get();
      final id = await h.editAll(firstAlbum, ['b', 'a'], {'genre': 'Jazz'});
      server.answerOnce(folderUnusable);
      await h.outbox.flush();
      expect(timers.active, isEmpty);

      server.answerOnce(serverBusy);
      await h.outbox.retry((await h.entries()).single.id);
      expect(timers.active, hasLength(1));

      final sent = _emptied(db);
      timers.fire();
      await sent;
      expect(server.saved, [id]);
    });
  });
}

void _unansweredTests(_Get get) {
  group('a batch that could not be looked at', () {
    test('a batch that a proxy did not pass on is sent again by '
        'itself', () async {
      final (:db, :server, :timers, :h) = get();
      final id = await h.editAll(firstAlbum, ['b', 'a'], {'genre': 'Jazz'});
      server.answerOnce((502, {'detail': 'Bad gateway'}));
      await h.outbox.flush();

      final sent = _emptied(db);
      timers.fire();
      await sent;
      expect(server.saved, [id]);
    });

    test('a batch whose newer tracks a busy server did not give is sent again '
        'after the wait it asked for', () async {
      final (:db, :server, :timers, :h) = get();
      final id = await h.editAll(firstAlbum, ['b', 'a'], {'genre': 'Jazz'});
      server.convert('b');
      final read = server.http.onGetTrack;
      server.http.onGetTrack = (_) => busyFor(45);
      await h.outbox.flush();
      expect(timers.active.single.duration, const Duration(seconds: 45));

      server.http.onGetTrack = read;
      final sent = _emptied(db);
      timers.fire();
      await sent;
      expect(server.saved, [id]);
      expect(server.http.requestsMatching('POST /tracks/lookup'), hasLength(2));
    });

    // What keeps the library from being read passes: a busy server for the
    // one, a lost connection for the other.
    for (final (name, answer, isConnectionLost) in [
      (_needingTheLibrary[0].$1, _needingTheLibrary[0].$2, false),
      (_needingTheLibrary[1].$1, _needingTheLibrary[1].$2, true),
    ]) {
      test('a batch $name while the library cannot be read for now is sent '
          'again', () async {
        final (:db, :server, :timers, :h) = get();
        final id = await _queueNeedingTheLibrary(get(), answer);
        final read = server.http.onChanges;
        server.http.changesStatus = 503;
        if (isConnectionLost) server.http.onChanges = (_) => throw httpDown;
        await h.outbox.flush();
        expect(server.saved, isNot(contains(id)));

        server.http.changesStatus = 200;
        server.http.onChanges = read;
        final sent = _emptied(db);
        timers.fire();
        await sent;
        expect(server.saved, contains(id));
      });
    }

    for (final (name, answer) in _needingTheLibrary) {
      test('a batch $name while the library cannot be read for good waits for '
          'the next sync', () async {
        final (:db, :server, :timers, :h) = get();
        final id = await _queueNeedingTheLibrary(get(), answer);
        server.http.changesStatus = 500;
        await h.outbox.flush();
        expect(timers.active, isEmpty);

        server.http.changesStatus = 200;
        final sent = _emptied(db);
        await h.sync();
        await sent;
        expect(server.saved, contains(id));
      });
    }
  });
}

/// The batches that need the library to be read before they go on: what they
/// are, and what refuses them.
const _needingTheLibrary = <(String, ServerAnswer?)>[
  ('outdated', null),
  ('refused as gone', (404, {'detail': 'Album not found'})),
];

/// A batch of [firstAlbum] that is outdated, or that [answer] refuses; its id.
Future<String> _queueNeedingTheLibrary(_App app, ServerAnswer? answer) async {
  final (db: _, :server, timers: _, :h) = app;
  h.offline = true;
  if (answer == null) await h.editTrack('a', {'album': 'Away'});
  final id = await h.editAll(firstAlbum, ['b', 'a'], {'genre': 'Jazz'});
  h.offline = false;
  if (answer != null) server.answerOnce(answer);
  return id;
}

void _lostAnswerTests(_Get get) {
  group('a batch without an answer', () {
    test(
      'a batch whose request got no answer is sent again, after a longer wait '
      'each time, and no more once the outbox is closed',
      () async {
        final (:db, :server, :timers, :h) = get();
        final id = await h.editAll(firstAlbum, ['b', 'a'], {'genre': 'Jazz'});
        server.loseAnswerOnce(saved: false);
        await h.outbox.flush();
        final first = timers.active.single.duration;

        server.loseAnswerOnce(saved: false);
        final again = timers.nextStart;
        timers.fire();
        await again;
        expect(timers.active.single.duration, greaterThan(first));
        expect(server.saved, isEmpty);

        final sent = _emptied(db);
        timers.fire();
        await sent;
        expect(server.saved, [id]);

        server.loseAnswerOnce(saved: false);
        await h.editAll(otherAlbum, ['c'], {'genre': 'Rock'});
        await h.outbox.flush();
        // The wait starts over after a batch was saved.
        expect(
          timers.active.single.duration,
          lessThan(const Duration(seconds: 2)),
        );
        await h.outbox.dispose();
        expect(timers.active, isEmpty);
      },
    );
  });
}

void _movedTrackTests(_Get get) {
  group('a waiting batch', () {
    test('the edit of a track that left a batch is sent although the batch '
        'waits for an answer of the person', () async {
      final (:db, :server, timers: _, :h) = get();
      h.offline = true;
      await h.editTrack('a', {'album': 'Away'});
      final batch = await h.editAll(firstAlbum, ['b', 'a'], {'genre': 'Jazz'});
      server.change('b', {'genre': 'Theirs'});
      h.offline = false;

      await h.outbox.flush();

      expect(server.valuesOf('genre')['a'], 'Jazz');
      expect([for (final e in await h.entries()) e.batchId], [batch]);
    });
  });
}
