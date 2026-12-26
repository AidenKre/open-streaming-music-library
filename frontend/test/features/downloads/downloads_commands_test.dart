import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/downloads/downloads_viewmodel.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/destination_payloads.dart';
import 'package:frontend/services/download/download_queue.dart';

import '../../helpers/run_async_until.dart';
import 'downloads_harness.dart';

const _gone = 'This track is no longer in your library.';
const _notTriedAgain = "Couldn't queue the download.";
const _notQueued = "Couldn't queue re-download.";
const _isQueued = 'Re-download queued';

void main() {
  _destinationTests();
  _cancelTests();
  _tryAgainTests();
  _redownloadChangedTests();
  _dismissTests();
  _redownloadDamagedTests();
  _deleteDamagedTests();
  _leftPageTests();
  _logTests();
}

/// Waits until as many toasts as [texts] are told, and expects these.
Future<void> _expectToasts(DownloadsHarness h, List<String> texts) async {
  await turnsUntil(
    () => h.toasts.length >= texts.length,
    reason: '$texts after ${h.toastTexts}',
  );
  expect(h.toastTexts, texts);
}

void _destinationTests() {
  test('Download music opens the library to pick what to download', () async {
    final h = await DownloadsHarness.create();
    await h.open();
    h.commands.pressDownloadMusic();
    expect(h.destinations, const [OpenLibrary(pick: PickPurpose.download)]);
  });
}

void _cancelTests() {
  test('Cancel takes away the one track, waiting or running, also one that '
      'started since the page was drawn, and none that has ended', () async {
    final h = await DownloadsHarness.create();
    h.downloads.put([
      ofMoth('m3'),
      job('d', status: const Active()),
      ofMoth('m2'),
      job('c'),
      job('b', status: failed),
    ]);
    await h.open();
    final commands = h.commands;
    commands
      ..pressCancel('b')
      ..pressCancel('d');
    await h.shows((state) => state.active.isEmpty);
    expect(h.downloads.ids, ['m3', 'm2', 'c', 'b']);

    commands.pressCancel('m3');
    await h.shows((state) => state.queuedCount == 2);
    expect(h.downloads.ids, ['m2', 'c', 'b']);

    h.downloads.put([
      for (final waiting in h.downloads.state.jobs)
        waiting.uuidId == 'c' ? waiting.withStatus(const Active()) : waiting,
    ]);
    commands.pressCancel('c');
    await h.shows((state) => state.activeCount + state.queuedCount == 1);
    expect(h.downloads.ids, ['m2', 'b']);
  });

  test('Cancel on the row of an album takes away its waiting tracks at once, '
      'and leaves its other ones and those of other albums', () async {
    final h = await DownloadsHarness.create();
    h.downloads.put([
      ofMoth('m5', status: failed),
      ofAir('a2'),
      ofMoth('m4'),
      ofMoth('m3', status: const Active()),
      ofMoth('m2'),
      job('n1'),
      ofAir('a1'),
      ofMoth('m1'),
    ]);
    await h.open();
    var changes = 0;
    h.downloads.addListener(() => changes++);
    h.commands.pressCancelAlbum(9);
    await h.shows((state) => state.queuedCount == 3);
    expect(h.downloads.ids, ['m5', 'a2', 'm3', 'n1', 'a1']);
    expect(changes, 1);
  });

  test('Clear empties the finished list only', () async {
    final h = await DownloadsHarness.create();
    h.downloads.put([
      job('d', status: const Completed(sizeBytes: 5)),
      job('c', status: const Active()),
      job('b', status: refused),
      job('a'),
    ]);
    await h.open();
    h.commands.pressClear();
    final state = await h.shows((state) => state.finished.isEmpty);
    expect((state.activeCount, state.queuedCount), (1, 1));
  });
}

void _tryAgainTests() {
  test('Try again asks for the one failed track, and says so when the library '
      'no longer has it or it could not be queued', () async {
    final h = await DownloadsHarness.create();
    h.downloads.put([job('b', status: failed), job('a', status: failed)]);
    await h.open();
    // Queued again: nothing is told.
    h.commands.pressTryAgain('a');
    h.downloads.isInLibrary = false;
    h.commands.pressTryAgain('b');
    await _expectToasts(h, [_gone]);
    expect(h.downloads.calls, ['retry a', 'retry b']);
    expect(h.state.finished, hasLength(2));
    expect(h.failures.lines, isEmpty);

    h.downloads.error = StateError('disk');
    h.commands.pressTryAgain('b');
    await _expectToasts(h, [_gone, _notTriedAgain]);
  });

  test('Try again does nothing where it is not offered', () async {
    final h = await DownloadsHarness.create(offline: true);
    h.downloads.put([
      job('c', status: refused),
      job('b', status: const Completed(sizeBytes: 5)),
      job('a', status: failed),
    ]);
    await h.open();
    h.commands.pressTryAgain('a');
    h.goOnline();
    await h.container.pump();
    h.commands
      ..pressTryAgain('c')
      ..pressTryAgain('b')
      ..pressTryAgain('a');
    expect(h.downloads.calls, ['retry a']);
  });
}

