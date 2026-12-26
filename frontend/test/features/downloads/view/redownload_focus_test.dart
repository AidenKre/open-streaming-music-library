import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/downloads/downloads_viewmodel.dart';

import '../../../helpers/app_fonts.dart';
import '../../../helpers/pressables.dart';
import '../../../ui/design/buttons.dart' show buttonNamed;
import '../fake_downloads_commands.dart';
import 'changed_downloads_samples.dart';
import 'downloads_page_stage.dart';

/// What a second Enter does after one on a button that then goes or is off.
void main() {
  setUpAll(loadAppFonts);

  _damagedRowTests();
  _damagedAllTests();
  _changedRowTests();
  _changedAllTests();
  _listTests();
  _lastRowTests();
}

/// Goes on with Tab until [button] has the focus, so that the buttons before it
/// have had it.
Future<void> _tabTo(WidgetTester tester, Finder button) async {
  for (var i = 0; i < 20; i++) {
    await pressKey(tester, LogicalKeyboardKey.tab);
    if (focusedIn(button).evaluate().isNotEmpty) return;
  }
  fail('Tab does not come to $button');
}

/// [twoDamaged] with those of the ids [redownloading] on their way.
DownloadsState _damaged(Set<String> redownloading) => downloadsState(
  damaged: [
    for (final row in twoDamaged)
      damagedRow(
        row.id,
        row.title,
        isRedownloading: redownloading.contains(row.id),
        offersRedownload: !redownloading.contains(row.id),
      ),
  ],
);

void _damagedRowTests() {
  for (final width in [390.0, 1280.0]) {
    testWidgets('Enter twice on Re-download of a damaged download only '
        'downloads it again, ${width.round()} px wide, also when it is there '
        'before the second one', (tester) async {
      for (final after in [
        _damaged({'d3'}),
        downloadsState(damaged: [twoDamaged.first]),
      ]) {
        final commands = await showDownloads(
          tester,
          _damaged({}),
          width: width,
        );
        await _tabTo(tester, downloadButton('Low Bridge', 'Re-download'));
        await pressKey(tester, LogicalKeyboardKey.enter);
        await changeDownloads(tester, _damaged({'d3'}));
        await changeDownloads(tester, after);
        await pressKey(tester, LogicalKeyboardKey.enter);
        expect(commands.calls, ['redownload damaged d3']);
      }
    });
  }
}

void _damagedAllTests() {
  testWidgets('Enter twice on Re-download all deletes no damaged file, also '
      'after the buttons of a row had the focus', (tester) async {
    final commands = await showDownloads(tester, _damaged({}), width: 1280);
    for (final label in ['Delete file', 'Re-download']) {
      await focusButton(tester, downloadButton('Slow Light', label));
    }
    await focusButton(tester, buttonNamed('Re-download all'));
    await pressKey(tester, LogicalKeyboardKey.enter);
    await changeDownloads(tester, _damaged({'d7', 'd3'}));
    await pressKey(tester, LogicalKeyboardKey.enter);
    expect(commands.calls, ['redownload all damaged']);
  });
}

/// Opens the sheet over a page with two changed downloads.
Future<FakeDownloadsCommands> _showSheet(WidgetTester tester) async {
  final commands = await showDownloads(tester, _changed({}), width: 1280);
  await tester.tap(buttonNamed('Review'));
  await tester.pumpAndSettle();
  return commands;
}

/// Two changed downloads with those of the ids [redownloading] on their way.
DownloadsState _changed(Set<String> redownloading) => downloadsState(
  changed: [
    for (final row in approvedChanged.take(2))
      changedRow(
        row.id,
        row.title,
        isRedownloading: redownloading.contains(row.id),
        offersRedownload: !redownloading.contains(row.id),
      ),
  ],
);

void _changedRowTests() {
  testWidgets('Enter twice on Re-download of a changed download does not '
      'dismiss it', (tester) async {
    final commands = await _showSheet(tester);
    await _tabTo(tester, downloadButton('Second Sky', 'Re-download'));
    await pressKey(tester, LogicalKeyboardKey.enter);
    await changeDownloads(tester, _changed({'c5'}));
    await pressKey(tester, LogicalKeyboardKey.enter);
    expect(commands.calls, ['redownload changed c5']);
  });

  testWidgets('Enter on Re-download of a changed download, and again when it '
      'is there, does not dismiss the one above', (tester) async {
    final commands = await _showSheet(tester);
    await _tabTo(tester, downloadButton('Second Sky', 'Re-download'));
    await pressKey(tester, LogicalKeyboardKey.enter);
    await changeDownloads(tester, _changed({'c5'}));
    await changeDownloads(
      tester,
      downloadsState(changed: [approvedChanged.first]),
    );
    await pressKey(tester, LogicalKeyboardKey.enter);
    expect(commands.calls, ['redownload changed c5']);
  });
}

void _changedAllTests() {
  testWidgets('Enter twice on Re-download all of the changed downloads does '
      'not dismiss them', (tester) async {
    final commands = await _showSheet(tester);
    await _tabTo(tester, buttonNamed('Dismiss all'));
    await _tabTo(tester, buttonNamed('Re-download all'));
    await pressKey(tester, LogicalKeyboardKey.enter);
    await changeDownloads(tester, _changed({'c9', 'c5'}));
    await pressKey(tester, LogicalKeyboardKey.enter);
    expect(commands.calls, ['redownload all changed']);
  });
}

void _listTests() {
  for (final width in [390.0, 1280.0]) {
    testWidgets('Enter twice on Try again or Cancel presses no button of '
        'another download, ${width.round()} px wide', (tester) async {
      final first = queuedRow('q1', 'Open Signal');
      final second = queuedRow('q2', 'Late Moon');
      final before = downloadsState(
        queued: [first, second],
        finished: [failedRow()],
      );
      for (final (button, after, call) in [
        (
          downloadButton('Winter Road', 'Try again'),
          downloadsState(
            queued: [first, second, queuedRow('p8', 'Winter Road')],
          ),
          'try again p8',
        ),
        (
          downloadButton('Late Moon', 'Cancel'),
          downloadsState(queued: [first], finished: [failedRow()]),
          'cancel q2',
        ),
      ]) {
        final commands = await showDownloads(tester, before, width: width);
        await _tabTo(tester, button);
        await pressKey(tester, LogicalKeyboardKey.enter);
        await changeDownloads(tester, after);
        await pressKey(tester, LogicalKeyboardKey.enter);
        expect(commands.calls, [call]);
      }
    });
  }
}

void _lastRowTests() {
  testWidgets('Enter twice on Cancel of the only download under way deletes '
      'no damaged file, and twice on Delete file of the only damaged one '
      'cancels no download', (tester) async {
    final damaged = [twoDamaged.first];
    final queued = [queuedRow('q1', 'Open Signal')];
    final before = downloadsState(damaged: damaged, queued: queued);
    final deleteFile = downloadButton('Slow Light', 'Delete file');
    final cancel = downloadButton('Open Signal', 'Cancel');
    for (final (first, button, after, call) in [
      (deleteFile, cancel, downloadsState(damaged: damaged), 'cancel q1'),
      (cancel, deleteFile, downloadsState(queued: queued), 'delete damaged d7'),
    ]) {
      final commands = await showDownloads(tester, before, width: 1280);
      await focusButton(tester, first);
      await focusButton(tester, button);
      await pressKey(tester, LogicalKeyboardKey.enter);
      await changeDownloads(tester, after);
      await pressKey(tester, LogicalKeyboardKey.enter);
      expect(commands.calls, [call]);
    }
  });
}
