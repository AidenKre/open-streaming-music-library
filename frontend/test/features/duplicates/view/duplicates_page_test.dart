import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/duplicates/duplicates_viewmodel.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/app/sync_line.dart';
import 'package:frontend/models/duplicates_header.dart';
import 'package:frontend/ui/common/value_line.dart';
import 'package:frontend/ui/design/button.dart';
import 'package:frontend/ui/design/round_button.dart';
import 'package:frontend/ui/design/tokens.dart';

import '../../../helpers/app_fonts.dart';
import '../../../ui/design/buttons.dart' show buttonNamed;
import 'duplicates_page_stage.dart';

void main() {
  setUpAll(loadAppFonts);

  _deletionTests();
  _copyTests();
  _listTests();
  _factTests();
  _failureTests();
  _redrawTests();
}

const _nameA = 'copy A, Glass Harbour, FLAC';
const _nameB = 'copy B, Glass Harbour, MP3';

Future<void> _press(WidgetTester tester, String name) async {
  final target = placesOf(tester, name).single;
  await tester.tapAt(target.center);
  await tester.pump();
}

List<bool> _enabled(WidgetTester tester, Finder buttons) => [
  for (final button in tester.widgetList<Button>(buttons)) button.enabled,
];

void _deletionTests() {
  for (final window in [compactWindow, wideWindow]) {
    final width = window.width;
    testWidgets('Delete is off on both copies with its sentence '
        'under each, $width wide', (tester) async {
      for (final sentence in ['Deleting', 'Deleted']) {
        final commands = await showDuplicates(
          tester,
          width: width,
          copies: copyState(canDelete: false, deleteStatus: sentence),
        );
        expect(_enabled(tester, deleteButtons), [false, false]);
        expect(find.text(sentence), findsNWidgets(2));
        await _press(tester, 'button Delete $_nameA');
        await _press(tester, 'button Delete $_nameB');
        expect(commands.calls, isEmpty);
      }
    });

    testWidgets('the sentence of a deletion stays where Delete is on again or '
        'not offered, $width wide', (tester) async {
      const sentence = 'Not deleted: the server was working on it';
      final commands = await showDuplicates(
        tester,
        width: width,
        copies: copyState(deleteStatus: sentence),
      );
      expect(_enabled(tester, deleteButtons), [true, true]);
      expect(find.text(sentence), findsNWidgets(2));
      await _press(tester, 'button Delete $_nameB');
      expect(commands.calls, ['delete b']);

      await showDuplicates(
        tester,
        width: width,
        copies: copyState(offersDelete: false, deleteStatus: 'Deleted'),
      );
      expect(deleteButtons, findsNothing);
      expect(linesReading(tester, 'Deleted'), hasLength(2));
    });
  }
}

void _copyTests() {
  for (final window in [compactWindow, wideWindow]) {
    final width = window.width;
    testWidgets('Delete, Edit tags, Play and seeking reach the copy they '
        'stand by, $width wide', (tester) async {
      final commands = await showDuplicates(
        tester,
        width: width,
        copies: copyState(previewed: 'a'),
      );
      await _press(tester, 'button Delete $_nameA');
      await _press(tester, 'button Delete $_nameB');
      await _press(tester, 'button Edit tags, $_nameA');
      await _press(tester, 'button Edit tags, $_nameB');
      await _press(tester, 'button Pause $_nameA');
      await _press(tester, 'button Play $_nameB');
      await _press(tester, 'seek Position in $_nameA');
      expect(commands.calls, [
        'delete a',
        'delete b',
        'tags a',
        'tags b',
        'preview a',
        'preview b',
        'seek a 113',
      ]);
    });

    testWidgets('each Delete stands by its own copy, $width wide', (
      tester,
    ) async {
      await showDuplicates(tester, width: width);
      final [a, b] = [
        for (var i = 0; i < 2; i++) tester.getRect(copyPanels.at(i)),
      ];
      final deleteA = placesOf(tester, 'button Delete $_nameA');
      final deleteB = placesOf(tester, 'button Delete $_nameB');
      if (window == compactWindow) {
        final decide = placesOf(tester, 'button Not duplicates').single;
        expect(deleteA.single.top, deleteB.single.top);
        expect(deleteA.single.top, greaterThanOrEqualTo(b.bottom));
        expect(deleteA.single.bottom, lessThanOrEqualTo(decide.top));
        expect(deleteA.single.right, lessThan(deleteB.single.left));
        expect(deleteA.single.width, deleteB.single.width);
        expect((deleteA.single.left, deleteB.single.right), (a.left, a.right));
      } else {
        expect(deleteA.single.left, a.left);
        expect(deleteB.single.right, b.right);
        expect(deleteA.single.top, greaterThanOrEqualTo(a.bottom));
      }
    });
  }

  testWidgets('two copies of one title and format are told apart by their '
      'letter, and a copy without a track has no Edit tags', (tester) async {
    await showDuplicates(
      tester,
      width: compactWindow.width,
      state: duplicatesState(
        pair: approvedPair(
          b: approvedCopy(
            'b',
            format: 'FLAC',
            bitrateKbps: 900,
            added: '1 Dec 2026',
          ),
        ),
      ),
      copies: copyState(hasTrackB: false, canPreview: false),
    );
    for (final button in tester.widgetList<RoundButton>(
      find.byType(RoundButton),
    )) {
      expect(button.enabled, isFalse);
    }
    const name = 'Glass Harbour, FLAC';
    expect(
      targetNames(tester),
      containsAll([
        'button Play copy A, $name',
        'button Play copy B, $name',
        'button Delete copy A, $name',
        'button Delete copy B, $name',
        'button Edit tags, copy A, $name',
      ]),
    );
    expect(
      targetNames(tester),
      isNot(contains('button Edit tags, copy B, $name')),
    );
  });
}

