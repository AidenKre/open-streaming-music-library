// Edits of whole albums and artists that the server saves in the background:
// when the app asks about one, and what the answer does with it.
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/models/metadata_edit.dart';
import 'package:frontend/services/batch_edit_follower.dart';
import 'package:frontend/services/clock.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/edit_outbox_harness.dart';
import '../helpers/edit_server.dart';
import '../helpers/fake_clock.dart';
import '../helpers/library_seed.dart';
import '../helpers/test_database.dart';
import '../helpers/upload_manager_harness.dart' show ManualTimers;

void main() {
  late _Rig rig;
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    rig = await _Rig.create();
  });

  _askTests(() => rig);
  _savedTests(() => rig);
  _refusedTests(() => rig);
  _recordedRefusalTests(() => rig);
  _failedQuestionTests(() => rig);
  _unreadTests(() => rig);
  _proxyTests(() => rig);
  _filesTests(() => rig);
  _filesIntervalTests(() => rig);
  _filesDueTests(() => rig);
  _filesNameTests(() => rig);
  _propertyTests(() => rig);
}

/// An app and a server that saves batches in the background, and the app's
/// time between two questions.
class _Rig {
  _Rig._(this.db, this.server);

  static Future<_Rig> create() async {
    final rig = _Rig._(testDatabase(), EditServer());
    rig.app = await EditOutboxHarness.onServer(
      rig.db,
      rig.server,
      timers: rig.timers,
      overrides: [clockProvider.overrideWithValue(rig.clock)],
    );
    return rig;
  }

  final AppDatabase db;
  final EditServer server;
  final clock = FakeClock();
  late ManualTimers timers = _ClockTimers(clock);
  late EditOutboxHarness app;

  FollowedBatchEdits get told => app.container.read(followedBatchEditsProvider);

  /// Queues [firstAlbum]'s edit, and the server takes it for the background
  /// and is asked about it once.
  Future<(String, BackgroundBatch)> sendAccepted() async {
    final id = await app.editAll(
      firstAlbum,
      ['b', 'a'],
      {'album': 'Sunrise', 'genre': 'Jazz'},
      mode: EditWriteMode.dbAndMaster,
    );
    final background = server.acceptOnce();
    final asked = timers.nextStart;
    await app.outbox.flush();
    await asked;
    return (id, background);
  }

  /// The time until the next question passes, and the app has its answer,
  /// which is not the last one it needs.
  Future<void> askAgain() async {
    final asked = timers.nextStart;
    timers.fire();
    await asked;
  }

  /// The time until the next question passes, and its answer ends the batch.
  Future<void> askToTheEnd() async {
    final ended = db
        .select(db.pendingEdits)
        .watch()
        .firstWhere((entries) => entries.every((e) => e.status != 'sent'));
    timers.fire();
    await ended;
  }

  /// The app goes offline while the server answers the next question.
  void goOfflineDuringTheNextQuestion() {
    final answer = server.http.onBatchEditStatus;
    server.http.onBatchEditStatus = (id) {
      app.offline = true;
      return answer(id);
    };
  }

  /// The app is stopped and started again.
  Future<void> restart() async {
    await app.outbox.dispose();
    timers = _ClockTimers(clock);
    app = EditOutboxHarness.online(
      db,
      server,
      timers: timers,
      overrides: [clockProvider.overrideWithValue(clock)],
    );
  }
}

/// Timers that move [clock] on by their wait as they fire.
class _ClockTimers extends ManualTimers {
  _ClockTimers(this.clock);

  final FakeClock clock;

  @override
  void fire([Duration? d]) {
    for (final timer in active) {
      if (d != null && timer.duration != d) continue;
      clock.advance(timer.duration);
      timer.fire();
    }
  }
}

typedef _GetRig = _Rig Function();

/// A batch that is saved, with [filesLeft] files still to write.
Future<String> _saveWithFiles(_Rig rig, int filesLeft) async {
  final (id, background) = await rig.sendAccepted();
  background.save(filesLeft: filesLeft);
  await rig.askAgain();
  return id;
}

