// A folder run keeps the folder's path on the device: the path appears in no
// request body (the allocation's label included) and in no log line.
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/services/uploads/upload_preparation.dart';

import '../../helpers/server_binding.dart';
import '../../helpers/upload_manager_harness.dart';

void main() {
  late UploadHarness h;
  late List<String?> logged;

  setUp(() async {
    h = await UploadHarness.create();
    h.known = ApiServerKnownFiles(api: h.api);
    h.shortcut = IntentPreparationShortcut(
      intents: h.store,
      bindingToken: () async => h.token,
    );
    h.reattach = IntentReattachLookup(
      intents: h.store,
      bindingToken: () async => h.token,
    );
    await h.manager.quiesce();
    h.manager = h.build();
    logged = [];
    final saved = debugPrint;
    debugPrint = (String? message, {int? wrapWidth}) => logged.add(message);
    addTearDown(() => debugPrint = saved);
  });
  tearDown(() => h.dispose());

  test('a whole folder run puts the folder\'s path in no request and no log '
      'line', () async {
    final root = Directory('${h.dir.path}/Secret Music Folder/Albums')
      ..createSync(recursive: true);
    File('${root.path}/one.flac').writeAsStringSync('abc');
    File('${root.path}/two.flac').writeAsStringSync('abcd');
    await verifyGate(h.gate, url: 'http://test', instanceId: h.instanceId);
    await h.settlePass();

    final walk = await h.manager.walkFolder(root.parent.path);
    await h.manager.addFolder(root.parent.path, walk, autoImport: false);
    await h.pump();

    expect(h.api.allocations, hasLength(1));
    final sent = [
      ...h.api.allocations,
      for (final c in h.api.calls) c,
    ];
    expect(sent.join('\n'), contains('one.flac'));
    for (final text in [...sent, ...logged.map((l) => l ?? '')]) {
      expect(text, isNot(contains(h.dir.path)));
      expect(text, isNot(contains(root.path)));
      expect(text, isNot(contains(root.parent.path)));
    }
    final label = (await h.db
        .customSelect('SELECT label FROM upload_runs')
        .getSingle())
        .read<String>('label');
    expect(label, 'Secret Music Folder');
    expect(h.api.allocations.single, isNot(contains('Secret Music Folder')));
  });
}