void _listTests() {
  testWidgets('the filter shows the counts that are known and reports the '
      'list that is chosen', (tester) async {
    final commands = await showDuplicates(tester, width: compactWindow.width);
    expect(targetNames(tester), containsAll(['tab Open 2', 'tab Dismissed 0']));
    await _press(tester, 'tab Dismissed 0');
    expect(commands.calls, ['filter dismissed']);

    await showDuplicates(
      tester,
      width: compactWindow.width,
      state: duplicatesState(openCount: null, dismissedCount: null),
    );
    expect(targetNames(tester), containsAll(['tab Open', 'tab Dismissed']));
    expect(linesReading(tester, 'Pair 1 · Halcyon Pier'), hasLength(1));
    expect(linesReading(tester, 'A preview pauses your music'), hasLength(1));
  });

  testWidgets('the pair is told with its place and how sure the match is, at '
      'both widths', (tester) async {
    await showDuplicates(tester, width: compactWindow.width);
    expect(linesReading(tester, 'Pair 1 of 2 · Halcyon Pier'), hasLength(1));
    expect(
      tester.widget<Text>(find.text('Glass Harbour')).style?.color,
      OsmlTokens.dark.color(.text),
      reason: 'the page has no Material above it that gives texts a colour',
    );
    expect(linesReading(tester, 'Very likely same recording'), hasLength(1));

    await showDuplicates(tester, width: wideWindow.width);
    expect(
      linesReading(tester, 'PAIR 1 OF 2 · VERY LIKELY SAME RECORDING'),
      hasLength(1),
    );
    expect(
      linesReading(tester, '2 pairs to review · a preview pauses your music'),
      hasLength(1),
    );

    await showDuplicates(
      tester,
      width: wideWindow.width,
      state: duplicatesState(openCount: 1),
    );
    expect(
      linesReading(tester, '1 pair to review · a preview pauses your music'),
      hasLength(1),
    );
  });

  for (final window in [compactWindow, wideWindow]) {
    final width = window.width;
    testWidgets('previous and next report, and are off where there is no way, '
        '$width wide', (tester) async {
      var commands = await showDuplicates(tester, width: width);
      await _press(tester, 'button Previous pair');
      await _press(tester, 'button Next pair');
      expect(commands.calls, ['next']);

      commands = await showDuplicates(
        tester,
        width: width,
        state: duplicatesState(
          position: 2,
          canGoPrevious: true,
          moreStatus: const LoadingStatus(),
        ),
      );
      await _press(tester, 'button Previous pair');
      await _press(tester, 'button Next pair');
      expect(commands.calls, ['previous']);
    });

    testWidgets('Open sets the pair aside and Dismissed restores it, and '
        'neither works offline, $width wide', (tester) async {
      var commands = await showDuplicates(tester, width: width);
      await _press(tester, 'button Not duplicates');
      expect(commands.calls, ['set aside a|b']);

      commands = await showDuplicates(
        tester,
        width: width,
        state: duplicatesState(filter: .dismissed, dismissedCount: 1),
      );
      expect(buttonNamed('Not duplicates'), findsNothing);
      await _press(tester, 'button Restore');
      expect(commands.calls, ['restore a|b']);

      await showDuplicates(
        tester,
        width: width,
        state: duplicatesState(isOffline: true),
      );
      expect(_enabled(tester, buttonNamed('Not duplicates')), [false]);
    });
  }

  testWidgets('the refresh button reports pressRefresh, and is off when the '
      'state says so', (tester) async {
    var commands = await showDuplicates(tester, width: compactWindow.width);
    await _press(tester, 'button Refresh');
    expect(commands.calls, ['refresh']);

    commands = await showDuplicates(
      tester,
      width: compactWindow.width,
      state: duplicatesState(isOffline: true),
    );
    await _press(tester, 'button Refresh');
    expect(commands.calls, isEmpty);
  });
}