void _askTests(_GetRig get) {
  group('a batch the server saves in the background', () {
    test('is asked about by its id until it has ended, and not after '
        'that', () async {
      final rig = get();
      final (id, background) = await rig.sendAccepted();
      expect(rig.server.asked, [id]);
      expect((await rig.app.batchEntry(id)).status, 'sent');

      background.prepare(1, of: 4);
      await rig.askAgain();
      expect(rig.told.progress, {id: 0.25});

      background.save();
      await rig.askToTheEnd();
      await rig.app.outbox.sendBatches();
      expect(rig.server.asked, [id, id, id]);
      expect(await rig.app.entries(), isEmpty);
      expect(rig.told, FollowedBatchEdits());
      expect(rig.timers.active, isEmpty);
      expect(rig.server.batches, hasLength(1));
    });

    test('is not asked about offline, and is again once the server is '
        'back', () async {
      final rig = get();
      final (_, background) = await rig.sendAccepted();
      background.prepare(1, of: 2);
      rig.app.offline = true;
      rig.timers.fire();
      await rig.app.outbox.sendBatches();
      rig.app.offline = false;
      expect(rig.server.asked, hasLength(1));
      expect(rig.timers.active, isEmpty);

      final asked = rig.timers.nextStart;
      await rig.app.sync();
      await asked;
      expect(rig.server.asked, hasLength(2));
      expect(rig.told.progress.values, [0.5]);
    });

    test('is not asked about when the app went offline during the question '
        'about another one', () async {
      final rig = get();
      final (first, _) = await rig.sendAccepted();
      await rig.app.editAll(otherAlbum, ['c'], {'genre': 'Rock'});
      rig.server.acceptOnce();
      final both = rig.timers.nextStart;
      await rig.app.outbox.flush();
      await both;
      final before = rig.server.asked.length;

      rig.goOfflineDuringTheNextQuestion();
      await rig.askAgain();
      expect(rig.server.asked.skip(before), [first]);
    });

    test('is asked about after a restart of the app, and not sent '
        'again', () async {
      final rig = get();
      final (id, background) = await rig.sendAccepted();
      await rig.restart();
      expect(rig.told.progress, isEmpty);
      background.prepare(3, of: 4);

      final asked = rig.timers.nextStart;
      await rig.app.sync();
      await asked;
      expect(rig.told.progress, {id: 0.75});

      background.save();
      await rig.askToTheEnd();
      expect(rig.server.batches, hasLength(1));
      expect(await rig.app.entries(), isEmpty);
    });

    test('keeps its values through a sync, counts as no waiting edit, and '
        'holds back a later edit of its tracks', () async {
      final rig = get();
      final (_, background) = await rig.sendAccepted();
      await rig.app.editTrack('a', {'genre': 'Folk'});
      await rig.app.sync(); // brings every track without the batch
      await rig.app.outbox.sendBatches();
      expect(await rig.app.shown('b', 'genre'), 'Jazz');
      expect((await rig.app.albumRows())[3], ('Sunrise', null));
      expect(await rig.app.db.pendingEditCounts(), (
        pending: 1,
        conflicted: 0,
        rejected: 0,
      ));
      expect(rig.server.http.requestsMatching('PATCH'), isEmpty);

      background.save();
      final sent = rig.db
          .select(rig.db.pendingEdits)
          .watch()
          .firstWhere((entries) => entries.isEmpty);
      await rig.askToTheEnd();
      await sent;
      expect(rig.server.valuesOf('genre'), {
        'b': 'Jazz',
        'a': 'Folk',
        'c': null,
        's': null,
      });
      expect(rig.server.conflicts, 0);
    });
  });
}

void _savedTests(_GetRig get) {
  test('a batch saved in the background is the own edit of every track, also '
      'when a sync brought it first: a current download stays current and an '
      'outdated one outdated', () async {
    final rig = get();
    for (final uuid in ['a', 'b']) {
      await markDownloaded(rig.db, uuid);
    }
    rig.server.change('b', {'genre': 'Theirs'});
    await rig.app.sync();
    await rig.app.editAll(
      firstAlbum,
      ['b', 'a'],
      {'year': 2001},
      revisions: {'b': 2},
    );
    final background = rig.server.acceptOnce();
    final asked = rig.timers.nextStart;
    await rig.app.outbox.flush();
    await asked;

    background.save();
    final ended = rig.db
        .select(rig.db.pendingEdits)
        .watch()
        .firstWhere((entries) => entries.isEmpty);
    await rig.app.sync();
    await ended;
    expect(await rig.app.track('a'), (revision: 3, staleDownload: false));
    expect(await rig.app.track('b'), (revision: 4, staleDownload: true));
  });
}