void _redownloadChangedTests() {
  test('a changed track is downloaded again on its own, and the toast says '
      'whether it is queued', () async {
    final h = await DownloadsHarness.create();
    await h.keep('t6', changed: true);
    await h.keep('t5', changed: true);
    await h.open();
    h.commands.pressRedownloadChanged('t5');
    await _expectToasts(h, [_isQueued]);
    h.downloads.notQueued = 1;
    h.commands.pressRedownloadChanged('t6');
    await _expectToasts(h, [_isQueued, _notQueued]);
    expect(h.downloads.calls, ['changed t5 else 192', 'changed t6 else 192']);
    expect(h.failures.lines, isEmpty);
  });

  test('all changed tracks but those that wait or run already are downloaded '
      'again in one go, and the toast counts those not queued', () async {
    final h = await DownloadsHarness.create();
    for (final uuid in const ['t6', 't5', 't4', 't3']) {
      await h.keep(uuid, changed: true);
    }
    h.downloads.put([
      job('t5'),
      job('t4', status: const Active()),
      job('t3', status: const Completed(sizeBytes: 5)),
    ]);
    await h.open();
    h.downloads.notQueued = 1;
    h.commands.pressRedownloadAllChanged();
    await _expectToasts(h, ["Couldn't queue re-download for 1 of 2 tracks."]);
    expect(h.downloads.calls, ['changed t6,t3 else 192']);

    h.downloads.notQueued = 0;
    h.commands.pressRedownloadAllChanged();
    await turnsUntil(() => h.toasts.length == 2, reason: 'the second toast');
    expect(h.toastTexts.last, _isQueued);
  });

  test('a re-download does nothing where it is not offered', () async {
    final h = await DownloadsHarness.create(offline: true);
    await h.keep('t6', changed: true);
    await h.keep('t5', changed: true);
    await h.keep('t2', damaged: true);
    h.downloads.put([job('t6')]);
    await h.open();
    void pressAll() => h.commands
      ..pressRedownloadChanged('t6')
      ..pressRedownloadChanged('t5')
      ..pressRedownloadAllChanged()
      ..pressRedownloadDamaged('t2')
      ..pressRedownloadAllDamaged();
    pressAll();
    expect(h.downloads.calls, isEmpty);

    h.goOnline();
    h.downloads.put([job('t6'), job('t5'), job('t2')]);
    await h.container.pump();
    pressAll();
    expect(h.downloads.calls, isEmpty);

    h.downloads.put([job('t6')]);
    await h.container.pump();
    h.commands
      ..pressRedownloadChanged('t5')
      ..pressRedownloadDamaged('t2');
    await _expectToasts(h, [_isQueued]);
    expect(h.downloads.calls, ['changed t5 else 192', 'damaged t2 else 192']);
  });
}

List<String> _changedIds(DownloadsState state) => [
  for (final row in state.changed) row.id,
];

void _dismissTests() {
  test('Dismiss takes the one track off the changed ones, and its file '
      'stays', () async {
    final h = await DownloadsHarness.create();
    await h.keep('t6', changed: true);
    await h.keep('t5', changed: true);
    await h.open();
    h.commands.pressDismissChanged('t6');
    final state = await h.shows((state) => state.changed.length == 1);
    expect(_changedIds(state), ['t5']);
    expect(state.usage!.trackCount, 2);
  });

  test('Dismiss all leaves a changed track that the page did not have '
      'yet', () async {
    final h = await DownloadsHarness.create();
    await h.keep('t6', changed: true);
    await h.keep('t5', changed: true);
    await h.open();
    final gate = Completer<void>();
    h.reads.changedGate = gate.future;
    await h.keep('t4', changed: true);
    expect(_changedIds(h.state), ['t6', 't5']);
    h.commands.pressDismissAllChanged();
    gate.complete();
    final state = await h.shows((state) => !_changedIds(state).contains('t6'));
    expect(_changedIds(state), ['t4']);
  });

  test('a dismiss that cannot be stored is told, and the tracks stay among the '
      'changed ones', () async {
    final h = await DownloadsHarness.create();
    await h.keep('t6', changed: true);
    await h.keep('t5', changed: true);
    await h.open();
    await h.db.customStatement(
      'CREATE TRIGGER refuse_dismiss '
      'BEFORE UPDATE OF stale_dismissed_at_revision ON tracks '
      "BEGIN SELECT RAISE(ABORT, 'disk I/O error'); END",
    );
    const one = "Couldn't dismiss the changed download.";
    h.commands.pressDismissChanged('t6');
    await _expectToasts(h, [one]);
    h.commands.pressDismissAllChanged();
    await _expectToasts(h, [one, "Couldn't dismiss the changed downloads."]);
    expect(_changedIds(h.state), ['t6', 't5']);
    expect(h.failures.lines, [
      startsWith(one),
      startsWith("Couldn't dismiss the changed downloads."),
    ]);
    expect(
      h.failures.lines,
      everyElement(isNot(anyOf(contains('disk I/O error'), contains('t6')))),
    );
  });
}

