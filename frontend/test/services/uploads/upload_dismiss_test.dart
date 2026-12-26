// What a dismissed file goes through afterwards: a restart, a new read of the
// server's list, and its folder picked again.
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:flutter/foundation.dart' show ValueNotifier;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/dto/upload_dtos.dart';
import 'package:frontend/services/uploads/upload_folder_walk.dart';

import '../../helpers/devices.dart';
import '../../helpers/fake_uploads_api.dart';
import '../../helpers/upload_intent_record.dart' show newIntent;
import '../../helpers/upload_manager_harness.dart';

/// The app starts again on the same database, with the server verified.
Future<void> _restart(UploadHarness h) async {
  await h.manager.quiesce();
  h.manager = h.build()..start();
  await h.verify();
}

void main() {
  _serverListTests();
  _folderTests();
}

void _serverListTests() {
  test('a dismissed file stays off the list after a restart and a new read of '
      "the server's list", () async {
    final visible = ValueNotifier(false);
    final h = await UploadHarness.create(visible: visible);
    addTearDown(h.dispose);
    await h.store.insertAll(h.token, [
      newIntent('dismissed'),
      newIntent('kept', index: 1),
    ], state: .imported);
    h.api.onListBatches = (after) async => UploadBatchPage.fromJson({
      'batches': [batchJson('b-1', itemCount: 3)],
      'next_after': null,
    });
    h.api.onListItems = (batch, after) async => UploadItemPage.fromJson({
      'items': [
        itemJson('dismissed', state: 'imported'),
        itemJson('kept', state: 'imported', selectionIndex: 1),
        itemJson('new', state: 'review_ready', selectionIndex: 2),
      ],
      'next_after': null,
    });

    await h.manager.dismiss('dismissed');
    await _restart(h);
    visible.value = true;
    await h.pump();

    final listed = await h.store.page(h.token, offset: 0, limit: 10);
    expect([for (final r in listed) r.itemUuid], ['kept', 'new']);
  });
}

void _folderTests() {
  test('a dismissed file of a folder that is picked again is not sent again, '
      'and its run still counts it', () async {
    final h = await UploadHarness.create();
    addTearDown(h.dispose);
    h.capabilities = macDevice;
    final folder = Directory('${h.dir.path}/Music')..createSync();
    await h.manager.addFolder(
      folder.path,
      FolderWalkResult(
        audioFiles: [
          for (final name in ['a.flac', 'b.flac'])
            File('${folder.path}/$name')..writeAsStringSync(name),
        ],
        bytesFound: 12,
        otherFiles: 0,
      ),
      autoImport: false,
    );
    final runId = (await h.runs.forBinding(h.token)).single.runId;
    Future<Map<String, String>> itemOf() async => {
      for (final r in await h.store.forRun(h.token, runId))
        r.displayName: r.itemUuid,
    };
    final items = await itemOf();
    final dismissed = items['a.flac']!;
    final waiting = items['b.flac']!;
    for (final (item, state) in [
      (dismissed, 'cancelled'),
      (waiting, 'needs_reselect'),
    ]) {
      await h.store.update(h.token, [item], lastState: Value(state));
    }
    await h.manager.dismiss(dismissed);
    await _restart(h);

    expect(await h.manager.continueFolderRun(runId, folder.path), isNotNull);
    await h.runs
        .watchForBinding(h.token)
        .firstWhere((runs) => runs.single.state == 'sending');
    await h.api.putEntered(itemUuid: waiting);

    expect(await itemOf(), items);
    expect([for (final put in h.api.puts) put.itemUuid], [waiting]);
    expect(h.api.allocations, isEmpty);
    expect((await h.runs.find(h.token, runId))!.filesPrepared, 2);
  });
}
