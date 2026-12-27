// A picked file that waits from an earlier upload joins it only while the
// server still has that upload's file waiting.
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api/api_client.dart';
import 'package:frontend/models/dto/upload_dtos.dart';
import 'package:frontend/models/upload_item_state.dart';
import 'package:frontend/services/uploads/upload_intent_store.dart';
import 'package:frontend/services/uploads/upload_item_rules.dart';
import 'package:frontend/services/uploads/upload_preparation.dart';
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
  int count,
) async {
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
  ], state: .needsReselect);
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

void main() {
  _endedTests();
  _notAskedTests();
}
