// Every copy of "ended" and every spelling of "reviewable" is shown to hold
// exactly the same members, by what it does, over every state name. A wrong
// member in an `onlyIfStateIn` guard lets a late read overwrite a newer local
// state, so each copy is checked through its own behaviour. The expected sets
// are written here by hand, never taken from production code.
import 'package:drift/drift.dart'
    show QueryExecutor, QueryInterceptor, TransactionExecutor, Value, Variable;
import 'package:flutter/foundation.dart' show ValueNotifier;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/models/dto/upload_dtos.dart';
import 'package:frontend/models/upload_item_state.dart';
import 'package:frontend/repositories/server_binding_repository.dart';
import 'package:frontend/services/uploads/upload_duplicate_decisions.dart';
import 'package:frontend/services/uploads/upload_intent_store.dart';
import 'package:frontend/services/uploads/upload_item_rules.dart';
import 'package:frontend/services/uploads/upload_manager.dart';
import 'package:frontend/services/uploads/upload_review.dart';
import 'package:frontend/services/uploads/upload_review_rules.dart';
import 'package:frontend/services/uploads/upload_review_transport.dart';
import 'package:frontend/services/uploads/upload_source.dart';

import '../../helpers/fake_clock.dart';
import '../../helpers/fake_uploads_api.dart';
import '../../helpers/lib_sources.dart';
import '../../helpers/server_binding.dart';
import '../../helpers/test_database.dart';
import '../../helpers/upload_intent_record.dart';
import '../../helpers/upload_manager_harness.dart';

/// Every server item state, every local intent state, and one unknown name.
const _every = [
  'allocating',
  'allocated',
  'transferring',
  'receiving',
  'validating',
  'review_ready',
  'committing',
  'imported',
  'duplicate',
  'expanded',
  'failed',
  'duplicate_conflict',
  'expired',
  'cancelled',
  'cancelling',
  'source_changed',
  'needs_reselect',
  'rejected',
  'on_other_device',
  'review_submitted',
  'teleporting',
];

/// Ended: nothing left to do.
const _ended = {'imported', 'duplicate', 'cancelled', 'expired'};

/// Reviewable: needs a decision in the review.
const _reviewable = {'review_ready', 'duplicate_conflict'};

/// With the server, which moves the file on by itself.
const _withServer = {'receiving', 'validating', 'committing'};

/// Rows that take any state of a read that does not wait for the file.
const _followed = {..._reviewable, ..._withServer, 'failed', 'on_other_device'};

/// The server still waits for the file, or receives it.
const _waitsForFile = {'allocated', 'transferring', 'receiving'};

/// Cancellable: a row that offers Cancel.
const _cancellable = {
  'allocating',
  'allocated',
  'transferring',
  'receiving',
  'validating',
  'review_ready',
  'failed',
  'duplicate_conflict',
  'source_changed',
  'needs_reselect',
  'rejected',
  'on_other_device',
};

UploadItem _item(String uuid, String state, {int reviewVersion = 0}) =>
    UploadItem.fromJson(
      itemJson(uuid, state: state, reviewVersion: reviewVersion),
    );

NewUploadIntent _new(String uuid) => newIntent(
  uuid,
  descriptor: UploadSourceDescriptor(
    path: '/music/$uuid.flac',
    length: 3,
    sha256: 'ab' * 32,
    mtimeMs: null,
  ),
);

/// Writes one picked-here intent per entry of [states] (item → state) in
/// one batch, with the values `UploadIntentStore.insertAll` writes.
Future<void> _write(
  AppDatabase db,
  String token,
  FakeClock clock,
  Map<String, String> states,
) {
  final now = clock.nowUtcMs();
  UploadIntentsCompanion row(NewUploadIntent i, String state) =>
      UploadIntentsCompanion.insert(
        itemUuid: i.itemUuid,
        batchUuid: i.batchUuid,
        selectionIndex: i.selectionIndex,
        displayName: i.displayName,
        sourcePath: Value(i.descriptor.path),
        sourceMtimeMs: Value(i.descriptor.mtimeMs),
        runId: Value(i.runId),
        expectedSha256: Value(i.descriptor.sha256),
        expectedLength: Value(i.descriptor.length),
        lastState: state,
        localBindingId: token,
        createdAt: now,
        updatedAt: now,
      );
  return db.batch(
    (b) => b.insertAll(db.uploadIntents, [
      for (final e in states.entries) row(_new(e.key), e.value),
    ]),
  );
}

