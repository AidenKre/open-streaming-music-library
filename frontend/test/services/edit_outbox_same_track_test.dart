// A track that is edited again while an earlier edit of it waits, is under way,
// is in conflict or was just saved.
import 'dart:async';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/models/metadata_edit.dart';
import 'package:frontend/services/edit_outbox.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/edit_outbox_harness.dart';
import '../helpers/edit_server.dart';
import '../helpers/library_seed.dart';
import '../helpers/test_database.dart';

const _locked = (422, {'detail': 'Locked.'});

void main() {
  late EditServer server;
  late EditOutboxHarness h;
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    server = EditServer();
    h = await EditOutboxHarness.onServer(testDatabase(), server);
  });

  _conflictTests(() => h, () => server);
  _keptVersionTests(() => h, () => server);
  _takeServerTurnTests(() => h, () => server);
  _yearOrDateConflictTests(() => h, () => server);
  _ownVersionTests(() => h, () => server);
  _lostAnswerTests(() => h, () => server);
  _yearAndDateTests(() => h, () => server);
  _afterSyncTests(() => h, () => server);
  _atOnceTests(() => h, () => server);
  _fileQuestionTests(() => h, () => server);
  _propertyTests();
}

typedef _App = EditOutboxHarness Function();
typedef _Server = EditServer Function();

/// Status and values of each entry, in the order of the queue.
Future<List<String>> _queue(EditOutboxHarness h) async => [
  for (final e in await h.entries()) '${e.status} ${e.values}',
];

/// The title edit 'Mine' of 'a' is in conflict with 'Theirs' of another device;
/// with [synced] the device has read that too. Returns its id.
Future<int> _titleConflict(
  EditOutboxHarness h,
  EditServer server, {
  Map<String, Object?> theirs = const {'title': 'Theirs'},
  bool synced = false,
}) async {
  await h.editTrack('a', {'title': 'Mine'});
  server.change('a', theirs);
  await (synced ? h.sync() : h.outbox.flush());
  final entry = (await h.entries()).single;
  expect(entry.status, 'conflicted');
  return entry.id;
}

/// The server refuses every edit of the genre for good.
void _refuseGenre(EditServer server) {
  final patch = server.http.onPatchTrack;
  server.http.onPatchTrack = (uuid, body) =>
      body.containsKey('genre') ? _locked : patch(uuid, body);
}

void _conflictTests(_App app, _Server on) {
  group('an edit in conflict', () {
    test('stays a question when another field is edited, and that edit is '
        'sent after the answer only', () async {
      final (h, server) = (app(), on());
      final conflict = await _titleConflict(h, server);
      await h.editTrack('a', {'genre': 'Jazz'}, baseRevision: 2);
      await h.outbox.flush();
      expect(server.valuesOf('title')['a'], 'Theirs');
      expect(server.valuesOf('genre')['a'], isNull);
      expect(await _queue(h), [
        'conflicted {title: Mine}',
        'pending {genre: Jazz}',
      ]);

      await h.outbox.resolveKeepMine(conflict);
      expect(server.valuesOf('title')['a'], 'Mine');
      expect(server.valuesOf('genre')['a'], 'Jazz');
      expect(server.conflicts, 1);
      expect(await h.entries(), isEmpty);
    });

    test('is answered by an edit that replaces each of its fields, and takes '
        'the edit behind it along', () async {
      final (h, server) = (app(), on());
      await h.editTrack('a', {'title': 'Mine', 'year': 1999});
      server.change('a', {'title': 'Theirs'});
      await h.outbox.flush();
      await h.editTrack('a', {'title': 'Half', 'genre': 'Jazz'});
      expect(await _queue(h), [
        'conflicted {title: Mine, year: 1999}',
        'pending {title: Half, genre: Jazz}',
      ]);

      await h.editTrack('a', {'title': 'Whole', 'year': 2001});
      expect(await _queue(h), [
        'pending {title: Whole, genre: Jazz, year: 2001}',
      ]);
      await h.outbox.flush();
      expect(server.valuesOf('title')['a'], 'Whole');
      expect(server.valuesOf('genre')['a'], 'Jazz');
      expect(server.conflicts, 1);
      expect(await h.entries(), isEmpty);
    });

    test('is not answered by a save without a changed field, which writes the '
        'file after the answer', () async {
      final (h, server) = (app(), on());
      final conflict = await _titleConflict(h, server);
      await h.editTrack(
        'a',
        {},
        mode: EditWriteMode.dbAndMaster,
        baseRevision: 2,
      );
      await h.outbox.flush();
      expect(await _queue(h), ['conflicted {title: Mine}', 'pending {}']);
      expect(server.patched, hasLength(1));
      await h.outbox.resolveKeepMine(conflict);
      expect(server.patched.skip(1), [('a', 2), ('a', 3)]);
      expect(await h.entries(), isEmpty);
    });
  });
}

