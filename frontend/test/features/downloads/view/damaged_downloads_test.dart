import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/scenarios/fakes/downloads_fakes.dart';

import '../../../helpers/app_fonts.dart';
import '../../../helpers/download_job.dart';
import '../../../helpers/typed_parts.dart';
import '../../../ui/design/buttons.dart' show buttonNamed;
import 'changed_downloads_samples.dart';
import 'downloads_page_stage.dart';

/// The part of the page about the downloads whose file does not play.
void main() {
  setUpAll(loadAppFonts);

  _sentenceTests();
  _commandTests();
  _offTests();
  _doubleTapTests();
  _focusTests();
}

bool _hasHeading(WidgetTester tester) =>
    downloadsLines(tester).any((line) => line.text == 'DAMAGED');

void _sentenceTests() {
  testWidgets('the page says how many files do not play and what happens to '
      'their tracks meanwhile, and nothing without one', (tester) async {
    const one = '1 download couldn’t be played (the file looks damaged). ';
    const two = '2 downloads couldn’t be played (the files look damaged). ';
    const streamed = 'Streamed until downloaded again.';
    const offline =
        'Skipped while offline. Re-download when you are back online.';
    const waiting = 'Skipped until the server answers. Re-download then.';
    for (final (count, isOffline, isWaiting, said) in const [
      (2, false, false, '$two$streamed'),
      (1, false, false, '$one$streamed'),
      (2, true, false, '$two$offline'),
      (1, true, false, '$one$offline'),
      (2, false, true, '$two$waiting'),
      (1, false, true, '$one$waiting'),
    ]) {
      await showDownloads(
        tester,
        downloadsState(
          isOffline: isOffline,
          isWaitingForServer: isWaiting,
          damaged: twoDamaged.take(count).toList(),
        ),
        width: 390,
      );
      expect(_hasHeading(tester), isTrue);
      expect(find.text(said), findsOneWidget);
    }

    await showDownloads(tester, downloadsState(), width: 390);
    expect(_hasHeading(tester), isFalse);
    expect(buttonNamed('Re-download all'), findsNothing);
  });

  testWidgets('a damaged download leaves out an artist or an album that is '
      'not known', (tester) async {
    await showDownloads(
      tester,
      downloadsState(
        damaged: [
          damagedRow('d9', 'Slow Light'),
          damagedRow('d5', 'Low Bridge', artist: null),
          damagedRow('d1', 'Lantern Gate', artist: null, album: null),
        ],
      ),
      width: 1280,
    );
    expect(
      spokenLabels(tester),
      containsAllInOrder([
        'Slow Light, Mira Velde, Night Ferry',
        'Low Bridge, Night Ferry',
        'Lantern Gate',
      ]),
    );
  });
}

void _commandTests() {
  for (final width in [390.0, 1280.0]) {
    testWidgets('at ${width.round()} px every button about damaged downloads '
        'sends the command of its own row, or that for all', (tester) async {
      final commands = await showDownloads(
        tester,
        downloadsState(damaged: twoDamaged),
        width: width,
      );
      for (final (button, call) in [
        (downloadButton('Low Bridge', 'Re-download'), 'redownload damaged d3'),
        (downloadButton('Slow Light', 'Delete file'), 'delete damaged d7'),
        (buttonNamed('Re-download all'), 'redownload all damaged'),
      ]) {
        commands.calls.clear();
        await tester.tap(button);
        await tester.pump();
        expect(commands.calls, [call]);
      }
    });
  }
}

void _offTests() {
  testWidgets('offline a damaged download is not downloaded again, and its '
      'file can still be deleted', (tester) async {
    final commands = await showDownloads(
      tester,
      fullDownloads(isOffline: true),
      width: 390,
    );
    await tester.tap(downloadButton('Slow Light', 'Re-download'));
    await tester.tap(buttonNamed('Re-download all'));
    expect(commands.calls, isEmpty);

    await tester.tap(downloadButton('Low Bridge', 'Delete file'));
    expect(commands.calls, ['delete damaged d3']);
  });

  testWidgets('a damaged download whose new download is under way says that '
      'it was asked for, has Re-download turned off, and its file can still be '
      'deleted', (tester) async {
    final commands = await showDownloads(
      tester,
      downloadsState(
        damaged: [
          damagedRow(
            'd7',
            'Slow Light',
            isRedownloading: true,
            offersRedownload: false,
          ),
          damagedRow('d3', 'Low Bridge'),
        ],
      ),
      width: 1280,
    );
    expect(
      spokenLabels(tester),
      containsAllInOrder([
        'Slow Light, New download requested, Mira Velde, Night Ferry',
        'Low Bridge, Mira Velde, Night Ferry',
      ]),
    );
    await tester.tap(downloadButton('Slow Light', 'Re-download'));
    expect(commands.calls, isEmpty);
    expect(downloadButton('Slow Light', 'Delete file'), findsOneWidget);
    expect(downloadButton('Low Bridge', 'Re-download'), findsOneWidget);
  });
}

void _doubleTapTests() {
  testWidgets('on a phone a second tap where Re-download was pressed leaves '
      'the damaged file, and its new download waits once', (tester) async {
    // With larger text Delete file alone has no room beside the texts, so it
    // stands under them, where the two buttons start.
    tester.platformDispatcher.textScaleFactorTestValue = 1.3;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final track = trackJob('d7', title: 'Slow Light').track;
    final downloads = ScenarioDownloads(damaged: [track]);
    await pumpDownloads(tester, width: 390, overrides: downloads.overrides);
    await tester.pumpAndSettle();
    final place = tester.getCenter(downloadButton('Slow Light', 'Re-download'));

    for (var tap = 0; tap < 2; tap++) {
      await tester.tapAt(place);
      await tester.pump();
      await tester.pump();
    }
    expect(downloadButton('Slow Light', 'Delete file'), findsOneWidget);
    expect(
      [for (final job in downloads.state.jobs) job.uuidId],
      [track.uuidId],
    );
  });
}

void _focusTests() {
  testWidgets('a button of a damaged download keeps the keyboard focus when a '
      'row above it goes', (tester) async {
    await showDownloads(
      tester,
      downloadsState(damaged: threeDamaged),
      width: 390,
    );
    final button = downloadButton('Lantern Gate', 'Delete file');
    await focusButton(tester, button);

    await changeDownloads(
      tester,
      downloadsState(damaged: threeDamaged.skip(1).toList()),
    );
    expect(downloadRow('Slow Light'), findsNothing);
    expect(focusedIn(button), findsOneWidget);
  });
}