/// Writes one picked-here intent per state, item `i-<state>`.
Future<void> _seed(AppDatabase db, String token, FakeClock clock) =>
    _write(db, token, clock, {for (final s in _every) 'i-$s': s});

Future<Map<String, (String, int)>> _rows(AppDatabase db) async => {
  for (final r
      in await db
          .customSelect(
            'SELECT item_uuid, last_state, updated_at FROM upload_intents',
          )
          .get())
    r.data['item_uuid'] as String: (
      r.data['last_state'] as String,
      r.data['updated_at'] as int,
    ),
};

/// Counts the write transactions the database is asked to open.
class _TransactionCounter extends QueryInterceptor {
  int begun = 0;
  @override
  TransactionExecutor beginTransaction(QueryExecutor parent) {
    begun++;
    return super.beginTransaction(parent);
  }
}

/// The intent store over a fresh database with the current binding: what
/// the cases that need no manager stand on.
class _Store {
  _Store._(this.db, this.token, this.counter, this.binding, this.clock)
    : store = UploadIntentStore(db: db, binding: binding, clock: clock);

  static Future<_Store> create() async {
    final counter = _TransactionCounter();
    final db = testDatabase(interceptor: counter);
    final token = await seedTestBinding(
      db,
      instanceId: 'inst-1',
      reconciled: true,
    );
    return _Store._(
      db,
      token,
      counter,
      ServerBindingRepository(db),
      FakeClock(startUtcMs: 9000),
    );
  }

  final AppDatabase db;
  final String token;
  final _TransactionCounter counter;
  final ServerBindingRepository binding;
  final FakeClock clock;
  final UploadIntentStore store;

  Future<void> seed() => _seed(db, token, clock);
  Future<void> write(Map<String, String> states) =>
      _write(db, token, clock, states);
}

/// A manager the case must never reach: any call fails it.
class _UnusedManager extends Fake implements UploadManager {}

Future<UploadHarness> _harness({UploadReviewTransport? review}) async {
  final h = await UploadHarness.create(review: review);
  addTearDown(h.dispose);
  return h;
}

void _earlierStates() {
  group('a row takes an answer', () {
    test('only while it is in its state from before the read', () async {
      final h = await _Store.create();
      const follows = {..._followed, 'expanded'};
      final moved = [
        for (final was in follows)
          for (final now in _every)
            if (now != was) (was: was, now: now),
      ];
      await h.write({
        for (final was in follows) ...{'same-$was': was, 'unread-$was': was},
        for (final (:was, :now) in moved) '$was-$now': now,
      });

      await h.store.takeListed(
        h.token,
        [
          for (final was in follows) ...[
            _item('same-$was', 'expired'),
            _item('unread-$was', 'expired'),
          ],
          for (final (:was, :now) in moved) _item('$was-$now', 'expired'),
        ],
        before: {
          for (final was in follows) 'same-$was': .of(was),
          for (final (:was, :now) in moved) '$was-$now': .of(was),
        },
      );

      final rows = await _rows(h.db);
      for (final was in follows) {
        expect(rows['same-$was']!.$1, 'expired', reason: was);
        expect(rows['unread-$was']!.$1, was, reason: 'unread $was');
      }
      for (final (:was, :now) in moved) {
        expect(rows['$was-$now']!.$1, now, reason: '$was, then $now');
      }
    });

    test('that waits for the file again only from the server\'s hands, and '
        'only when the read says so', () async {
      final h = await _Store.create();
      await h.seed();
      final listed = [for (final s in _every) _item('i-$s', 'allocated')];
      final before = {for (final s in _every) 'i-$s': UploadItemState.of(s)};

      await h.store.takeListed(h.token, listed, before: before);
      var rows = await _rows(h.db);
      for (final s in _every) {
        expect(rows['i-$s']!.$1, s, reason: s);
      }

      await h.store.takeListed(
        h.token,
        listed,
        before: before,
        sendsAgain: true,
      );
      rows = await _rows(h.db);
      for (final s in _every) {
        final back = _withServer.contains(s);
        expect(rows['i-$s']!.$1, back ? 'allocated' : s, reason: s);
      }
    });

    test('of its own state only for a newer reason, which a row in review '
        'never takes', () async {
      final h = await _Store.create();
      const states = {..._reviewable, 'validating', 'committing'};
      await h.write({for (final s in states) 'i-$s': s});
      await h.store.update(h.token, [
        for (final s in states) 'i-$s',
      ], lastErrorCode: const Value('tag_write_unsupported'));

      await h.store.takeListedNow(h.token, [
        for (final s in states) _item('i-$s', s),
      ]);

      for (final s in states) {
        expect(
          (await h.store.find(h.token, 'i-$s'))!.lastErrorCode,
          _reviewable.contains(s) ? 'tag_write_unsupported' : null,
          reason: s,
        );
      }
    });
  });
}

