// A folder is read only with the server's list of audio kinds.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/feature_blocks.dart';
import 'package:frontend/services/feature_providers.dart';
import 'package:frontend/services/uploads/upload_item_rules.dart';
import 'package:frontend/services/uploads/upload_run_store.dart';
import 'package:frontend/services/uploads/upload_types.dart';

import '../../helpers/upload_manager_harness.dart';

const _noList = AdvertisedFeature(
  UploadsFeature(version: 1, limits: UploadLimits(receivesPerDevice: 0)),
  fromCache: false,
);

const _flacOnly = AdvertisedFeature(
  UploadsFeature(
    version: 1,
    limits: UploadLimits(receivesPerDevice: 0),
    audioExtensions: ['flac'],
  ),
  fromCache: false,
);

void _pickedFolderTests() {
  test('while the list cannot be read no folder is opened and uploads are '
      'unavailable', () async {
    final h = await UploadHarness.create();
    addTearDown(h.dispose);
    for (final feature in [_noList, null]) {
      h.feature = feature;
      // A folder that is not there: reading it would say so instead.
      await expectLater(
        h.manager.walkFolder('${h.dir.path}/Missing'),
        throwsA(isA<UploadsUnavailable>()),
      );
    }
  });
}

void _interruptedFolderTests() {
  test('an interrupted folder upload keeps preparing while the list cannot be '
      'read, and goes on with the list', () async {
    final h = await UploadHarness.create();
    addTearDown(h.dispose);
    final root = Directory('${h.dir.path}/Music')..createSync();
    File('${root.path}/b.mp3').writeAsStringSync('bbbb');
    File('${root.path}/a.flac').writeAsStringSync('aaa');
    final run = await h.runs.create(
      h.token,
      kind: UploadRunKind.folder,
      label: 'Music',
      rootPath: root.path,
      autoImport: false,
      filesFound: 1,
      bytesFound: 3,
    );
    h.feature = _noList;

    h.manager.start();
    await h.pump();

    expect(
      (await h.runs.find(h.token, run.runId))!.state,
      UploadRunState.preparing,
    );
    expect(await h.intents(), isEmpty);

    h.feature = _flacOnly;
    final prepared = h.runs
        .watchForBinding(h.token)
        .firstWhere((runs) => runs.single.state != UploadRunState.preparing);
    h.manager.request('online', bypassBackoff: true);

    expect((await prepared).single.state, UploadRunState.sending);
    expect(
      [for (final i in await h.store.forBinding(h.token)) i.displayName],
      ['a.flac'],
    );
  });
}

void main() {
  _pickedFolderTests();
  _interruptedFolderTests();
}
