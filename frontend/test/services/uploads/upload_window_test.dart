// The window of unsent items: a stored batch is allocated only while fewer
// than `UploadManager.unsentWindow` allocated items are unsent, so a run of
// thousands of files keeps about two batches on the server. The size of a
// stored batch is the server's limit.
import 'package:drift/drift.dart' show Value;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/feature_blocks.dart';
import 'package:frontend/services/feature_providers.dart';
import 'package:frontend/services/uploads/upload_intent_store.dart';
import 'package:frontend/services/uploads/upload_item_rules.dart';
import 'package:frontend/services/uploads/upload_manager.dart';
import 'package:frontend/services/uploads/upload_preparation.dart';
import 'package:frontend/services/uploads/upload_source.dart';

import '../../helpers/server_binding.dart';
import '../../helpers/upload_manager_harness.dart';

Future<Map<String, int>> _perBatch(UploadHarness h, String state) async {
  final counts = <String, int>{};
  for (final r in await h.intents()) {
    if (r['last_state'] == state) {
      final b = r['batch_uuid'] as String;
      counts[b] = (counts[b] ?? 0) + 1;
    }
  }
  return counts;
}

/// Answers a digest for every file from its path, so no file is read: the
/// window is about batches, not bytes. Each path gets its own digest.
class _PreparedDigests implements PreparationShortcut {
  final _index = <String, int>{};
  @override
  Future<({String sha256, int length})?> lookup(
    String path,
    int length,
    int? mtimeMs,
  ) async => (
    sha256: _index
        .putIfAbsent(path, () => _index.length)
        .toRadixString(16)
        .padLeft(64, '0'),
    length: length,
  );
}

void main() {
  test('the window is 200 items', () {
    expect(UploadManager.unsentWindow, 200);
  });

  group('the window', _windowCases);
}

void _windowCases() {
  late UploadHarness h;

  setUp(() async {
    h = await UploadHarness.create(shortcut: _PreparedDigests());
    // No transfer slot: nothing is ever sent, so allocated items stay unsent.
    h.feature = const AdvertisedFeature(
      UploadsFeature(
        version: 1,
        limits: UploadLimits(maxFilesPerBatch: 100, receivesPerDevice: 0),
      ),
      fromCache: false,
    );
  });
  tearDown(() => h.dispose());

  test('one pass allocates two batches of 100 and no more while nothing is '
      'sent; each item sent lets the next batch go', () async {
    await verifyGate(h.gate, url: 'http://test', instanceId: h.instanceId);
    await h.settlePass();
    final sources = [
      for (var i = 0; i < 600; i++)
        FileUploadSource(
          path: '/window/f$i.flac',
          displayName: 'f$i.flac',
          length: 10,
        ),
    ];
    final result = await h.manager.addFiles(sources);
    await h.settlePass();

    // The batch size is the server's limit, unchanged by the window.
    expect(result.batchUuids, hasLength(6));
    final stored = await _perBatch(h, UploadIntentState.allocating);
    final allocated = await _perBatch(h, UploadIntentState.allocated);
    expect(
      [...stored.values, ...allocated.values],
      everyElement(100),
    );
    expect(allocated, hasLength(2));
    expect(stored, hasLength(4));
    expect(h.api.allocations, hasLength(2));

    // 100 of the allocated items are sent: one more batch is allocated.
    final first = allocated.keys.first;
    final sent = [
      for (final r in await h.intents())
        if (r['batch_uuid'] == first) r['item_uuid'] as String,
    ];
    await h.store.update(
      h.token,
      sent,
      lastState: const Value(ServerItemState.receiving),
    );
    h.manager.request('items sent');
    await h.settlePass();

    expect(h.api.allocations, hasLength(3));
    expect(await _perBatch(h, UploadIntentState.allocated), hasLength(2));
    expect(await _perBatch(h, UploadIntentState.allocating), hasLength(3));
  });

  test('the allocated items of a run waiting for its folder do not fill the '
      'window: a new batch is allocated after one pass', () async {
    await verifyGate(h.gate, url: 'http://test', instanceId: h.instanceId);
    await h.settlePass();
    final waiting = await h.runs.create(
      h.token,
      kind: UploadRunKind.folder,
      label: 'Music',
      rootPath: '${h.dir.path}/Music',
      autoImport: false,
      filesFound: UploadManager.unsentWindow,
    );
    await h.runs.update(
      h.token,
      waiting.runId,
      state: UploadRunState.needsFolder,
    );
    await h.store.insertAll(h.token, [
      for (var i = 0; i < UploadManager.unsentWindow; i++)
        NewUploadIntent(
          itemUuid: '${waiting.runId}-$i',
          batchUuid: 'b-${waiting.runId}-${i ~/ 100}',
          selectionIndex: i % 100,
          displayName: 'f$i.flac',
          runId: waiting.runId,
          descriptor: UploadSourceDescriptor(
            path: '${h.dir.path}/Music/f$i.flac',
            length: 5,
            sha256: 'ab' * 32,
            mtimeMs: null,
          ),
        ),
    ], state: ServerItemState.allocated);

    final result = await h.manager.addFiles([
      FileUploadSource(
        path: '/window/new.flac',
        displayName: 'new.flac',
        length: 11,
      ),
    ]);
    await h.settlePass();

    expect(result.batchUuids, hasLength(1));
    expect(h.api.allocations, hasLength(1));
    expect(
      await _perBatch(h, UploadIntentState.allocated),
      containsPair(result.batchUuids.single, 1),
    );
    expect((await h.runs.find(h.token, waiting.runId))!.state,
        UploadRunState.needsFolder);
  });
}