/// [_titleConflict] where the other device changed the genre too, and an edit
/// of the genre from a page opened before is queued behind it.
Future<int> _genreBehindConflict(EditOutboxHarness h, EditServer server) async {
  final conflict = await _titleConflict(
    h,
    server,
    theirs: {'title': 'Theirs', 'genre': 'Theirs'},
  );
  await h.editTrack('a', {'genre': 'Jazz'});
  return conflict;
}

void _keptVersionTests(_App app, _Server on) {
  group('the version a conflict was met with', () {
    test('is shown, and after Keep mine an edit from before it still '
        'asks', () async {
      final (h, server) = (app(), on());
      final conflict = await _genreBehindConflict(h, server);
      expect(await h.shown('a', 'title'), 'Mine');
      expect((await h.track('a')).revision, 2);

      await h.outbox.resolveKeepMine(conflict);
      expect(server.valuesOf('title')['a'], 'Mine');
      expect(server.valuesOf('genre')['a'], 'Theirs');
      expect(server.conflicts, 2);
      expect(await _queue(h), ['conflicted {genre: Jazz}']);
    });

    test('still asks for that edit when the answer to Keep mine is '
        'lost', () async {
      final (h, server) = (app(), on());
      final conflict = await _genreBehindConflict(h, server);
      expect(await h.shown('a', 'genre'), 'Theirs');
      server.patches.loseAnswerOnce(saved: true);
      await h.outbox.resolveKeepMine(conflict);
      await h.outbox.flush();

      expect(server.valuesOf('genre')['a'], 'Theirs');
      expect(await _queue(h), ['conflicted {genre: Jazz}']);
    });

    test('is the one read, when it is newer than the refusal '
        'named', () async {
      final (h, server) = (app(), on());
      final read = server.http.onGetTrack;
      server.http.onGetTrack = (uuid) {
        server.http.onGetTrack = read;
        server.change(uuid, {'genre': 'Newer'});
        return read(uuid);
      };
      final conflict = await _titleConflict(h, server);
      expect(await h.shown('a', 'genre'), 'Newer');

      await h.outbox.resolveKeepMine(conflict);
      expect(server.conflicts, 1);
      expect(await h.entries(), isEmpty);
    });
  });
}

void _takeServerTurnTests(_App app, _Server on) {
  group('Take server twice', () {
    test('finishes the second once the first has read its track', () async {
      final (h, server) = (app(), on());
      await h.editTrack('a', {'title': 'Mine'});
      await h.editTrack('b', {'title': 'Mine'});
      server
        ..change('a', {'title': 'Theirs'})
        ..change('b', {'title': 'Theirs'});
      await h.outbox.flush();
      final [a, b] = await h.entries();
      final read = server.http.onGetTrack;
      final arrived = Completer<void>();
      final release = Completer<void>();
      server.http.onGetTrack = (uuid) async {
        if (uuid == 'a') {
          arrived.complete();
          await release.future;
        }
        return read(uuid);
      };

      final first = h.outbox.resolveTakeServer(a.id);
      await arrived.future;
      final second = h.outbox.resolveTakeServer(b.id);
      await expectLater(
        h.db.select(h.db.pendingEdits).watch(),
        emitsThrough(
          predicate<List<PendingEdit>>(
            (rows) => rows.every((e) => e.status == 'take_server'),
          ),
        ),
      );
      release.complete();
      await Future.wait([first, second]);

      expect(await h.entries(), isEmpty);
      expect(await h.shown('a', 'title'), 'Theirs');
      expect(await h.shown('b', 'title'), 'Theirs');
    });
  });
}