void _refusedTests(_GetRig get) {
  group('a batch refused in the background', () {
    test('for newer versions of its tracks is in conflict, with the '
        "server's revision of each", () async {
      final rig = get();
      final (id, background) = await rig.sendAccepted();
      background.prepare(1, of: 2);
      await rig.askAgain();
      rig.server.change('b', {'genre': 'Theirs'});
      background.save();
      await rig.askToTheEnd();
      await rig.app.outbox.sendBatches();
      expect((await rig.app.batchEntry(id)).status, 'conflicted');
      expect(await rig.app.revisionsOf(id), {'b': (1, 2), 'a': (1, null)});
      expect(rig.told.progress, isEmpty);
    });

    test('for a name in use is undone on every track, with the sentence, and '
        'the edits behind it are sent', () async {
      final rig = get();
      final (id, background) = await rig.sendAccepted();
      await rig.app.editTrack('a', {'title': 'Behind'});
      background.refuse(nameInUse);
      final sent = rig.db
          .select(rig.db.pendingEdits)
          .watch()
          .firstWhere((entries) => entries.length == 1);
      await rig.askToTheEnd();
      await sent;
      final entry = await rig.app.batchEntry(id);
      expect(
        (entry.status, entry.rejectionReason),
        ('rejected', 'The name is taken.'),
      );
      expect(await rig.app.shown('b', 'genre'), isNull);
      expect((await rig.app.albumRows())[3], ('Morning', 1970));
      expect(rig.server.valuesOf('title')['a'], 'Behind');
    });

    test('for a full disk is kept with the sentence and only sent again when '
        'it is retried, without a track deleted since', () async {
      final rig = get();
      final (id, background) = await rig.sendAccepted();
      background.refuse(diskFull);
      await rig.askToTheEnd();
      final entry = await rig.app.batchEntry(id);
      expect(
        (entry.status, entry.rejectionReason),
        ('pending', 'Not enough space. Nothing was changed.'),
      );
      expect(await rig.app.shown('b', 'genre'), 'Jazz');
      rig.server.delete('b');
      await rig.app.sync();
      await rig.app.outbox.flush();
      expect(rig.server.batches, hasLength(1));

      await rig.app.outbox.retry(entry.id);
      expect(rig.server.valuesOf('genre')['a'], 'Jazz');
      expect(await rig.app.entries(), isEmpty);
    });

    for (final (name, answer) in [
      ('by a busy server', serverBusy),
      ('by an error no one expected', (500, {'detail': 'Internal'})),
    ]) {
      test('$name waits without a sentence and is sent again by the next '
          'flush', () async {
        final rig = get();
        final (id, background) = await rig.sendAccepted();
        background.refuse(answer);
        await rig.askToTheEnd();
        final entry = await rig.app.batchEntry(id);
        expect((entry.status, entry.rejectionReason), ('pending', null));

        await rig.app.outbox.flush();
        expect(rig.server.saved, [id]);
        expect(await rig.app.entries(), isEmpty);
      });
    }
  });
}

void _recordedRefusalTests(_GetRig get) {
  for (final (answer, status, sentence) in [
    (nameInUse, 'rejected', 'The name is taken.'),
    (fileUnreadable, 'pending', 'The server may not read a file.'),
    (folderUnusable, 'pending', 'The library folder cannot be used.'),
    (diskFull, 'pending', 'Not enough space. Nothing was changed.'),
  ]) {
    test('a batch refused with ${answer.$1} in the background has the '
        'sentence, and is neither asked about nor sent again', () async {
      final rig = get();
      final (id, background) = await rig.sendAccepted();
      background.refuse(answer);
      await rig.app.outbox.sendBatches();
      final entry = await rig.app.batchEntry(id);
      expect((entry.status, entry.rejectionReason), (status, sentence));
      expect(rig.server.asked, [id, id]);

      await rig.app.outbox.sendBatches();
      await rig.app.outbox.flush();
      expect(rig.server.asked, [id, id]);
      expect(rig.server.batches, hasLength(1));
      expect(rig.timers.active, isEmpty);
    });
  }
}