/// The upload `b-1` with a file in each state that no pass of the manager acts
/// on, which the server has as imported. It has each review state as the other
/// one in `to-ready` and `to-conflict`, and as it was before the read in
/// `changed-here`, which this device sends back to review meanwhile. The
/// server waits again for the file of `to-send`, which is receiving here: a
/// read that sends it again finds no file for it and asks for one.
class _ListedUpload {
  _ListedUpload(this.h);
  final UploadHarness h;

  static const _resting = {
    ..._followed,
    'expanded',
    'rejected',
    'source_changed',
  };
  static final _here = {
    for (final s in _resting) s: s,
    'to-ready': 'duplicate_conflict',
    'to-conflict': 'review_ready',
    'changed-here': 'duplicate_conflict',
    'to-send': 'receiving',
  };

  /// Seeds the rows. The server answers [answers] reads of the files.
  Future<void> seed({required int answers}) async {
    await _write(h.db, h.token, h.clock, _here);
    var reads = 0;
    h.api.onListItems = (_, _) async {
      if (++reads > answers) throw apiError(503, 'unavailable');
      await h.store.update(h.token, [
        'changed-here',
      ], lastState: const Value('review_ready'));
      return UploadItemPage(
        items: [
          for (final s in _resting) _item(s, 'imported'),
          _item('to-ready', 'review_ready'),
          _item('to-conflict', 'duplicate_conflict'),
          _item('changed-here', 'duplicate_conflict'),
          _item('to-send', 'allocated'),
        ],
        nextAfter: null,
      );
    };
  }

  void countedAs(Map<String, int> counts) =>
      h.api.onListBatches = (_) async => UploadBatchPage.fromJson({
        'batches': [
          {...batchJson('b-1'), 'state_counts': counts},
        ],
        'next_after': null,
      });

  /// The rows are now what the read makes of those in [takes].
  Future<void> expectTaken(
    Set<String> takes, {
    bool sendsAgain = false,
  }) async => expect(await h.states(), {
    for (final s in _resting) s: takes.contains(s) ? 'imported' : s,
    'to-ready': 'review_ready',
    'to-conflict': 'duplicate_conflict',
    'changed-here': 'review_ready',
    'to-send': sendsAgain ? 'needs_reselect' : 'receiving',
  });
}