void _yearOrDateConflictTests(_App app, _Server on) {
  for (final (name, mine, answer, (year, date)) in [
    ('year', {'year': 2000}, {'date': '2001-05-01'}, (2001, '2001-05-01')),
    ('date', {'date': '2000-03-04'}, {'year': 2001}, (2001, '2001')),
  ]) {
    test('a $name in conflict is answered by ${answer.keys.single}, which '
        'replaces both, but not when a title is in conflict too', () async {
      final (h, server) = (app(), on());
      await h.editTrack('b', {...mine, 'title': 'Mine'});
      await h.editTrack('a', mine, mode: EditWriteMode.dbAndMaster);
      for (final uuid in ['b', 'a']) {
        server.change(uuid, {'title': 'Theirs'});
      }
      await h.outbox.flush();
      expect(server.conflicts, 2);

      await h.editTrack('b', answer);
      await h.editTrack('a', answer);
      expect(await _queue(h), [
        'conflicted ${{...mine, 'title': 'Mine'}}',
        'pending $answer',
        'pending $answer',
      ]);
      expect((await h.entries()).last.writeMode, 'db_and_master');
      await h.outbox.flush();
      expect([for (final e in await h.entries()) e.uuidId], ['b', 'b']);
      expect(server.conflicts, 2);
      expect(server.tracks['a']!.fields, containsPair('title', 'Theirs'));
      expect(server.valuesOf('year')['a'], year);
      expect(server.valuesOf('date')['a'], date);
      expect(await h.shown('a', 'year'), year);
      expect(await h.shown('a', 'date'), date);
    });
  }
}

void _ownVersionTests(_App app, _Server on) {
  group('a page opened before an own edit was saved', () {
    test('saves without a conflict while that edit is under way', () async {
      final (h, server) = (app(), on());
      final held = server.patches.holdOnce();
      await h.editTrack('a', {'title': 'First'});
      final sending = h.outbox.flush();
      await held.arrived;
      final saving = h.editTrack('a', {'genre': 'Jazz'});
      held.release();
      await Future.wait([sending, saving]);
      await h.outbox.flush();
      expect(server.patched, [('a', 1), ('a', 2)]);
      expect(server.valuesOf('genre')['a'], 'Jazz');
      expect(await h.entries(), isEmpty);
    });

    test('builds on the newest of several own versions, but not on one of '
        'another device', () async {
      final (h, server) = (app(), on());
      for (final title in ['First', 'Second', 'Third']) {
        await h.editTrack('a', {'title': title});
        await h.outbox.flush();
      }
      await h.editTrack('a', {'title': 'Fourth'}, baseRevision: 3);
      await h.outbox.flush();
      expect(server.patched, [('a', 1), ('a', 2), ('a', 3), ('a', 4)]);

      server.change('a', {'title': 'Theirs'});
      await h.sync();
      await h.editTrack('a', {'genre': 'Jazz'}, baseRevision: 6);
      await h.outbox.flush();
      expect(server.valuesOf('genre')['a'], 'Jazz');
      await h.editTrack('a', {'title': 'Old page'}, baseRevision: 5);
      await h.outbox.flush();
      expect(server.valuesOf('title')['a'], 'Theirs');
      expect(await _queue(h), ['conflicted {title: Old page}']);
    });
  });

  test('an album or artist edited with versions read before an own edit saves '
      'without a conflict', () async {
    final (h, server) = (app(), on());
    server.add(
      const SeedTrack(
        uuid: 'n',
        title: 'Night',
        artistId: 7,
        artist: 'The Band',
        albumId: 3,
        album: 'Morning',
      ),
    );
    await h.sync();
    await h.editTrack('a', {'title': 'Own'});
    await h.outbox.flush();
    await h.editAll(
      firstAlbum,
      ['b', 'a', 'n'],
      {'genre': 'Jazz'},
      revisions: {'n': 2},
    );
    await h.outbox.flush();
    expect(server.batches.single['tracks'], [
      {'uuid_id': 'b', 'base_revision': 1},
      {'uuid_id': 'a', 'base_revision': 3},
      {'uuid_id': 'n', 'base_revision': 2},
    ]);

    await h.editAll(
      theBand,
      ['b', 'a', 'n', 'c', 's'],
      {'genre': 'Folk'},
      revisions: {'n': 2},
    );
    await h.outbox.flush();
    await h.editTrack('b', {'title': 'After'});
    await h.outbox.flush();
    expect(server.conflicts, 0);
    expect(server.valuesOf('genre').values.toSet(), {'Folk'});
    expect(server.valuesOf('title')['b'], 'After');
    expect(await h.entries(), isEmpty);
  });
}