void _redownloadDamagedTests() {
  test('damaged tracks are downloaded again, one or all that do not wait '
      'already, and only what could not be queued is told', () async {
    final h = await DownloadsHarness.create();
    for (final uuid in const ['t6', 't5', 't2', 't1']) {
      await h.keep(uuid, damaged: true);
    }
    h.downloads.put([job('t5')]);
    await h.open();
    // Queued: nothing is told.
    h.commands.pressRedownloadDamaged('t1');
    h.downloads.notQueued = 1;
    h.commands.pressRedownloadDamaged('t2');
    await _expectToasts(h, [_notQueued]);
    h.downloads.notQueued = 2;
    h.commands.pressRedownloadAllDamaged();
    await _expectToasts(h, [
      _notQueued,
      "Couldn't queue re-download for 2 of 3 tracks.",
    ]);
    expect(h.downloads.calls, [
      'damaged t1 else 192',
      'damaged t2 else 192',
      'damaged t6,t2,t1 else 192',
    ]);
  });
}

void _deleteDamagedTests() {
  test('each press deletes its damaged file, also offline, while another '
      'delete is out and while a new download waits, but no file that '
      'plays', () async {
    final h = await DownloadsHarness.create(offline: true);
    await h.keep('t3');
    await h.keep('t2', damaged: true);
    await h.keep('t1', damaged: true);
    h.downloads.put([job('t1')]);
    await h.open();
    final gate = Completer<void>();
    h.downloads.gate = gate.future;
    h.commands
      ..pressDeleteDamaged('t3')
      ..pressDeleteDamaged('t2');
    h.downloads.error = StateError('disk');
    h.commands.pressDeleteDamaged('t1');
    expect(h.downloads.calls, ['delete t2', 'delete t1']);
    gate.complete();
    await _expectToasts(h, ["Couldn't delete the download."]);
  });
}

void _leftPageTests() {
  for (final (name, press, toast)
      in <(String, void Function(DownloadsCommands), String)>[
        ('a try again', (commands) => commands.pressTryAgain('a'), _gone),
        (
          'a re-download',
          (commands) => commands.pressRedownloadChanged('t6'),
          _notQueued,
        ),
        (
          'a re-download of the damaged ones',
          (commands) => commands.pressRedownloadAllDamaged(),
          _notQueued,
        ),
      ]) {
    test('what did not go through of $name is told also when the page has '
        'gone by then', () async {
      final h = await DownloadsHarness.create();
      await h.keep('t6', changed: true);
      await h.keep('t2', damaged: true);
      h.downloads
        ..put([job('a', status: failed)])
        ..isInLibrary = false
        ..notQueued = 1;
      await h.open();
      final gate = Completer<void>();
      h.downloads.gate = gate.future;
      press(h.commands);
      h.leave();
      await h.container.pump();
      gate.complete();
      await _expectToasts(h, [toast]);
    });
  }
}

void _logTests() {
  group('the log of the Downloads page', () {
    test('a try again and a delete that throw are each told once, and leave '
        'one line without the text of the error', () async {
      final h = await DownloadsHarness.create();
      await h.keep('t2', damaged: true);
      h.downloads.put([job('a', status: failed)]);
      await h.open();
      h.downloads.error = StateError('/local/t2.flac');

      h.commands
        ..pressTryAgain('a')
        ..pressDeleteDamaged('t2');

      const notDeleted = "Couldn't delete the download.";
      await _expectToasts(h, [_notTriedAgain, notDeleted]);
      expect(h.failures.lines, [
        '$_notTriedAgain StateError',
        '$notDeleted StateError',
      ]);
    });
  });
}