void _failedQuestionTests(_GetRig get) {
  test('an error of the question itself, with a sentence or without, leaves '
      'the batch running and is asked again, and only an unknown id sends the '
      'batch again', () async {
    final rig = get();
    final (id, background) = await rig.sendAccepted();
    background.prepare(1, of: 4);
    for (final answer in [
      serverBusy,
      folderUnusable,
      fileUnreadable,
      (500, {'detail': 'Internal Server Error'}),
      (404, {'detail': 'Not Found'}),
    ]) {
      rig.server.statusAnswers.add(answer);
      await rig.askAgain();
      final entry = await rig.app.batchEntry(id);
      expect(
        (entry.status, entry.rejectionReason),
        ('sent', null),
        reason: '$answer',
      );
    }
    await rig.askAgain();
    expect(rig.told.progress, {id: 0.25});
    expect(rig.server.batches, hasLength(1));

    rig.server.statusAnswers.add(batchNotFound);
    await rig.askToTheEnd();
    final entry = await rig.app.batchEntry(id);
    expect((entry.status, entry.rejectionReason), ('pending', null));
    await rig.app.outbox.flush();
    expect(rig.server.batches, hasLength(2));
    expect(rig.server.batches.last, rig.server.batches.first);
    expect(rig.server.saved, [id]);
    expect(await rig.app.entries(), isEmpty);
  });
}

void _unreadTests(_GetRig get) {
  for (final (name, answer) in [
    ('of a proxy', (500, 'Internal Server Error')),
    ('of a busy database', databaseBusy),
    ('to too many requests', (429, {'detail': 'Slow down.'})),
    ('the app cannot read', (200, {'status': 'saved'})),
  ]) {
    test('an answer $name says nothing about the batch: it stays sent and is '
        'asked about again', () async {
      final rig = get();
      final (id, background) = await rig.sendAccepted();
      rig.server.statusAnswers.add(answer);
      await rig.askAgain();
      expect((await rig.app.batchEntry(id)).status, 'sent');

      background.save();
      await rig.askToTheEnd();
      expect(rig.server.batches, hasLength(1));
      expect(await rig.app.entries(), isEmpty);
    });
  }
}

void _filesIntervalTests(_GetRig get) {
  test('files that stay unwritten are asked about later and later, up to half '
      'an hour, and soon again once one was written', () async {
    final rig = get();
    final id = await _saveWithFiles(rig, 3);
    Duration wait() => rig.timers.active.single.duration;
    final first = wait();
    for (var i = 0; i < 5; i++) {
      final before = wait();
      await rig.askAgain();
      expect(wait(), greaterThan(before));
    }
    for (var i = 0; i < 10; i++) {
      await rig.askAgain();
    }
    expect(wait(), const Duration(minutes: 30));

    rig.server.filesLeft[id] = 2;
    await rig.askAgain();
    expect(wait(), first);
    expect(_filesOf(rig), {id: 2});
  });

  test('the questions about a running batch leave out a saved one with files '
      'left until its own time has come', () async {
    final rig = get();
    final saved = await _saveWithFiles(rig, 1);
    final running = await rig.app.editAll(otherAlbum, ['c'], {'genre': 'Rock'});
    rig.server.acceptOnce();
    final before = rig.server.asked.length;
    final started = rig.timers.nextStart;
    await rig.app.outbox.flush();
    await started;
    for (var i = 0; i < 5; i++) {
      await rig.askAgain();
    }
    expect(rig.server.asked.skip(before), List.filled(6, running));

    await rig.askAgain();
    expect(rig.server.asked.skip(before + 6), [running, saved]);
  });
}

/// The number of files left of each batch, without the names.
Map<String, int> _filesOf(_Rig rig) => {
  for (final MapEntry(key: id, value: left) in rig.told.filesLeft.entries)
    id: left.files,
};

/// [otherAlbum]'s edit, which the server saves at once with one file left.
Future<String> _saveOtherWithAFile(_Rig rig) async {
  final id = await rig.app.editAll(
    otherAlbum,
    ['c'],
    {'genre': 'Rock'},
    mode: EditWriteMode.dbAndMaster,
  );
  rig.server.filesLeft[id] = 1;
  return id;
}

/// Sends what waits, and gets to the time of the next question.
Future<void> _send(_Rig rig) async {
  final started = rig.timers.nextStart;
  await rig.app.outbox.flush();
  await started;
}