List<(String, String)> _linesOfPanel(WidgetTester tester, int panel) => [
  for (final line in tester.widgetList<ValueLine>(
    find.descendant(of: copyPanels.at(panel), matching: find.byType(ValueLine)),
  ))
    (line.label, line.value),
];

Finder _inPanel(int panel, String text) =>
    find.descendant(of: copyPanels.at(panel), matching: find.text(text));

const _flacLine = 'FLAC · 16 bit · 44.1 kHz';
const _mp3Line = 'MP3 · 320 kbps · 44.1 kHz';

void _factTests() {
  testWidgets('each copy lists its format and its size, with the day '
      'it was added beside Edit tags, compact', (tester) async {
    await showDuplicates(tester, width: compactWindow.width);
    expect(_linesOfPanel(tester, 0), [
      ('Format', _flacLine),
      ('Size', '27 MB'),
    ]);
    expect(_linesOfPanel(tester, 1), [
      ('Format', _mp3Line),
      ('Size', '9.1 MB'),
    ]);
    // Its format line has no room for the bitrate.
    expect(_inPanel(0, 'COPY A  ·  900 KBPS'), findsOneWidget);
    expect(_inPanel(1, 'COPY B'), findsOneWidget);
    expect(_inPanel(0, 'Added 3 Dec 2026'), findsOneWidget);
    expect(_inPanel(1, 'Added 1 Dec 2026'), findsOneWidget);
  });

  testWidgets('wide lists the day a copy was added as a row', (tester) async {
    await showDuplicates(tester, width: wideWindow.width);
    expect(_linesOfPanel(tester, 0), [
      ('Format', _flacLine),
      ('Size', '27 MB'),
      ('Added', '3 Dec 2026'),
    ]);
    expect(_linesOfPanel(tester, 1), [
      ('Format', _mp3Line),
      ('Size', '9.1 MB'),
      ('Added', '1 Dec 2026'),
    ]);
    expect(find.textContaining('Added 3'), findsNothing);
  });

  testWidgets('what the two copies differ in of duration and album stands '
      'after the size', (tester) async {
    await showDuplicates(
      tester,
      width: compactWindow.width,
      state: duplicatesState(
        pair: approvedPair(
          b: approvedCopy(
            'b',
            format: 'MP3',
            bitrateKbps: 320,
            added: '1 Dec 2026',
            differences: const [
              DuplicateFact(label: 'Duration', value: '3:49'),
              DuplicateFact(label: 'Album', value: 'Harbour Lights'),
            ],
          ),
        ),
      ),
    );
    expect(_linesOfPanel(tester, 1), [
      ('Format', _mp3Line),
      ('Size', '9.1 MB'),
      ('Duration', '3:49'),
      ('Album', 'Harbour Lights'),
    ]);
  });

  testWidgets('a size that is not known is left out, and a bit depth gives its '
      'place to the bitrate', (tester) async {
    await showDuplicates(
      tester,
      width: compactWindow.width,
      copies: copyState(trackA: libraryCopy('a', size: null, bitDepth: null)),
    );
    expect(_linesOfPanel(tester, 0), [
      ('Format', 'FLAC · 900 kbps · 44.1 kHz'),
    ]);
  });

  testWidgets('a copy says that its file is missing, and compact names a copy '
      'only where the two differ in name', (tester) async {
    await showDuplicates(
      tester,
      width: compactWindow.width,
      state: duplicatesState(
        pair: approvedPair(
          b: approvedCopy(
            'b',
            title: 'Glass Harbour (live)',
            format: 'MP3',
            bitrateKbps: 320,
            added: '1 Dec 2026',
            fileProblem: 'File missing on the server',
          ),
        ),
      ),
    );
    expect(linesReading(tester, 'Glass Harbour · Halcyon Pier'), hasLength(1));
    expect(_inPanel(1, 'File missing on the server'), findsOneWidget);
    expect(_inPanel(0, 'File missing on the server'), findsNothing);
    expect(
      linesReading(tester, 'Glass Harbour (live) · Halcyon Pier'),
      hasLength(1),
    );

    await showDuplicates(tester, width: compactWindow.width);
    expect(linesReading(tester, 'Glass Harbour · Halcyon Pier'), isEmpty);
  });
}

