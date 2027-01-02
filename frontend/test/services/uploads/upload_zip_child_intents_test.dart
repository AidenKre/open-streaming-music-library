// The files of an unpacked ZIP become local upload intents (children are
// ordinary items with `parent_item_uuid`, listed after their parent,
// `validating` as soon as the manifest exists; a review_ready child is
// reviewed and committed like any item). A child is adopted when
// the status poll lists it under a parent this sign-in uploaded (and by the
// review flow, through the same store method), so its review draft, its
// commit (DurableSubmission) and its status live where every other item's
// do. A child has no source on this device: it is never transferred (the
// server refuses a PUT to a child). The Uploads page lists children under
// their archive, not as rows of their own.
import 'package:drift/drift.dart' show Value;
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/dto/upload_dtos.dart';
import 'package:frontend/models/feature_blocks.dart';
import 'package:frontend/repositories/server_binding_repository.dart';
import 'package:frontend/services/feature_providers.dart';
import 'package:frontend/services/uploads/upload_intent_store.dart';
import 'package:frontend/services/uploads/upload_item_rules.dart';
import 'package:frontend/services/uploads/upload_polling.dart';
import 'package:frontend/services/uploads/upload_source.dart';
import 'package:frontend/services/uploads/uploads_overview.dart';

import '../../helpers/fake_clock.dart';
import '../../helpers/fake_uploads_api.dart';
import '../../helpers/server_binding.dart';
import '../../helpers/test_database.dart';
import '../../helpers/upload_intent_record.dart';
import '../../helpers/upload_manager_harness.dart';

Map<String, dynamic> _child(
  String uuid, {
  String parent = 'u-2',
  String batch = 'u-1',
  String state = 'validating',
  String name = 'disc1/01.flac',
}) => {
  ...itemJson(uuid, batchUuid: batch, state: state, filename: name),
  'parent_item_uuid': parent,
  'member_order_key': name,
  'kind': 'audio',
};

UploadIntentRecord _record(
  String uuid, {
  String? parent,
  String state = 'review_ready',
}) => intentRecord(
  uuid,
  batchUuid: 'b-1',
  parentItemUuid: parent,
  displayName: uuid,
  state: state,
  localBindingId: 'bind-1',
);

/// A harness whose binding is verified and whose database already holds the
/// local archive `u-2` of batch `u-1`, `validating` (as it is once its bytes
/// are on the server): no file is made, hashed or sent.
Future<UploadHarness> _archiveHarness(ValueListenable<bool> visible) async {
  final h = await UploadHarness.create(visible: visible);
  h.feature = const AdvertisedFeature(
    UploadsFeature(version: 1, limits: UploadLimits(receivesPerDevice: 1)),
    fromCache: false,
  );
  await h.store.insertAll(h.token, [
    const NewUploadIntent(
      itemUuid: 'u-2',
      batchUuid: 'u-1',
      selectionIndex: 0,
      displayName: 'album.zip',
      descriptor: UploadSourceDescriptor(
        path: '/seeded/album.zip',
        length: 9,
        sha256:
            '0000000000000000000000000000000000000000000000000000000000000000',
        mtimeMs: 1,
      ),
    ),
  ], state: .validating);
  await h.verify();
  return h;
}