void _filesDueTests(_GetRig get) {
  Duration wait(_Rig rig) => rig.timers.active.single.duration;

  test('another edit sent while files are waited for does not put the '
      'question about them off, and each edit has its own time', () async {
    final rig = get();
    final first = await _saveWithFiles(rig, 1);
    expect(wait(rig), const Duration(seconds: 30));

    rig.clock.advance(const Duration(seconds: 25));
    final second = await _saveOtherWithAFile(rig);
    final before = rig.server.asked.length;
    await _send(rig);
    expect(wait(rig), const Duration(seconds: 5));

    await rig.askAgain();
    expect(rig.server.asked.skip(before), [first]);
    expect(wait(rig), const Duration(seconds: 25));

    await rig.askAgain();
    expect(rig.server.asked.skip(before), [first, second]);
  });

  test('files whose time comes before the next question about a running batch '
      'are asked about at their time', () async {
    final rig = get();
    final saved = await _saveWithFiles(rig, 1);
    rig.clock.advance(const Duration(seconds: 27));
    final running = await rig.app.editAll(otherAlbum, ['c'], {'genre': 'Rock'});
    rig.server.acceptOnce();
    await _send(rig);
    expect(wait(rig), const Duration(seconds: 3));

    final before = rig.server.asked.length;
    await rig.askAgain();
    expect(rig.server.asked.skip(before), [running, saved]);
  });
}

void _filesNameTests(_GetRig get) {
  test('the files left are held under the name from before the edit, after a '
      'save in the background and after one at once, also once their number '
      'has changed', () async {
    final rig = get();
    final first = await _saveWithFiles(rig, 2);
    final second = await _saveOtherWithAFile(rig);
    await _send(rig);
    expect(rig.told.filesLeft, {
      first: (name: 'Morning — The Band', files: 2),
      second: (name: 'Evening — The Band', files: 1),
    });

    rig.server.filesLeft[first] = 1;
    await rig.app.outbox.sendBatches();
    expect(rig.told.filesLeft, {
      first: (name: 'Morning — The Band', files: 1),
      second: (name: 'Evening — The Band', files: 1),
    });
  });

  test('a batch that left the queue while the server was asked is followed as '
      'an earlier edit', () async {
    final rig = get();
    final (id, background) = await rig.sendAccepted();
    final entry = await rig.app.batchEntry(id);
    background.save(filesLeft: 2);
    final answer = rig.server.http.onBatchEditStatus;
    rig.server.http.onBatchEditStatus = (id) async {
      await rig.db.deleteEdit(entry.id);
      return answer(id);
    };

    await rig.app.outbox.sendBatches();
    await rig.app.outbox.flush();
    expect(rig.told.filesLeft, {id: (name: 'an earlier edit', files: 2)});
  });
}

void _proxyTests(_GetRig get) {
  test('a batch the server saves in the background is still asked about, and '
      'not sent again, after a proxy answered that it is not found', () async {
    final rig = get();
    final (id, background) = await rig.sendAccepted();
    rig.server.http
      ..proxyPage = '{"detail": "Not Found"}'
      ..proxiedRequests = 'GET /tracks/batch-edit/';
    await rig.app.outbox.sendBatches();
    expect((await rig.app.batchEntry(id)).status, 'sent');
    expect(await rig.app.shown('b', 'genre'), 'Jazz');

    rig.server.http.proxyPage = null;
    background.save();
    await rig.app.outbox.sendBatches();
    await rig.app.outbox.flush();
    expect(rig.server.batches, hasLength(1));
    expect(rig.server.saved, [id]);
    expect(await rig.app.entries(), isEmpty);
  });
}