void _failureTests() {
  const failed = ErrorStatus(
    message: "Couldn't load possible duplicates.",
    canRetry: true,
  );
  const summaryFailed = ErrorStatus(
    message: "Couldn't load the scan status.",
    canRetry: true,
  );

  testWidgets('one Try again stands where both reads failed, and none where '
      'retrying cannot help', (tester) async {
    var commands = await showDuplicates(
      tester,
      width: compactWindow.width,
      state: duplicatesState(
        status: failed,
        summaryStatus: summaryFailed,
        header: null,
      ),
    );
    expect(buttonNamed('Try again'), findsOneWidget);
    await _press(tester, 'button Try again');
    expect(commands.calls, ['retry']);

    commands = await showDuplicates(
      tester,
      width: compactWindow.width,
      state: duplicatesState(summaryStatus: summaryFailed, header: null),
    );
    await _press(tester, 'button Try again');
    expect(commands.calls, ['retry']);

    await showDuplicates(
      tester,
      width: compactWindow.width,
      state: duplicatesState(
        status: const ErrorStatus(message: 'No session.', canRetry: false),
        summaryStatus: const ErrorStatus(
          message: 'No session.',
          canRetry: false,
        ),
        header: null,
      ),
    );
    expect(buttonNamed('Try again'), findsNothing);
  });

  testWidgets('a further page that failed keeps the pair, and the sync line '
      'leads to what helps', (tester) async {
    var commands = await showDuplicates(
      tester,
      width: compactWindow.width,
      state: duplicatesState(
        moreStatus: const ErrorStatus(
          message: "Couldn't load more pairs.",
          canRetry: true,
        ),
      ),
    );
    expect(copyPanels, findsNWidgets(2));
    await _press(tester, 'button Try again');
    expect(commands.calls, ['retry']);

    commands = await showDuplicates(
      tester,
      width: compactWindow.width,
      state: duplicatesState(syncLine: const SyncFailedLine()),
    );
    await _press(tester, 'button Try again');
    expect(commands.calls, ['refresh']);

    commands = await showDuplicates(
      tester,
      width: compactWindow.width,
      state: duplicatesState(syncLine: const ServerRestoredLine()),
    );
    await _press(tester, 'button Settings');
    expect(commands.calls, ['settings']);
  });

  testWidgets('the header says what the scan found', (tester) async {
    await showDuplicates(
      tester,
      width: compactWindow.width,
      state: duplicatesState(
        header: const DuplicatesHeader(
          toolMissing: 'No fingerprint tool.',
          scanLine: 'Checked 9 of 10 tracks',
          notes: ["1 track couldn't be checked"],
          outcome: 'No exact copies found',
        ),
      ),
    );
    for (final line in [
      'No fingerprint tool.',
      'Checked 9 of 10 tracks',
      "1 track couldn't be checked",
      'No exact copies found',
    ]) {
      expect(linesReading(tester, line), hasLength(1), reason: line);
    }
  });
}

void _redrawTests() {
  testWidgets('a new pair starts at the top and takes no drag over, and the '
      'same pair stays where it is', (tester) async {
    final commands = await showDuplicates(
      tester,
      width: compactWindow.width,
      height: 600,
      copies: copyState(previewed: 'a'),
    );
    Rect title() => linesReading(tester, 'A preview pauses your music').single;
    final atTop = title();
    final seek = placesOf(tester, 'seek Position in $_nameA').single;
    final drag = await tester.startGesture(seek.center);
    await drag.moveBy(const Offset(30, 0));
    await tester.pump();
    final scroll = tester.state<ScrollableState>(find.byType(Scrollable).first);
    scroll.position.jumpTo(100);
    await tester.pump();

    await changeDuplicates(tester, duplicatesState(openCount: 3));
    expect(scroll.position.pixels, 100);

    await changeDuplicates(
      tester,
      duplicatesState(pair: approvedPair(id: 'a|c')),
    );
    await tester.pump();
    await drag.up();
    await tester.pump();
    expect(title(), atTop);
    expect(commands.calls, isEmpty);
  });

  testWidgets('a preview that goes on redraws the line of its player alone', (
    tester,
  ) async {
    await showDuplicates(
      tester,
      width: compactWindow.width,
      copies: copyState(previewed: 'a'),
    );
    Widget firstFact() => tester.widget(find.byType(ValueLine).first);
    final before = firstFact();
    await changeCopies(
      tester,
      copyState(previewed: 'a', position: const Duration(seconds: 92)),
    );
    expect(identical(firstFact(), before), isTrue);
    expect(linesReading(tester, '1:32 / 3:47'), hasLength(1));
  });
}