void _threeReads() {
  group('of the files that changed on the server, and not here since', () {
    Future<(_ListedUpload, ValueNotifier<bool>)> hidden() async {
      final visible = ValueNotifier(false);
      final h = await UploadHarness.create(visible: visible);
      addTearDown(() async {
        await h.dispose();
        visible.dispose();
      });
      await h.verify();
      return (_ListedUpload(h), visible);
    }

    test('the review takes all but those being imported', () async {
      final (upload, _) = await hidden();
      await upload.seed(answers: 1);
      final h = upload.h;
      await UploadReview(
        api: h.api,
        intents: h.store,
        binding: h.binding,
        manager: h.manager,
        decisions: UploadDuplicateDecisions(),
      ).snapshot('b-1');
      await upload.expectTaken({
        ..._reviewable,
        'receiving',
        'validating',
        'failed',
        'on_other_device',
        'expanded',
      });
    });

    test('opening Uploads takes all but those the server works on', () async {
      final (upload, visible) = await hidden();
      // The status poll of the same pass gets no answer.
      await upload.seed(answers: 1);
      upload.countedAs({'imported': 10});
      visible.value = true;
      await upload.h.pump();
      await upload.expectTaken({
        ..._reviewable,
        'failed',
        'on_other_device',
        'expanded',
      });
    });

    test('the status poll takes all but unpacked archives', () async {
      final (upload, visible) = await hidden();
      await upload.seed(answers: 1);
      // As many as here, so that opening the page reads no file.
      upload.countedAs({
        for (final s in _ListedUpload._resting) s: 1,
        'review_ready': 2,
        'duplicate_conflict': 3,
        'receiving': 2,
      });
      visible.value = true;
      await upload.h.pump();
      await upload.expectTaken(_followed, sendsAgain: true);
    });
  });
}

