// What becomes of an upload whose preparation broke off.
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/services/uploads/upload_item_rules.dart';
import 'package:frontend/services/uploads/upload_run_ends.dart';
import 'package:frontend/services/uploads/upload_run_store.dart';

import '../../helpers/upload_manager_harness.dart';

Future<UploadRun> _run(
  UploadHarness h, {
  String kind = UploadRunKind.folder,
  String state = UploadRunState.preparing,
}) async {
  final run = await h.runs.create(
    h.token,
    kind: kind,
    label: 'Music',
    rootPath: kind == UploadRunKind.folder ? '/Music' : null,
    autoImport: false,
    filesFound: 3,
    bytesFound: 9,
  );
  await h.runs.update(h.token, run.runId, state: state);
  return run;
}

UploadRunEnds _ends(UploadHarness h, {Set<String> stopped = const {}}) =>
    UploadRunEnds(
      intents: h.store,
      runs: h.runs,
      binding: h.binding,
      isStopped: stopped.contains,
      isCancelled: (_) => false,
      requestPass: () {},
      onRunDone: () {},
    );

Future<String> _stateOf(UploadHarness h, UploadRun run) async =>
    (await h.runs.find(h.token, run.runId))!.state;

void _goingOnTests() {
  test('a folder waits to be picked again and a selection is '
      'cancelled', () async {
    final h = await UploadHarness.create();
    addTearDown(h.dispose);
    final folder = await _run(h);
    final selection = await _run(h, kind: UploadRunKind.files);

    await _ends(h).preparationBrokeOff(h.token, folder);
    expect(await _stateOf(h, folder), UploadRunState.needsFolder);
    expect(await _stateOf(h, selection), UploadRunState.preparing);

    await _ends(h).preparationBrokeOff(h.token, selection);
    expect(await _stateOf(h, selection), UploadRunState.cancelled);
  });

  test('a state that cannot be written is no error of its own', () async {
    final h = await UploadHarness.create();
    addTearDown(h.dispose);
    final folder = await _run(h);
    await h.binding.rotate();

    await _ends(h).preparationBrokeOff(h.token, folder);

    expect(await _stateOf(h, folder), UploadRunState.preparing);
  });
}

void _stoppedTests() {
  for (final state in [
    UploadRunState.cancelled,
    UploadRunState.stoppedAtLimit,
    UploadRunState.preparing,
  ]) {
    test('a folder stopped meanwhile stays $state', () async {
      final h = await UploadHarness.create();
      addTearDown(h.dispose);
      final folder = await _run(h, state: state);

      await _ends(
        h,
        stopped: {folder.runId},
      ).preparationBrokeOff(h.token, folder);

      expect(await _stateOf(h, folder), state);
    });
  }
}

void main() {
  _goingOnTests();
  _stoppedTests();
}
