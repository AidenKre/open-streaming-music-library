// What the outbox sends again by itself after a batch could not be saved, and
// the edits of single tracks that a waiting batch does not hold back.
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';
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
