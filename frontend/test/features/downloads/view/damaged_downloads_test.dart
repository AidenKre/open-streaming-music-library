import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/downloads/downloads.dart';
import 'package:frontend/features/downloads/downloads_viewmodel.dart';
import 'package:frontend/ui/design/touch_target.dart';

import '../../../helpers/app_fonts.dart';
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
  _focusTests();
}

Finder _buttonOf(String title, String label) =>
    find.descendant(of: downloadRow(title), matching: buttonNamed(label));

bool _hasHeading(WidgetTester tester) =>
    downloadsLines(tester).any((line) => line.text == 'DAMAGED');

void _sentenceTests() {
  testWidgets('the page says how many files do not play and what happens to '
      'their tracks meanwhile, and nothing without one', (tester) async {
    for (final (count, isOffline, said) in const [
      (
        2,
        false,
        '2 downloads couldn’t be played (the files look damaged). They stream '
            'until you re-download them.',
      ),
      (
        1,
        false,
        '1 download couldn’t be played (the file looks damaged). It streams '
            'until you re-download it.',
      ),
      (
        2,
        true,
        '2 downloads couldn’t be played (the files look damaged). They are '
            'skipped while offline. Re-download them when you are back online.',
      ),
      (
        1,
        true,
        '1 download couldn’t be played (the file looks damaged). It is '
            'skipped while offline. Re-download it when you are back online.',
      ),
    ]) {
      await showDownloads(
        tester,
        downloadsState(
          isOffline: isOffline,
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
        (_buttonOf('Low Bridge', 'Re-download'), 'redownload damaged d3'),
        (_buttonOf('Slow Light', 'Delete file'), 'delete damaged d7'),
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
    await tester.tap(_buttonOf('Slow Light', 'Re-download'));
    await tester.tap(buttonNamed('Re-download all'));
    expect(commands.calls, isEmpty);

    await tester.tap(_buttonOf('Low Bridge', 'Delete file'));
    expect(commands.calls, ['delete damaged d3']);
  });

  testWidgets('a damaged download that is being downloaded again says so in '
      'the place of Re-download, and its file can still be deleted', (
    tester,
  ) async {
    await showDownloads(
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
        'Slow Light, Re-downloading…, Mira Velde, Night Ferry',
        'Low Bridge, Mira Velde, Night Ferry',
      ]),
    );
    expect(_buttonOf('Slow Light', 'Re-download'), findsNothing);
    expect(_buttonOf('Slow Light', 'Delete file'), findsOneWidget);
    expect(_buttonOf('Low Bridge', 'Re-download'), findsOneWidget);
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
    final focus = Focus.of(
      tester.element(
        find.descendant(
          of: _buttonOf('Lantern Gate', 'Delete file'),
          matching: find.byType(TouchTarget),
        ),
      ),
    )..requestFocus();
    await tester.pump();
    expect(focus.hasPrimaryFocus, isTrue);

    ProviderScope.containerOf(
      tester.element(find.byType(DownloadsPage)),
    ).read(downloadsStateProvider.notifier).state = downloadsState(
      damaged: threeDamaged.skip(1).toList(),
    );
    await tester.pump();
    expect(downloadRow('Slow Light'), findsNothing);
    expect(focus.hasPrimaryFocus, isTrue);
    expect(
      find.ancestor(
        of: find.byElementPredicate((element) => element == focus.context),
        matching: downloadRow('Lantern Gate'),
      ),
      findsOneWidget,
    );
  });
}