void _lostAnswerTests(_App app, _Server on) {
  group('an edit that was saved and whose answer was lost', () {
    for (final (name, between) in <(String, Future<void> Function())>[
      ('', () async {}),
      (
        ', also after a busy answer',
        () async {
          on().patches.answerOnce(serverBusy);
          await app().outbox.flush();
        },
      ),
      (
        ', also after a sync brought it',
        () async {
          on().patches.loseAnswerOnce(saved: false);
          await app().sync();
        },
      ),
    ]) {
      test('is no conflict for the next one$name', () async {
        final (h, server) = (app(), on());
        await h.editTrack('a', {'title': 'X'});
        server.patches.loseAnswerOnce(saved: true);
        await h.outbox.flush();
        expect(server.valuesOf('title')['a'], 'X');

        await h.editTrack('a', {'title': 'Y'});
        await between();
        await h.outbox.flush();
        expect(await h.entries(), isEmpty);
        expect(server.valuesOf('title')['a'], 'Y');
        expect(await h.shown('a', 'title'), 'Y');
      });
    }

    test('stays as it was sent while the server cannot be asked whether it '
        'was saved', () async {
      final (h, server) = (app(), on());
      await h.editTrack('a', {'title': 'X'});
      server.patches.loseAnswerOnce(saved: true);
      await h.outbox.flush();
      final read = server.http.onGetTrack;
      for (final unread in [(_) => throw httpDown, (_) => serverBusy]) {
        server.http.onGetTrack = unread;
        await h.outbox.flush();
        final entry = (await h.entries()).single;
        expect((entry.status, entry.sent), ('pending', true));
      }
      server.http.onGetTrack = read;
      await h.outbox.flush();
      expect(await h.entries(), isEmpty);
    });

    test("leaves another device's later change to be read, and an edit made "
        'before that asks', () async {
      final (h, server) = (app(), on());
      await h.editTrack('a', {'title': 'X'});
      server.patches.loseAnswerOnce(saved: true);
      await h.outbox.flush();
      server.change('a', {'genre': 'Theirs'});
      await h.outbox.flush();
      expect(await h.entries(), isEmpty);
      final (:revision, staleDownload: _) = await h.track('a');
      await h.editTrack('a', {'genre': 'Jazz'}, baseRevision: revision);
      await h.outbox.flush();
      expect(server.valuesOf('genre')['a'], 'Theirs');
      expect(await _queue(h), ['conflicted {genre: Jazz}']);
    });

    test("does not cover another device's later change of the date, which "
        'leaves the year that was saved', () async {
      final (h, server) = (app(), on());
      await h.editTrack('a', {'year': 2000});
      server.patches.loseAnswerOnce(saved: true);
      await h.outbox.flush();
      server.change('a', {'date': '2000-05-03'});
      await h.editTrack('a', {'date': '2000-01-01'});
      await h.outbox.flush();
      expect(server.valuesOf('date')['a'], '2000-05-03');
      expect(await _queue(h), ['conflicted {date: 2000-01-01}']);
    });

    test(
      'is no conflict for the next one when it set the year alone',
      () async {
        final (h, server) = (app(), on());
        await h.editTrack('a', {'year': 2000});
        server.patches.loseAnswerOnce(saved: true);
        await h.outbox.flush();
        await h.editTrack('a', {'date': '2000-01-01'});
        await h.outbox.flush();
        expect(server.valuesOf('date')['a'], '2000-01-01');
        expect(await h.entries(), isEmpty);
      },
    );

    for (final synced in [false, true]) {
      test("does not cover another device's later change of the field that is "
          'edited next (read by a sync: $synced)', () async {
        final (h, server) = (app(), on());
        await h.editTrack('a', {'title': 'X'});
        server.patches.loseAnswerOnce(saved: true);
        await h.outbox.flush();
        server.change('a', {'genre': 'Theirs'});
        await h.editTrack('a', {'genre': 'Jazz'});
        if (synced) {
          server.patches.loseAnswerOnce(saved: false);
          await h.sync();
        }
        await h.outbox.flush();
        expect(server.valuesOf('genre')['a'], 'Theirs');
        expect(await _queue(h), ['conflicted {genre: Jazz}']);
      });
    }
  });
}