void _filesTests(_GetRig get) {
  Future<String> editFiles(_Rig rig) => rig.app.editAll(
    firstAlbum,
    ['b', 'a'],
    {'genre': 'Jazz'},
    mode: EditWriteMode.dbAndMaster,
  );

  group('the files the server has still to write', () {
    test('after a save in the background are asked about until none is left, '
        'and keep their last number while that cannot be read', () async {
      final rig = get();
      final (id, background) = await rig.sendAccepted();
      final waitWhileRunning = rig.timers.active.single.duration;
      background.save(filesLeft: 2);
      await rig.askAgain();
      expect(_filesOf(rig), {id: 2});
      expect(rig.told.progress, isEmpty);
      expect(waitWhileRunning, lessThan(rig.timers.active.single.duration));
      expect(await rig.app.entries(), isEmpty);

      rig.server.statusAnswers.add(batchNotFound);
      await rig.askAgain();
      expect(_filesOf(rig), {id: 2});

      rig.server.filesLeft[id] = 0;
      await rig.app.outbox.sendBatches();
      expect(rig.told.filesLeft, isEmpty);
      expect(rig.timers.active, isEmpty);
    });

    test('are not asked about when the app went offline during the question '
        'about a running batch', () async {
      final rig = get();
      final (_, background) = await rig.sendAccepted();
      background.save(filesLeft: 2);
      await rig.askAgain();
      final running = await rig.app.editAll(
        otherAlbum,
        ['c'],
        {'genre': 'Rock'},
      );
      rig.server.acceptOnce();
      final both = rig.timers.nextStart;
      await rig.app.outbox.flush();
      await both;
      final before = rig.server.asked.length;

      rig.goOfflineDuringTheNextQuestion();
      await rig.askAgain();
      expect(rig.server.asked.skip(before), [running]);
    });

    test('after a batch saved at once have their number at once, and are '
        'asked about later', () async {
      final rig = get();
      final id = await editFiles(rig);
      rig.server.filesLeft[id] = 1;
      final asked = rig.timers.nextStart;
      await rig.app.outbox.flush();
      await asked;
      expect(_filesOf(rig), {id: 1});
      expect(rig.server.asked, isEmpty);

      await rig.askAgain();
      expect(rig.server.asked, [id]);
    });

    test('are none after an edit that leaves the files alone, or whose tracks '
        'have no tags to write', () async {
      final rig = get();
      await rig.app.editAll(otherAlbum, ['c'], {'genre': 'Rock'});
      for (final uuid in ['a', 'b']) {
        rig.server.tracks[uuid]!.codec = 'pcm_s16le';
      }
      await rig.app.sync();
      await editFiles(rig);
      await rig.app.outbox.flush();
      await rig.app.outbox.sendBatches();
      expect(rig.server.saved, hasLength(2));
      expect(rig.server.asked, isEmpty);
      expect(rig.told, FollowedBatchEdits());
    });
  });
}

void _propertyTests(_GetRig get) {
  for (final seed in [1, 2, 3, 4]) {
    test('through any mix of background saves, refusals, lost answers, times '
        'offline and restarts every batch is saved once, in order '
        '(seed $seed)', () async {
      final rig = get();
      final random = Random(seed);
      final background = <BackgroundBatch>[];
      final wanted = <String, Object?>{'b': null, 'a': null, 'c': null};
      final made = <String>[];

      Future<void> edit(int step) async {
        final (target, tracks) = random.nextBool()
            ? (firstAlbum, ['b', 'a'])
            : (otherAlbum, ['c']);
        final revisions = {
          for (final t in tracks) t: (await rig.app.track(t)).revision!,
        };
        made.add(
          await rig.app.editAll(target, tracks, {
            'genre': 'G$step',
          }, revisions: revisions),
        );
        for (final t in tracks) {
          wanted[t] = 'G$step';
        }
      }

      for (var step = 0; step < 40; step++) {
        switch (random.nextInt(7)) {
          case 0 || 1:
            await edit(step);
            background.add(rig.server.acceptOnce());
          case 2:
            rig.server.statusAnswers.add((500, 'proxy'));
          case 3:
            rig.app.offline = random.nextBool();
          case 4:
            await rig.restart();
          case 5:
            for (final batch in background) {
              batch.endIfRunning(random.nextInt(3) == 0 ? serverBusy : null);
            }
          default:
            rig.timers.fire();
        }
        await rig.app.outbox.flush();
        await rig.app.outbox.sendBatches();
      }

      rig.app.offline = false;
      rig.server.statusAnswers.clear();
      for (var round = 0; round < 2 * made.length; round++) {
        await rig.app.outbox.flush();
        for (final batch in background) {
          batch.endIfRunning(null);
        }
        await rig.app.outbox.sendBatches();
      }
      expect(await rig.app.entries(), isEmpty);
      expect(rig.server.saved, unorderedEquals(made));
      expect(rig.server.conflicts, 0);
      expect({...rig.server.valuesOf('genre')}..remove('s'), wanted);
      expect({...await rig.app.shownOnAll('genre')}..remove('s'), wanted);
      expect(rig.told, FollowedBatchEdits());
    });
  }
}
