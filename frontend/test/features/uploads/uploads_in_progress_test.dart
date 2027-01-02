import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/dto/upload_dtos.dart' show UploadUsage;
import 'package:frontend/models/feature_blocks.dart';
import 'package:frontend/models/upload_item_state.dart';
import 'package:frontend/services/capabilities.dart';
import 'package:frontend/services/uploads/upload_item_rules.dart'
    show UploadRunState;

import '../../helpers/activity_fakes.dart';
import '../../helpers/devices.dart';
import 'uploads_harness.dart';

void main() {
  _stateTests();
  _runTests();
  _endTests();
  _deviceTests();
  _deadlineTests();
  _checkTests();
  _rowStateTests();
}

/// Whether the page of one file that is in [state] says that files upload.
Future<bool> _asks(String state, {bool isPickedHere = true}) async {
  final h = await UploadsHarness.create(device: iPhoneDevice);
  await h.store('a', state, isPickedHere: isPickedHere);
  h.openPage();
  return (await h.showsList((list) => list.rowCount == 1)).asksToKeepAppOpen;
}

void _stateTests() {
  for (final (state, asksToKeepOpen) in const [
    ('allocating', true),
    ('allocated', true),
    ('transferring', true),
    ('validating', false),
    ('review_ready', false),
    ('committing', false),
    ('needs_reselect', false),
    ('source_changed', false),
    ('cancelling', false),
    ('failed', false),
  ]) {
    test(
      'a file that is "$state" ${asksToKeepOpen ? 'needs' : 'does not need'} '
      'the app open to upload',
      () async {
        expect(await _asks(state), asksToKeepOpen);
      },
    );
  }

  test('a file that the server receives needs the app open when it comes from '
      'this device, not when another one sends it', () async {
    final h = await UploadsHarness.create(device: iPhoneDevice);
    await h.store('a', 'receiving', runId: 'mine');
    h.openPage();
    await h.showsList((list) => list.asksToKeepAppOpen);

    expect(await _asks('receiving', isPickedHere: false), isFalse);
    expect(await _asks('on_other_device', isPickedHere: false), isFalse);
  });
}

void _runTests() {
  test('files that are prepared need the app open before any is in the list, '
      'and files that wait for their folder do not', () async {
    final h = await UploadsHarness.create(device: iPhoneDevice);
    h.openPage();
    expect(
      (await h.showsList((s) => s.rowCount == 0)).asksToKeepAppOpen,
      isFalse,
    );

    h.overview = uploadsOverview([
      uploadRun('run', state: UploadRunState.preparing),
    ]);
    await h.showsList((state) => state.asksToKeepAppOpen);

    h.overview = uploadsOverview([
      uploadRun('run', state: UploadRunState.needsFolder),
    ]);
    await h.showsList((state) => !state.asksToKeepAppOpen);
  });
}

void _endTests() {
  test('files need the app open also while the server cannot be reached, and '
      'no longer once the last one was sent', () async {
    final h = await UploadsHarness.create(device: iPhoneDevice);
    await h.store('a', 'transferring');
    await h.store('b', 'allocated', index: 1);
    h
      ..openPage()
      ..overview = uploadsOverview([], transfersPaused: true);
    final paused = await h.showsList(
      (state) => state.rowCount == 2 && state.offReason != null,
    );
    expect(paused.asksToKeepAppOpen, isTrue);

    await h.changeState('a', 'imported');
    final oneLeft = await h.showsList(
      (state) => state.chips.any((chip) => chip.filter == .done),
    );
    expect(oneLeft.asksToKeepAppOpen, isTrue);

    await h.changeState('b', 'validating');
    await h.showsList((state) => !state.asksToKeepAppOpen);
  });
}

void _deviceTests() {
  test('an iPhone asks to keep the app open while a file is sent, not when '
      'nothing is sent, and a computer never does', () async {
    Future<bool> asks(Capabilities device, String state) async {
      final h = await UploadsHarness.create(device: device);
      await h.store('a', state);
      h.openPage();
      return (await h.showsList(
        (list) => list.rowCount == 1,
      )).asksToKeepAppOpen;
    }

    expect(await asks(iPhoneDevice, 'transferring'), isTrue);
    expect(await asks(iPhoneDevice, 'imported'), isFalse);
    for (final computer in [macDevice, windowsDevice, linuxDevice]) {
      expect(await asks(computer, 'transferring'), isFalse);
    }
  });
}

void _deadlineTests() {
  test('the page says on which day the oldest file waiting for review is '
      'deleted, and nothing while that day is unknown', () async {
    final h = await UploadsHarness.create();
    h.openPage();
    final noon = DateTime(2027, 3, 14, 12).millisecondsSinceEpoch ~/ 1000;
    UploadUsage expiring(int? at) =>
        UploadUsage(limit: const SizeLimitUnknown(), reviewExpiresAt: at);
    await h.showsList((state) => state.rowCount == 0);

    h.usage = expiring(noon);
    final told = await h.showsList((state) => state.checkLines.isNotEmpty);
    expect(told.checkLines, [
      'The oldest file waiting for review is deleted on 14 Mar.',
    ]);

    h.usage = expiring(null);
    await h.showsList((state) => state.checkLines.isEmpty);
  });
}

void _checkTests() {
  test('the page says how many files the server has to check, and that it is '
      'busy only while it holds them back', () async {
    final h = await UploadsHarness.create(device: iPhoneDevice);
    h.openPage();
    UploadUsage waiting(int? files, {bool isBusy = false}) => UploadUsage(
      limit: const SizeLimitUnknown(),
      waitingToCheck: files,
      backgroundPaused: isBusy,
    );
    expect((await h.showsList((s) => s.rowCount == 0)).checkLines, isEmpty);

    h.usage = waiting(3);
    final waits = await h.showsList((state) => state.checkLines.isNotEmpty);
    expect(waits.checkLines, ['3 files waiting to be checked']);

    h.usage = waiting(1, isBusy: true);
    final busy = await h.showsList((state) => state.checkLines.length == 2);
    expect(busy.checkLines, [
      '1 file waiting to be checked',
      'The server is busy. Files are checked and imported when it is '
          'quieter.',
    ]);

    h.usage = waiting(0, isBusy: true);
    await h.showsList((state) => state.checkLines.isEmpty);
  });
}

void _rowStateTests() {
  test('a row tells the state of its file', () async {
    final h = await UploadsHarness.create(device: iPhoneDevice);
    await h.store('a', 'imported');
    await h.store('b', 'a_later_state', index: 1);
    h.openPage();
    expect((await h.row(0)).state, UploadItemState.imported);
    expect((await h.row(1)).state, UploadItemState.unknown);
  });
}