void _yearAndDateTests(_App app, _Server on) {
  final saves = <String, Future<void> Function(EditOutboxHarness h)>{
    'the year': (h) => h.editTrack('a', {'year': 2000}),
    'the date': (h) => h.editTrack('a', {'date': '2000-05-01'}),
    'the year of the album': (h) =>
        h.editAll(firstAlbum, ['b', 'a'], {'year': 2000}),
  };
  for (final MapEntry(key: name, value: save) in saves.entries) {
    test('an edit whose answer was lost is no conflict for the next one after '
        '$name was saved', () async {
      final (h, server) = (app(), on());
      await save(h);
      await h.outbox.flush();
      await h.editTrack('a', {'genre': 'Jazz'});
      server.patches.loseAnswerOnce(saved: true);
      await h.outbox.flush();
      await h.editTrack('a', {'title': 'Y'});
      await h.outbox.flush();
      expect(server.valuesOf('year')['a'], 2000);
      expect(server.valuesOf('genre')['a'], 'Jazz');
      expect(server.valuesOf('title')['a'], 'Y');
      expect(await h.entries(), isEmpty);
    });
  }

  test('the later one of a year and a date in one waiting edit is saved, and '
      'a lost answer to it is no conflict', () async {
    final (h, server) = (app(), on());
    Future<void> expectSaved(int year, String date) async {
      expect(await h.shown('a', 'year'), year);
      expect(await h.shown('a', 'date'), date);
      server.patches.loseAnswerOnce(saved: true);
      await h.outbox.flush();
      await h.outbox.flush();
      expect(server.valuesOf('year')['a'], year);
      expect(server.valuesOf('date')['a'], date);
      expect(await h.entries(), isEmpty);
    }

    await h.editTrack('a', {'date': '1999-05-01'});
    await h.editTrack('a', {'year': 2001});
    await expectSaved(2001, '2001');
    await h.editTrack('a', {'year': 1990});
    await h.editTrack('a', {'date': '1980-05-01'});
    await expectSaved(1980, '1980-05-01');
    await h.editTrack('a', {'year': 1970, 'date': '1960-05-01'});
    await expectSaved(1960, '1960-05-01');
  });

  test('a refused year gives the date back that it had replaced', () async {
    final (h, server) = (app(), on());
    server.change('a', {'date': '1970-03-02'});
    await h.sync();
    await h.editTrack('a', {'year': 2000}, baseRevision: 2);
    expect(await h.shown('a', 'date'), '2000');
    server.patches.answerOnce(_locked);
    await h.outbox.flush();
    expect(await h.shown('a', 'date'), '1970-03-02');
    expect(await h.shown('a', 'year'), 1970);
  });
}

