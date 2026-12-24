// Every copy of "ended" and every spelling of "reviewable" is shown to hold
// exactly the same members, by what it does, over every state name. A wrong
// member in an `onlyIfStateIn` guard lets a late read overwrite a newer local
// state, so each copy is checked through its own behaviour. The expected sets
// are written here by hand, never taken from production code.
import 'package:drift/drift.dart'
    show QueryExecutor, QueryInterceptor, TransactionExecutor, Value, Variable;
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

void main() {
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

    // A reviewable row also takes `failed`: reads are not ordered against
    // each other, and a failed row takes a reviewable read, so between the
    // two the read that lands last wins and a late read is taken back by the
    // next read.
    test('a reviewable row takes the state of a read only when that state '
        'ended or failed', () async {
      final h = await _Store.create();
      await h.write({
        for (final reviewable in _reviewable)
          for (final s in _every) 'i-$reviewable-$s': reviewable,
      });
      for (final reviewable in _reviewable) {
        for (final s in _every) {
          await h.store.mirrorReviewStates(h.token, [
            _item('i-$reviewable-$s', s),
          ]);
        }
      }
      final rows = await _rows(h.db);
      for (final reviewable in _reviewable) {
        for (final s in _every) {
          expect(
            rows['i-$reviewable-$s']!.$1,
            _ended.contains(s) || s == 'failed' ? s : reviewable,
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
      await h.store.mirrorReviewStates(h.token, [
        for (var i = 0; i < 100; i++) _item('i-$i', 'imported'),
      ]);
      expect(h.counter.begun, 1);
      final rows = await _rows(h.db);
      expect(rows.keys.toSet(), {for (var i = 0; i < 100; i++) 'i-$i'});
      expect(rows.values.every((r) => r.$1 == 'imported'), isTrue);
    });

    test('a late ready read over a failed row is taken back by the next '
        'read', () async {
      final h = await _Store.create();
      await h.store.insertAll(h.token, [_new('i-1')], state: .failed);
      // A read that began while the item was still ready lands late.
      await h.store.mirrorReviewStates(h.token, [_item('i-1', 'review_ready')]);
      expect((await _rows(h.db))['i-1']!.$1, 'review_ready');
      // The next read says what the server holds now.
      await h.store.mirrorReviewStates(h.token, [_item('i-1', 'failed')]);
      expect((await _rows(h.db))['i-1']!.$1, 'failed');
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

    // The mirror rule: a failed or unpacked row also follows the server's read
    // when the page opens.
    test('an ended read replaces a row only while it is reviewable, failed, '
        'unpacked or waiting for another device', () async {
      final h = await _Store.create();
      await h.seed();
      await h.store.mirrorReviewStates(h.token, [
        for (final s in _every) _item('i-$s', 'expired'),
      ]);
      final rows = await _rows(h.db);
      for (final s in _every) {
        final replaced =
            _reviewable.contains(s) ||
            const {'on_other_device', 'failed', 'expanded'}.contains(s);
        expect(rows['i-$s']!.$1, replaced ? 'expired' : s, reason: s);
      }
    });

    test('a read past the file that has not ended replaces only a failed '
        'row or one waiting for another device', () async {
      final h = await _Store.create();
      await h.seed();
      await h.store.mirrorReviewStates(h.token, [
        for (final s in _every) _item('i-$s', 'validating'),
      ]);
      final rows = await _rows(h.db);
      for (final s in _every) {
        final replaced = const {'on_other_device', 'failed'}.contains(s);
        expect(rows['i-$s']!.$1, replaced ? 'validating' : s, reason: s);
      }
    });

    test('a read that still waits for the file replaces nothing: a failed '
        'row whose file never arrived keeps its Retry', () async {
      final h = await _Store.create();
      await h.seed();
      for (final waiting in ['allocated', 'receiving', 'transferring']) {
        await h.store.mirrorReviewStates(h.token, [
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

  group('the two byte-waiting sets are written once', () {
    // Every `{...}` or `[...]` literal in the upload code that lists states,
    // with those it holds, and the file it is in. The state table is not
    // among them: no other file may list one of its groups by hand.
    late final List<(String, Set<String>)> literals = () {
      final literal = RegExp(r'[\{\[][^{}\[\]]*[\}\]]');
      final name = RegExp(r'(?:UploadItemState)?\.(\w+)');
      return [
        for (final MapEntry(key: path, value: source) in libSources().entries)
          if (path.endsWith('.dart') &&
              (path.startsWith('services/uploads/') ||
                  path.startsWith('ui/uploads/')))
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

    test('"needs its bytes from this device" is listed in one file', () {
      expect(
        files({'allocating', 'needsReselect', 'allocated', 'transferring'}),
        isEmpty,
      );
      expect(UploadStateGroup.needsBytesHere.states.wireNames.toSet(), {
        'allocating',
        'needs_reselect',
        'allocated',
        'transferring',
      });
    });

    test('"still waiting for bytes" is listed in one file', () {
      expect(files({'needsReselect', 'allocated', 'transferring'}), isEmpty);
      expect(UploadStateGroup.waitingForBytes.states.wireNames.toSet(), {
        'needs_reselect',
        'allocated',
        'transferring',
      });
    });
  });
}
