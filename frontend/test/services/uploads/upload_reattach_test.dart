// A picked file that waits from an earlier upload joins it only while the
// server still has that upload's file waiting. It also joins an upload the
// server was not told of yet.
import 'dart:async';

import 'package:drift/drift.dart' show Value;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api/api_client.dart';
import 'package:frontend/models/dto/upload_dtos.dart';
import 'package:frontend/models/feature_blocks.dart';
import 'package:frontend/models/upload_item_state.dart';
import 'package:frontend/services/feature_providers.dart';
import 'package:frontend/services/uploads/upload_intent_store.dart';
import 'package:frontend/services/uploads/upload_item_rules.dart';
import 'package:frontend/services/uploads/upload_preparation.dart';
import 'package:frontend/services/uploads/upload_reattach.dart';
import 'package:frontend/services/uploads/upload_source.dart';
import 'package:frontend/services/uploads/upload_types.dart';

import '../../helpers/fake_uploads_api.dart';
import '../../helpers/run_async_until.dart';
import '../../helpers/upload_manager_harness.dart';

Future<UploadHarness> _harness() async {
  final h = await UploadHarness.create();
  addTearDown(h.dispose);
  await h.manager.quiesce();
  h.reattach = IntentReattachLookup(
    intents: h.store,
    bindingToken: () async => h.token,
  );
  h.manager = h.build();
  await h.verify();
  return h;
}

/// [count] files, each with a row `<batch>-<i>` of [batch] that waits for the
/// file to be picked again.
Future<List<FileUploadSource>> _waiting(
  UploadHarness h,
  String batch,
  int count, {
  UploadItemState state = UploadItemState.needsReselect,
}) async {
  final files = [
    for (var i = 0; i < count; i++) await h.file('$batch-$i', '$batch $i'),
  ];
  await h.store.insertAll(h.token, [
    for (final (i, file) in files.indexed)
      NewUploadIntent(
        itemUuid: '$batch-$i',
        batchUuid: batch,
        selectionIndex: i,
        displayName: file.displayName,
        descriptor: await UploadSourceDescriptor.of(file),
      ),
  ], state: state);
  return files;
}

UploadItemPage _page(
  String batch,
  Map<int, String> states, {
  String? nextAfter,
}) => UploadItemPage(
  items: [
    for (final MapEntry(key: i, value: state) in states.entries)
      UploadItem.fromJson(
        itemJson('$batch-$i', batchUuid: batch, state: state),
      ),
  ],
  nextAfter: nextAfter,
);

List<String> _asked(UploadHarness h) => [
  for (final call in h.api.calls)
    if (call.startsWith('listItems')) call,
];

/// The names of the files announced to the server as new ones.
List<String> _announced(UploadHarness h) => [
  for (final body in h.api.allocations)
    for (final name in RegExp('"filename":"([^"]*)"').allMatches(body))
      name.group(1)!,
];

Future<Map<String, UploadItemState>> _statesOf(
  UploadHarness h,
  String batch,
) async => {
  for (final row in await h.store.forBinding(h.token))
    if (row.batchUuid == batch) row.itemUuid: row.state,
};

void _endedTests() {
  test('files whose earlier upload expired are announced as new ones, and the '
      'server is asked once for all 20', () async {
    final h = await _harness();
    final files = await _waiting(h, 'old', 20);
    h.api.onListItems = (batch, _) async =>
        _page(batch, {for (var i = 0; i < 20; i++) i: 'expired'});

    final result = await h.manager.addFiles(files);
    await h.settlePass();

    expect(result.leftOut, isEmpty);
    expect(_announced(h), [for (final file in files) file.displayName]);
    expect(_asked(h), ['listItems old']);
    expect((await _statesOf(h, 'old')).values.toSet(), {
      UploadItemState.expired,
    });
  });

  test('only the files that ended on the server are new, also those on a '
      'later page; one it still waits for joins its earlier upload', () async {
    final h = await _harness();
    final files = [...await _waiting(h, 'a', 3), ...await _waiting(h, 'b', 1)];
    h.api.onListItems = (batch, after) async => switch ((batch, after)) {
      ('a', null) => _page('a', {
        0: 'cancelled',
        1: 'allocated',
      }, nextAfter: '1'),
      ('a', _) => _page('a', {2: 'expired'}),
      _ => _page('b', {0: 'cancelled'}),
    };

    final result = await h.manager.addFiles(files);
    await h.settlePass();

    expect(
      [for (final file in result.leftOut) (file.displayName, file.reason)],
      [('a-1', LeftOutReason.sentWithEarlierUpload)],
    );
    expect(_announced(h), ['a-0', 'a-2', 'b-0']);
    expect(_asked(h), ['listItems a', 'listItems a', 'listItems b']);
    final a = await _statesOf(h, 'a');
    expect(
      (a['a-0'], a['a-2']),
      (UploadItemState.cancelled, UploadItemState.expired),
    );
    expect(await _statesOf(h, 'b'), {'b-0': UploadItemState.cancelled});
  });

  test('files of an upload the server has forgotten are new ones', () async {
    final h = await _harness();
    final files = await _waiting(h, 'old', 2);
    h.api.onListItems = (_, _) async =>
        throw apiError(404, 'upload_batch_not_found', retryable: false);

    expect((await h.manager.addFiles(files)).leftOut, isEmpty);
    await h.settlePass();

    expect(_announced(h), ['old-0', 'old-1']);
    expect(_asked(h), ['listItems old']);
    final rows = await h.store.forBatches(h.token, {'old'}, {.expired});
    expect(
      [for (final row in rows) row.lastErrorCode],
      ['upload_batch_not_found', 'upload_batch_not_found'],
    );
  });
}