void _afterSyncTests(_App app, _Server on) {
  test('Keep mine shows the value at once offline, and still once the server '
      'has saved it', () async {
    final (h, server) = (app(), on());
    h.offline = true;
    await h.editTrack('a', {'title': 'Mine'});
    server.change('a', {'title': 'Theirs'});
    h.offline = false;
    await h.sync();
    h.offline = true;
    await h.outbox.resolveKeepMine((await h.entries()).single.id);
    expect(await h.shown('a', 'title'), 'Mine');
    expect(await h.foundTracks('Theirs'), isEmpty);
    await h.editTrack('a', {'genre': 'Jazz'});
    expect(await _queue(h), ['pending {title: Mine, genre: Jazz}']);
    h.offline = false;
    await h.outbox.flush();
    expect(await h.shown('a', 'title'), 'Mine');
    expect(server.valuesOf('title')['a'], 'Mine');
  });

  group('a refused edit goes back to what a sync brought', () {
    test('for a field edited behind a conflict', () async {
      final (h, server) = (app(), on());
      final conflict = await _titleConflict(
        h,
        server,
        theirs: {'title': 'Theirs', 'genre': 'Theirs'},
        synced: true,
      );
      await h.editTrack('a', {'genre': 'Jazz'}, baseRevision: 2);
      _refuseGenre(server);
      await h.outbox.resolveKeepMine(conflict);
      expect(await _queue(h), ['rejected {genre: Jazz}']);
      expect(await h.shown('a', 'genre'), 'Theirs');
      expect(await h.shown('a', 'title'), 'Mine');
    });

    test('for a title that replaced the one in conflict', () async {
      final (h, server) = (app(), on());
      await _titleConflict(h, server, synced: true);
      await h.editTrack('a', {'title': 'C'});
      server.patches.answerOnce(_locked);
      await h.outbox.flush();
      expect((await h.entries()).single.status, 'rejected');
      expect(await h.shown('a', 'title'), 'Theirs');
    });

    test("for a title given up with Take server, whose wish to write the file "
        'does not pass on', () async {
      final (h, server) = (app(), on());
      server.change('a', {'title': 'Theirs'});
      await h.sync();
      // From a page opened before the sync.
      await h.editTrack('a', {
        'title': 'Mine',
      }, mode: EditWriteMode.dbAndMaster);
      await h.outbox.flush();
      h.offline = true;
      await h.outbox.resolveTakeServer((await h.entries()).single.id);
      expect(await h.shown('a', 'title'), 'Mine');
      await h.editTrack('a', {'genre': 'Jazz'}, baseRevision: 2);
      expect(await _queue(h), [
        'take_server {title: Mine}',
        'pending {genre: Jazz}',
      ]);
      expect((await h.entries()).last.writeMode, 'db_only');

      _refuseGenre(server);
      h.offline = false;
      await h.sync();
      expect((await h.entries()).single.status, 'rejected');
      expect(await h.shown('a', 'title'), 'Theirs');
      expect(await h.shown('a', 'genre'), isNull);
    });
  });
}

void _atOnceTests(_App app, _Server on) {
  test('an edit made while a sync waits for its second page is stored before '
      'it comes, and stays on screen', () async {
    final (h, server) = (app(), on());
    server
      ..change('c', {'title': 'First page'})
      ..change('a', {'title': 'Theirs', 'genre': 'Theirs'});
    final all = server.http.onChanges;
    final asked = Completer<void>();
    final page = Completer<void>();
    server.http.onChanges = (after) async {
      if (after == 0) return {...await all(0), 'nextCursor': 1, 'changes': []};
      if (!asked.isCompleted) asked.complete();
      await page.future;
      return all(after);
    };
    final syncing = h.sync();
    await asked.future;
    await h.editTrack('a', {'title': 'Mine'});
    expect(await _queue(h), ['pending {title: Mine}']);
    page.complete();
    await syncing;
    expect(await h.shown('a', 'title'), 'Mine');
    expect(await h.shown('a', 'genre'), 'Theirs');
    expect(await h.foundTracks('Mine'), {'a'});
  });

  test('the answers of the person are stored while a request is under '
      'way', () async {
    final (h, server) = (app(), on());
    await h.editTrack('a', {'title': 'Mine'});
    await h.editTrack('b', {'title': 'Mine'});
    server
      ..change('a', {'title': 'Theirs'})
      ..change('b', {'title': 'Theirs'});
    await h.outbox.flush();
    await h.editTrack('s', {'genre': 'Jazz'});
    server.patches.answerOnce(_locked);
    await h.outbox.flush();
    final [a, b, s] = await h.entries();
    final held = server.patches.holdOnce();
    await h.editTrack('c', {'title': 'Slow'});
    final sending = h.outbox.flush();
    await held.arrived;

    await h.outbox.dismissRejected(s.id);
    final answers = Future.wait([
      h.outbox.resolveKeepMine(a.id),
      h.outbox.resolveTakeServer(b.id),
    ]);
    final stored = h.db
        .select(h.db.pendingEdits)
        .watch()
        .map((rows) => {for (final e in rows) e.uuidId: e.status});
    await expectLater(
      stored,
      emitsThrough({'a': 'pending', 'b': 'take_server', 'c': 'pending'}),
    );
    expect(server.valuesOf('title')['c'], 'Dusk');
    held.release();
    await Future.wait([sending, answers]);
    await h.sync();
    expect(await h.entries(), isEmpty);
    expect(await h.shown('b', 'title'), 'Theirs');
    expect(server.valuesOf('title')['a'], 'Mine');
  });
}