void main() {
  _earlierStates();
  _threeReads();
  group('"ended" copies', () {
    test(
      'the server listing adopts a top-level item unless it ended',
      () async {
        final h = await _Store.create();
        await h.store.adoptListedItems(h.token, [
          for (final s in _every) _item('i-$s', s),
        ]);
        final rows = await _rows(h.db);
        for (final s in _every) {
          expect(rows.containsKey('i-$s'), !_ended.contains(s), reason: s);
        }
      },
    );

    test('a reviewable row takes every other state of a read, but for one '
        'that waits for the file', () async {
      final h = await _Store.create();
      await h.write({
        for (final reviewable in _reviewable)
          for (final s in _every) 'i-$reviewable-$s': reviewable,
      });
      for (final reviewable in _reviewable) {
        for (final s in _every) {
          await h.store.takeListedNow(h.token, [_item('i-$reviewable-$s', s)]);
        }
      }
      final rows = await _rows(h.db);
      for (final reviewable in _reviewable) {
        for (final s in _every) {
          expect(
            rows['i-$reviewable-$s']!.$1,
            _waitsForFile.contains(s) ? reviewable : s,
            reason: '$reviewable <- $s',
          );
        }
      }
    });

    test('a listing of 100 items opens one write transaction', () async {
      final h = await _Store.create();
      await h.store.insertAll(h.token, [
        for (var i = 0; i < 100; i++) _new('i-$i'),
      ], state: .reviewReady);
      h.counter.begun = 0;
      await h.store.takeListedNow(h.token, [
        for (var i = 0; i < 100; i++) _item('i-$i', 'imported'),
      ]);
      expect(h.counter.begun, 1);
      final rows = await _rows(h.db);
      expect(rows.keys.toSet(), {for (var i = 0; i < 100; i++) 'i-$i'});
      expect(rows.values.every((r) => r.$1 == 'imported'), isTrue);
    });

    test('a late ready read leaves a row that failed since, and the next '
        'read writes it', () async {
      final h = await _Store.create();
      await h.store.insertAll(h.token, [_new('i-1')], state: .failed);
      final ready = [_item('i-1', 'review_ready')];
      await h.store.takeListed(h.token, ready, before: {'i-1': .validating});
      expect((await _rows(h.db))['i-1']!.$1, 'failed');
      await h.store.takeListed(h.token, ready, before: {'i-1': .failed});
      expect((await _rows(h.db))['i-1']!.$1, 'review_ready');
    });

    test('Cancel writes nothing to an ended row and writes only a row that '
        'may be cancelled', () async {
      final h = await _harness();
      h.offline = true; // no pass sends anything
      await _seed(h.db, h.token, h.clock);
      final before = await _rows(h.db);
      h.clock.advance(const Duration(seconds: 1));
      for (final s in _every) {
        await h.manager.cancel('i-$s');
      }
      await h.manager.idle();
      final after = await _rows(h.db);
      for (final s in _every) {
        expect(
          after['i-$s']!.$2 != before['i-$s']!.$2,
          _cancellable.contains(s),
          reason: s,
        );
      }
    });
  });

  group('"reviewable" spellings', () {
    test('a review action marks the row submitted only from a reviewable '
        'state', () async {
      final h = await _harness();
      h.offline = true;
      await _seed(h.db, h.token, h.clock);
      for (final s in _every) {
        await h.manager.submitReviewAction(
          'i-$s',
          ReviewActionKind.commit,
          reviewVersion: 1,
          body: {
            'base_review_version': 1,
            'edits': <dynamic, dynamic>{},
            'write_tags': false,
          },
        );
      }
      final rows = await _rows(h.db);
      for (final s in _every) {
        expect(
          rows['i-$s']!.$1,
          _reviewable.contains(s) ? 'review_submitted' : s,
          reason: s,
        );
      }
    });

    test('a resolve-duplicate whose answer was lost is sent again only while '
        'the server still has the item reviewable at its version', () async {
      final transport = FakeReviewTransport(
        answer: (kind, itemUuid) async =>
            itemJson(itemUuid, state: 'duplicate', reviewVersion: 3),
      );
      final h = await _harness(review: transport);
      h.offline = true;
      for (final s in _every) {
        await h.store.insertAll(h.token, [
          _new('i-$s'),
        ], state: .duplicateConflict);
        await h.manager.submitReviewAction(
          'i-$s',
          ReviewActionKind.resolveDuplicate,
          reviewVersion: 3,
          body: {'expected_review_version': 3, 'existing_track_uuid': 't-1'},
        );
      }
      await h.manager.idle();
      expect(transport.sent, isEmpty);
      // Every action was sent before the app stopped; no answer arrived.
      await h.db.customUpdate(
        "UPDATE durable_submissions SET state = 'sent' "
        "WHERE kind = 'upload_resolve_duplicate'",
      );
      h.api.onGetItem = (uuid) async =>
          _item(uuid, uuid.substring(2), reviewVersion: 3);
      h.offline = false;
      await verifyGate(h.gate, url: 'http://test', instanceId: h.instanceId);
      h.manager.request('test', bypassBackoff: true);
      await h.manager.idle();
      final sent = transport.sent.map((send) => send.itemUuid);
      for (final s in _every) {
        expect(sent.contains('i-$s'), _reviewable.contains(s), reason: s);
      }
    });

    test('a row with a draft counts as an unsent review draft only in a '
        'reviewable state', () async {
      final h = await _Store.create();
      await h.seed();
      await h.db.customUpdate(
        'UPDATE upload_intents SET draft_json = ?',
        variables: [Variable('{"v":1,"edits":{"title":"x"}}')],
      );
      final counts = await UploadLossReporter(
        intents: h.store,
        binding: h.binding,
      ).counts();
      expect(counts!.reviewDrafts, _reviewable.length);
      // Each reviewable state alone counts one.
      for (final s in _every) {
        await h.db.customUpdate('UPDATE upload_intents SET draft_json = NULL');
        await h.store.update(h.token, [
          'i-$s',
        ], draftJson: const Value('{"v":1,"edits":{"title":"x"}}'));
        final one = await UploadLossReporter(
          intents: h.store,
          binding: h.binding,
        ).counts();
        expect(one!.reviewDrafts, _reviewable.contains(s) ? 1 : 0, reason: s);
      }
    });

    test('an ended read replaces a row only while it is reviewable, failed, '
        'unpacked, waiting for another device or with the server', () async {
      final h = await _Store.create();
      await h.seed();
      await h.store.takeListedNow(h.token, [
        for (final s in _every) _item('i-$s', 'expired'),
      ]);
      final rows = await _rows(h.db);
      for (final s in _every) {
        final replaced = s == 'expanded' || _followed.contains(s);
        expect(rows['i-$s']!.$1, replaced ? 'expired' : s, reason: s);
      }
    });

    test('a read past the file that has not ended replaces the same rows, '
        'but for an unpacked archive', () async {
      final h = await _Store.create();
      await h.seed();
      await h.store.takeListedNow(h.token, [
        for (final s in _every) _item('i-$s', 'validating'),
      ]);
      final rows = await _rows(h.db);
      for (final s in _every) {
        final replaced = _followed.contains(s);
        expect(rows['i-$s']!.$1, replaced ? 'validating' : s, reason: s);
      }
    });

    test('a read that still waits for the file replaces nothing: a failed '
        'row whose file never arrived keeps its Retry', () async {
      final h = await _Store.create();
      await h.seed();
      for (final waiting in ['allocated', 'receiving', 'transferring']) {
        await h.store.takeListedNow(h.token, [
          for (final s in _every) _item('i-$s', waiting),
        ]);
      }
      final rows = await _rows(h.db);
      for (final s in _every) {
        expect(rows['i-$s']!.$1, s, reason: s);
      }
    });

    test('the review snapshot holds the reviewable items', () async {
      final h = await _Store.create();
      final api = FakeUploadsApi()
        ..onListItems = (batch, after) async => UploadItemPage.fromJson({
          'items': [for (final s in _every) itemJson('i-$s', state: s)],
          'next_after': null,
        });
      final review = UploadReview(
        api: api,
        intents: h.store,
        binding: h.binding,
        manager: _UnusedManager(),
        decisions: UploadDuplicateDecisions(),
      );
      final listed = {for (final i in await review.snapshot('b-1')) i.rawState};
      expect(listed, _reviewable);
    });

    test(
      'a review row offers Cancel and Play existing only when reviewable',
      () async {
        for (final s in _every) {
          final view = ReviewItemView.of(item: _item('i', s), online: true);
          expect(view.canCancel, _reviewable.contains(s), reason: s);
          expect(view.canPlayExisting, _reviewable.contains(s), reason: s);
        }
      },
    );

    test('Review tags is offered for the reviewable states', () async {
      for (final s in _every) {
        expect(offersReview(.of(s), null), _reviewable.contains(s), reason: s);
      }
    });
  });

  group('the two byte-waiting sets are listed only in the state table', () {
    // Every `{...}` or `[...]` literal in the code that lists states,
    // with those it holds, and the file it is in; the state table is outside.
    late final List<(String, Set<String>)> literals = () {
      final literal = RegExp(r'[\{\[][^{}\[\]]*[\}\]]');
      final name = RegExp(r'(?:UploadItemState)?\.(\w+)');
      return [
        for (final MapEntry(key: path, value: source) in libSources().entries)
          if (path != 'models/upload_item_state.dart' &&
              !path.endsWith('.g.dart'))
            for (final m in literal.allMatches(
              source.replaceAll(RegExp(r'//.*'), ''),
            ))
              (
                path.split('/').last,
                {for (final n in name.allMatches(m.group(0)!)) n.group(1)!},
              ),
      ];
    }();

    Set<String> files(Set<String> wanted) => {
      for (final (file, names) in literals)
        if (names.length == wanted.length && names.containsAll(wanted)) file,
    };

    test('"needs its bytes from this device" is listed nowhere else', () {
      expect(
        files({'allocating', 'needsReselect', 'allocated', 'transferring'}),
        isEmpty,
      );
      expect(UploadStateGroup.needsBytesHere.states, hasLength(4));
    });

    test('"still waiting for bytes" is listed nowhere else', () {
      expect(files({'needsReselect', 'allocated', 'transferring'}), isEmpty);
      expect(UploadStateGroup.waitingForBytes.states, hasLength(3));
    });
  });
}