void main() {
  _hiddenZipTests();
  late UploadHarness h;
  late ValueNotifier<bool> visible;

  /// Starts a poll harness: the page becomes visible while the server lists
  /// no batch and no item, and the page-entry pass that follows adopts
  /// nothing, so what a test scripts afterwards is only met by a tick.
  Future<void> startPolling() async {
    visible = ValueNotifier(false);
    h = await _archiveHarness(visible);
    visible.value = true;
    await h.pump();
    expect(await h.states(), {'u-2': 'validating'});
  }

  // The harness ends before the notifier it listens to is disposed.
  Future<void> endPolling() async {
    await h.dispose();
    visible.dispose();
  }

  void serverLists(List<Map<String, dynamic>> items) {
    h.api.onListItems = (batch, after) async =>
        UploadItemPage.fromJson({'items': items, 'next_after': null});
  }

  /// One visible tick: the armed timer asks for a pass, which reads the item
  /// page of `u-1`.
  Future<void> tick() async {
    final reads = h.api.calls.where((c) => c == 'listItems u-1').length;
    h.timers.fire(UploadPolling.visibleInterval);
    await h.manager.idle();
    expect(
      h.api.calls.where((c) => c == 'listItems u-1').length,
      greaterThan(reads),
      reason: 'the tick read the item page of u-1',
    );
  }

  Future<List<Map<String, Object?>>> rows() async => [
    for (final r
        in await h.db
            .customSelect(
              'SELECT item_uuid, parent_item_uuid, batch_uuid, display_name, '
              'last_state, source_path, local_binding_id '
              'FROM upload_intents ORDER BY item_uuid',
            )
            .get())
      r.data,
  ];

  test('the poll adopts the children listed under a local archive, with '
      'their parent, name and state, and no source', () async {
    await startPolling();
    addTearDown(endPolling);
    serverLists([
      itemJson('u-2', batchUuid: 'u-1', state: 'expanded'),
      _child('c-1', name: 'disc1/01.flac'),
      _child('c-2', name: 'disc1/02.flac', state: 'review_ready'),
    ]);

    await tick();

    final all = {for (final r in await rows()) r['item_uuid']: r};
    expect(all.keys, containsAll(['u-2', 'c-1', 'c-2']));
    expect(all['u-2']!['last_state'], 'expanded');
    expect(all['c-1']!['parent_item_uuid'], 'u-2');
    expect(all['c-1']!['batch_uuid'], 'u-1');
    expect(all['c-1']!['display_name'], 'disc1/01.flac');
    expect(all['c-1']!['last_state'], 'validating');
    expect(all['c-1']!['source_path'], isNull);
    expect(all['c-1']!['local_binding_id'], h.token);
    expect(all['c-2']!['last_state'], 'review_ready');
  });

  test(
    'an adopted child is polled like any item: its new state is stored',
    () async {
      await startPolling();
      addTearDown(endPolling);
      serverLists([
        itemJson('u-2', batchUuid: 'u-1', state: 'expanded'),
        _child('c-1'),
      ]);
      await tick();

      serverLists([
        itemJson('u-2', batchUuid: 'u-1', state: 'expanded'),
        _child('c-1', state: 'review_ready'),
      ]);
      await tick();

      expect((await h.states())['c-1'], 'review_ready');
    },
  );

  test(
    'adopting again never overwrites a child that is already tracked',
    () async {
      final db = testDatabase();
      final token = await seedTestBinding(db, reconciled: true);
      final store = UploadIntentStore(
        db: db,
        binding: ServerBindingRepository(db),
        clock: FakeClock(startUtcMs: 9000),
      );
      final child = UploadItem.fromJson(_child('c-1', state: 'review_ready'));
      await store.adoptChildren(token, [child]);
      await store.update(token, [
        'c-1',
      ], lastState: const Value('review_submitted'));

      await store.adoptChildren(token, [child]);

      expect((await store.find(token, 'c-1'))!.lastState, 'review_submitted');
    },
  );

  test('a child of an archive this device does not hold is not adopted; a '
      'listed file that has not ended is', () async {
    await startPolling();
    addTearDown(endPolling);
    serverLists([
      itemJson('u-2', batchUuid: 'u-1', state: 'expanded'),
      _child('c-9', parent: 'someone-elses-archive'),
      itemJson('x-1', batchUuid: 'u-1', state: 'review_ready'),
    ]);

    await tick();

    final ids = {for (final r in await rows()) r['item_uuid']};
    expect(ids, isNot(contains('c-9')));
    expect(ids, contains('x-1'));
  });

  test('a child is never transferred, even in a state a transfer starts '
      'from', () async {
    visible = ValueNotifier(false);
    h = await UploadHarness.create(visible: visible);
    addTearDown(endPolling);
    await h.verify();
    await h.store.adoptChildren(h.token, [
      UploadItem.fromJson(_child('c-1', state: 'allocated')),
    ]);
    final putsBefore = h.api.openPuts.length;
    final openedBefore = h.opened.length;

    h.manager.request('test', bypassBackoff: true);
    await h.manager.idle();

    expect(h.api.openPuts.length, putsBefore);
    expect(h.opened.length, openedBefore);
    expect(h.api.calls.where((c) => c.startsWith('putContent c-1')), isEmpty);
    // Not even a status query or a reselect: the child stays as it was.
    expect(h.api.calls.where((c) => c.endsWith(' c-1')), isEmpty);
    expect((await h.states())['c-1'], 'allocated');
  });

  test('the Uploads page lists an archive once, not its children', () {
    final overview = overviewOfIntents(
      intents: [
        _record('zip', state: 'expanded'),
        _record('c-1', parent: 'zip'),
        _record('c-2', parent: 'zip', state: 'imported'),
      ],
      progress: const {},
      availability: UploadsAvailability.available,
    );
    expect([for (final r in overview.rows) r.itemUuid], ['zip']);
    expect(overview.counts.total, 1);
    expect(overview.counts.readyForReview, 0);
  });
}

void _hiddenZipTests() {
  group('a ZIP unpacked while Uploads is hidden', () {
    test('its songs are followed until they are imported', () async {
      final visible = ValueNotifier(false);
      final h = await _archiveHarness(visible);
      addTearDown(() async {
        await h.dispose();
        visible.dispose();
      });
      final run = await h.runs.create(
        h.token,
        kind: UploadRunKind.files,
        label: 'album.zip',
        autoImport: true,
      );
      await h.runs.update(h.token, run.runId, state: UploadRunState.sending);
      await h.db.customStatement('UPDATE upload_intents SET run_id = ?', [
        run.runId,
      ]);

      var songState = 'validating';
      List<Map<String, dynamic>> items() => [
        itemJson('u-2', batchUuid: 'u-1', state: 'expanded'),
        _child('song', state: songState),
      ];
      h.api.onListBatches = (after) async => UploadBatchPage.fromJson({
        'batches': [
          {
            ...batchJson('u-1', itemCount: 2),
            'state_counts': {'expanded': 1, songState: 1},
          },
        ],
        'next_after': null,
      });
      h.api.onListItems = (batch, after) async =>
          UploadItemPage.fromJson({'items': items(), 'next_after': null});
      h.manager.request('start');
      await h.pump();

      for (final next in ['validating', 'committing', 'imported']) {
        songState = next;
        h.clock.advance(UploadPolling.hiddenInterval);
        h.timers.fire();
        await h.pump();
      }

      expect((await h.states())['song'], 'imported');
    });
  });
}
