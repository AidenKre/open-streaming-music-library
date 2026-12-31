// A folder upload that is continued after the server let some of its waiting
// files expire.
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/dto/upload_dtos.dart';
import 'package:frontend/services/uploads/upload_files_done.dart';
import 'package:frontend/services/uploads/upload_folder_walk.dart';
import 'package:frontend/services/uploads/upload_item_rules.dart';
import 'package:frontend/services/uploads/upload_preparation.dart';
import 'package:frontend/services/uploads/upload_run_store.dart';
import 'package:frontend/services/uploads/uploads_overview.dart';

import '../../helpers/devices.dart';
import '../../helpers/fake_uploads_api.dart';
import '../../helpers/upload_manager_harness.dart';

void main() {
  _expiredFolderTests();
}

/// Each row's file name and state, marked "off" when it was taken off the
/// list.
Future<List<String>> _rows(UploadHarness h) async => [
  for (final r
      in await h.db
          .customSelect(
            'SELECT display_name, last_state, dismissed FROM upload_intents '
            'ORDER BY display_name, created_at',
          )
          .get())
    '${r.read<String>('display_name')} ${r.read<String>('last_state')}'
        '${r.read<bool>('dismissed') ? ' off' : ''}',
];

void _expiredFolderTests() {
  test('a folder chosen again after its files expired sends each of them once '
      'as a new one, and once only when it is chosen again', () async {
    final h = await UploadHarness.create();
    addTearDown(h.dispose);
    h.capabilities = macDevice;
    h.shortcut = IntentPreparationShortcut(
      intents: h.store,
      bindingToken: () async => h.token,
    );
    h.reattach = IntentReattachLookup(
      intents: h.store,
      bindingToken: () async => h.token,
    );
    await h.manager.quiesce();
    h.manager = h.build()..start();
    final folder = Directory('${h.dir.path}/Music')..createSync();
    final added = await h.manager.addFolder(
      folder.path,
      FolderWalkResult(
        audioFiles: [
          for (final name in ['a', 'b', 'c'])
            File('${folder.path}/$name.flac')..writeAsStringSync(name * 3),
        ],
        bytesFound: 9,
        otherFiles: 0,
      ),
      autoImport: false,
    );
    final runId = (await h.runs.forBinding(h.token)).single.runId;
    final items = {
      for (final r in await h.store.forRun(h.token, runId))
        r.displayName: r.itemUuid,
    };
    // a's end was already mirrored here; the server alone knows of b's; c
    // still waits there.
    for (final (name, state) in [
      ('a.flac', 'expired'),
      ('b.flac', 'allocated'),
      ('c.flac', 'allocated'),
    ]) {
      await h.store.update(h.token, [items[name]!], lastState: Value(state));
    }
    await h.db.customStatement(
      'UPDATE durable_submissions SET state = ? WHERE operation_uuid = ?',
      ['accepted', added.batchUuids.single],
    );
    String stateThere(String item) =>
        item == items['c.flac'] ? 'allocated' : 'expired';
    h.api.onListItems = (batch, after) async => UploadItemPage.fromJson({
      'items': [
        for (final (i, item) in items.values.indexed)
          itemJson(item, state: stateThere(item), selectionIndex: i),
      ],
      'next_after': null,
    });
    h.api.onGetItem = (item) async =>
        UploadItem.fromJson(itemJson(item, state: stateThere(item)));
    await h.verify();
    h.clock.advance(const Duration(days: 8));

    Future<UploadRun> chooseAgain() async {
      expect(await h.manager.continueFolderRun(runId, folder.path), isNotNull);
      return (await h.runs
              .watchForBinding(h.token)
              .firstWhere((runs) => runs.single.state == 'sending'))
          .single;
    }

    await h.runs.update(h.token, runId, state: UploadRunState.needsFolder);
    final run = await chooseAgain();

    expect(run.filesPrepared, 3);
    final counts = await h.store.runCounts(h.token);
    expect(
      UploadRunSummary(run, counts[runId]!).filesDone,
      0,
      reason: 'two files have a second row, and none is sent',
    );
    final once = await _rows(h);
    expect(
      [for (final row in once) row.split('.').first],
      [
        'a', 'a', 'b', 'b', 'c', //
      ],
    );
    expect(once.where((row) => row.endsWith('expired off')), hasLength(2));
    expect(once.where((row) => row.contains('expired')), hasLength(2));

    await h.runs.update(h.token, runId, state: UploadRunState.needsFolder);
    final again = await chooseAgain();
    expect(again.filesPrepared, 3);
    expect(again.leftOut ?? 0, 0, reason: 'the newer rows are the ones found');
    expect(await _rows(h), hasLength(5));

    for (final name in ['a', 'b']) {
      File('${folder.path}/$name.flac').deleteSync();
    }
    await h.runs.update(h.token, runId, state: UploadRunState.needsFolder);
    final fewer = await chooseAgain();
    final left = await h.store.runCounts(h.token);
    expect(fewer.filesFound, 1);
    expect(UploadRunSummary(fewer, left[runId]!).filesDone, 0);
  });
}