void _fileQuestionTests(_App app, _Server on) {
  test('the question before a file is changed is asked for the edit that is '
      'joined only', () async {
    final (h, server) = (app(), on());
    Future<EditSavePlan> plan(String field) => h.outbox.planSave(
      'a',
      const MetadataEdit.empty().set(field, 'X'),
      EditWriteMode.dbOnly,
    );
    await h.editTrack('a', {'title': 'Mine'}, mode: EditWriteMode.dbAndMaster);
    expect(await plan('genre'), EditSavePlan.confirmMasterWrite);

    server.patches.loseAnswerOnce(saved: false);
    await h.outbox.flush();
    expect(await plan('genre'), EditSavePlan.ready, reason: 'it was sent');

    server.change('a', {'title': 'Theirs'});
    await h.outbox.flush();
    expect(await plan('genre'), EditSavePlan.ready, reason: 'in conflict');
    expect(
      await plan('title'),
      EditSavePlan.confirmMasterWrite,
      reason: 'it answers the conflict',
    );
  });
}

/// One person who edits two tracks from pages opened some time before, with
/// syncs and lost or busy answers in between.
class _OldPages {
  _OldPages(this.h, this.server, this.random);

  static const uuids = ['b', 'a'];
  static const fields = ['title', 'genre', 'year', 'date'];

  final EditOutboxHarness h;
  final EditServer server;
  final Random random;

  /// The revision each track's page was opened at.
  final page = {for (final u in uuids) u: 1};

  /// What the person made of each track.
  late final mine = {
    for (final u in uuids)
      u: {for (final f in fields) f: server.tracks[u]!.fields[f]},
  };

  Future<void> step(int number) async {
    final uuid = uuids[random.nextInt(uuids.length)];
    final (values, saved) = _edit(number);
    switch (random.nextInt(9)) {
      case 0:
        page[uuid] = (await h.track(uuid)).revision!;
      case 1 || 2 || 3:
        await h.editTrack(uuid, values, baseRevision: page[uuid]);
        mine[uuid]!.addAll(saved);
      case 4:
        await h.editAll(firstAlbum, uuids, values, revisions: page);
        for (final own in mine.values) {
          own.addAll(saved);
        }
      case 5:
        server.patches.loseAnswerOnce(saved: random.nextBool());
      case 6:
        server.patches.answerOnce(serverBusy);
      case 7:
        await h.sync();
        await h.outbox.sendBatches();
      case 8:
        await h.outbox.flush();
    }
  }

  /// One field with a new value, and what the track has with it.
  (Map<String, Object?>, Map<String, Object?>) _edit(int number) {
    final year = 1900 + number;
    return switch (fields[random.nextInt(fields.length)]) {
      'year' => ({'year': year}, {'year': year, 'date': '$year'}),
      'date' => (
        {'date': '$year-05-01'},
        {'year': year, 'date': '$year-05-01'},
      ),
      final field => ({field: 'v$number'}, {field: 'v$number'}),
    };
  }

  Future<void> expectShown(String after) async {
    for (final f in fields) {
      final shown = await h.shownOnAll(f);
      expect(
        {for (final u in uuids) u: shown[u]},
        {for (final u in uuids) u: mine[u]![f]},
        reason: '$f after $after',
      );
    }
    final statuses = {for (final e in await h.entries()) e.status};
    expect(statuses.difference({'pending'}), isEmpty, reason: after);
  }

  Future<void> expectAllSaved() async {
    for (var i = 0; i < 60 && (await h.entries()).isNotEmpty; i++) {
      await h.outbox.flush();
    }
    expect(await h.entries(), isEmpty);
    for (final f in fields) {
      final saved = server.valuesOf(f);
      expect(
        {for (final u in uuids) u: saved[u]},
        {for (final u in uuids) u: mine[u]![f]},
      );
    }
  }
}

void _propertyTests() {
  for (var seed = 0; seed < 9; seed++) {
    test("one person's edits from old pages always show and are never a "
        'question (run $seed)', () async {
      final server = EditServer();
      final h = await EditOutboxHarness.onServer(testDatabase(), server);
      final person = _OldPages(h, server, Random(seed));
      for (var step = 0; step < 60; step++) {
        await person.step(step);
        await person.expectShown('step $step');
      }
      await person.expectAllSaved();
    });
  }
}