void _notAskedTests() {
  test('when the server cannot be asked the files join their earlier upload, '
      'and it is not asked again for each', () async {
    final h = await _harness();
    final files = await _waiting(h, 'old', 3);
    h.api.onListItems = (_, _) async =>
        throw NetworkException('unreachable', attemptsMade: 1);

    final result = await h.manager.addFiles(files);
    await h.settlePass();

    expect([
      for (final file in result.leftOut) file.reason,
    ], List.filled(3, LeftOutReason.sentWithEarlierUpload));
    expect(_announced(h), isEmpty);
    expect(_asked(h), ['listItems old']);
  });

  test('a Cancel while the server is asked ends the wait and adds no '
      'file', () async {
    final h = await _harness();
    final files = await _waiting(h, 'old', 1);
    h.api.onListItems = (_, _) => Completer<UploadItemPage>().future;
    final adding = h.manager.addFiles(files);
    await turnsUntil(
      () => _asked(h).isNotEmpty,
      reason: 'the server is asked for the earlier upload',
    );

    final run = (await h.runs.forBinding(h.token)).single;
    await h.manager.cancelRun(run.runId);

    expect((await adding).leftOut, isEmpty);
    expect(
      (await h.runs.find(h.token, run.runId))!.state,
      UploadRunState.cancelled,
    );
    expect(await _statesOf(h, 'old'), {'old-0': UploadItemState.needsReselect});
  });
}

/// 100 files to a batch, and none is sent.
const _noSending = AdvertisedFeature(
  UploadsFeature(
    version: 1,
    limits: UploadLimits(maxFilesPerBatch: 100, receivesPerDevice: 0),
  ),
  fromCache: false,
);

void _pickedAgainTests() {
  test('600 files picked again join their upload, also those the server was '
      'not told of yet', () async {
    final h = await _harness();
    h.feature = _noSending;
    final files = [
      for (var i = 0; i < 600; i++) await h.file('f$i', 'song $i'),
    ];
    await h.manager.addFiles(files);
    await h.settlePass();
    final first = await h.store.forBinding(h.token);
    final announced = [
      for (final row in first)
        if (row.state == UploadItemState.allocated) row,
    ];
    expect((announced.length, first.length), (200, 600));

    final again = await h.manager.addFiles(files);
    await h.settlePass();

    expect(await h.store.forBinding(h.token), hasLength(600));
    expect([
      for (final file in again.leftOut) file.reason,
    ], List.filled(600, LeftOutReason.sentWithEarlierUpload));
    expect(h.api.allocations, hasLength(2));
    expect(
      _asked(h),
      unorderedEquals({
        for (final row in announced) 'listItems ${row.batchUuid}',
      }),
    );
  });

  test('a file picked again replaces the lost copy of one that waits, not of '
      'one whose upload was cancelled', () async {
    final h = await _harness();
    h.offline = true;
    final first = await h.file('old/song.flac', 'song');
    await h.manager.addFiles([first]);
    await h.settlePass();
    await h.manager.cancelRun((await h.runs.forBinding(h.token)).single.runId);

    expect((await h.manager.addFiles([first])).leftOut, isEmpty);
    await h.settlePass();
    h.deleteFile(first);
    final again = await h.file('new/song.flac', 'song');
    final result = await h.manager.addFiles([again]);

    expect(
      [for (final file in result.leftOut) file.reason],
      [LeftOutReason.sentWithEarlierUpload],
    );
    final rows = await h.store.forBinding(h.token);
    expect(
      [for (final row in rows) (row.state, row.sourcePath)],
      unorderedEquals([
        (UploadItemState.cancelled, first.path),
        (UploadItemState.allocating, again.path),
      ]),
    );
    expect(_asked(h), isEmpty);

    final item = rows.singleWhere((r) => r.state == .allocating).itemUuid;
    h.offline = false;
    h.manager.request('online', bypassBackoff: true);
    await h.settlePass();
    expect(_announced(h), ['old/song.flac']);
    await h.api.putEntered(itemUuid: item);
    expect(h.opened, [again.path]);
  });

  test('a batch the server was not told of is asked for only once it '
      'was', () async {
    final h = await _harness();
    h.offline = true;
    await _waiting(h, 'old', 2, state: .allocating);
    final digests = {
      for (final row in await h.store.forBinding(h.token))
        row.itemUuid: (row.expectedSha256!, row.expectedLength!),
    };
    final lookup = ServerCheckedReattach(
      waiting: h.reattach,
      api: h.api,
      intents: h.store,
      bindingToken: h.token,
      stopped: () => Completer<void>().future,
    );
    Future<String?> find(String item) =>
        lookup.waitingIntentFor(digests[item]!.$1, digests[item]!.$2);

    expect(await find('old-0'), 'old-0');
    expect(_asked(h), isEmpty);
    await h.store.update(h.token, [
      'old-0',
      'old-1',
    ], lastState: Value(UploadItemState.allocated.wireName));
    h.api.onListItems = (batch, _) async =>
        _page(batch, {0: 'allocated', 1: 'expired'});

    expect(await find('old-1'), isNull);
    expect(_asked(h), ['listItems old']);
  });
}

void main() {
  _endedTests();
  _notAskedTests();
  _pickedAgainTests();
}
