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

UploadRunEnds _ends(
  UploadHarness h, {
  Set<String> stopped = const {},
  void Function()? requestPass,
}) => UploadRunEnds(
  intents: h.store,
  runs: h.runs,
  binding: h.binding,
  isStopped: stopped.contains,
  isCancelled: (_) => false,
  requestPass: requestPass ?? () {},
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

void _refusedTests() {
  test('a state that could not be written is asked for again and written by '
      'the next pass, unless the run was stopped meanwhile', () async {
    final h = await UploadHarness.create();
    addTearDown(h.dispose);
    final folder = await _run(h);
    final selection = await _run(h, kind: UploadRunKind.files);
    final stopped = await _run(h);
    final stops = <String>{};
    var passes = 0;
    final ends = _ends(h, stopped: stops, requestPass: () => passes++);
    await h.db.customStatement(
      'CREATE TRIGGER refuse_runs BEFORE UPDATE ON upload_runs '
      "BEGIN SELECT RAISE(ABORT, 'refused'); END",
    );
    for (final run in [folder, selection, stopped]) {
      await ends.preparationBrokeOff(h.token, run);
    }
    expect(passes, 3);
    await expectLater(ends.endOwed(), throwsA(anything));

    await h.db.customStatement('DROP TRIGGER refuse_runs');
    stops.add(stopped.runId);
    await ends.endOwed();

    expect(await _stateOf(h, folder), UploadRunState.needsFolder);
    expect(await _stateOf(h, selection), UploadRunState.cancelled);
    expect(await _stateOf(h, stopped), UploadRunState.preparing);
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
  _refusedTests();
  _stoppedTests();
}
