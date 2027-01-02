import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/duplicates/duplicates.dart';
import 'package:frontend/features/duplicates/duplicates_viewmodel.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/app/navigation.dart';
import 'package:frontend/ui/design/button.dart';
import 'package:frontend/ui/design/round_button.dart';

import '../../../helpers/app_fonts.dart';
import '../../../ui/design/buttons.dart' show buttonNamed;
import '../../../ui/shell/sample_app_frame.dart';
import '../../player/view/player_stage.dart' show playerWith;
import 'duplicates_page_stage.dart' hide linesReading;
import 'duplicates_page_stage.dart' as stage show linesReading;

/// The page in the frame of the app, with the sample content of the approved
/// pages.
void main() {
  setUpAll(loadAppFonts);

  _approvedTests();
  _stateTests();
  _copyStateTests();
}

/// What the third line of the pair's head moves all below it by.
const _thirdHeadLine = 10.0;

/// Draws the page at both sizes of the approved pages, as
/// `duplicates_<name>_<width>w_1x.png`.
Future<void> _draw(
  WidgetTester tester,
  String name, {
  DuplicatesState? state,
  CopyActionsState? copies,
  required void Function(Size window) expectDrawn,
  bool showsEndOnWide = false,
}) {
  final shown = state ?? duplicatesState();
  return drawInSampleFrame(
    tester,
    const DuplicatesPage(),
    page: 'duplicates',
    name: name,
    overrides: duplicatesFakes(shown, copies ?? copyState(previewed: 'a')),
    covers: const {0, copyCover},
    isOffline: shown.isOffline,
    player: playerWith(
      coverArtId: 0,
      playing: false,
      shuffleOn: true,
      repeatMode: .all,
    ),
    // The approved pages have the page above Settings.
    prepare: (window) async {
      ProviderScope.containerOf(
          tester.element(find.byType(DuplicatesPage)),
        ).read(navigationCommandsProvider)
        ..open(const OpenSettings(), tab: .library)
        ..open(const OpenDuplicates());
      await tester.pump();
      if (showsEndOnWide && window == wideWindow) {
        final scroll = tester.state<ScrollableState>(
          find
              .descendant(
                of: find.byType(DuplicatesPage),
                matching: find.byType(Scrollable),
              )
              .first,
        );
        scroll.position.jumpTo(scroll.position.maxScrollExtent);
        await tester.pump();
      }
    },
    expectDrawn: expectDrawn,
  );
}

void _approvedTests() {
  testWidgets('the page stands where the approved pages have it', (
    tester,
  ) async {
    await _draw(
      tester,
      'ready',
      expectDrawn: (window) => window == compactWindow
          ? _expectCompact(tester)
          : _expectWide(tester),
    );
  });
}

/// Where the lines that read [text] stand in the window.
List<Rect> _inWindow(WidgetTester tester, String text) {
  final page = tester.getTopLeft(find.byType(DuplicatesPage));
  return [
    for (final line in stage.linesReading(tester, text)) line.shift(page),
  ];
}

/// Where the round button and the lines of a copy stand in its panel.
void _expectInPanel(
  WidgetTester tester, {
  required Map<String, double> lines,
  required Offset round,
}) {
  final panel = tester.getRect(copyPanels.first);
  for (final MapEntry(key: text, value: top) in lines.entries) {
    final places = _inWindow(tester, text);
    expect(places.first.top - panel.top, closeTo(top, 3), reason: text);
  }
  final button = tester.getRect(find.byType(RoundButton).first);
  expect(button.left - panel.left, closeTo(round.dx, 3));
  expect(button.top - panel.top, closeTo(round.dy, 3));
}

/// Where each tab of the filter begins, and how wide it is.
void _expectTabs(WidgetTester tester, List<(double, double)> approved) {
  final page = tester.getTopLeft(find.byType(DuplicatesPage)).dx;
  final names = ['tab Open 2', 'tab Dismissed 0'];
  for (final (index, (left, width)) in approved.indexed) {
    final tab = placesOf(tester, names[index]).single;
    expect(tab.left + page, closeTo(left, 3), reason: names[index]);
    expect(tab.width, closeTo(width, 3), reason: names[index]);
  }
}

void _expectCompact(WidgetTester tester) {
  _expectTabs(tester, const [(14, 90.4), (116.4, 137.4)]);
  expectButtonsAt(tester, const {
    'Back': Rect.fromLTWH(10, 4, 95.8, 44),
    'Previous pair': Rect.fromLTWH(280, 184, 44, 44),
    'Next pair': Rect.fromLTWH(332, 184, 44, 44),
  });
  expectTextsAt(tester, const {
    'A preview pauses your music': Offset(18, 108),
    'Glass Harbour': Offset(66, 186),
    'Pair 1 of 2 · Halcyon Pier': Offset(66, 207),
  });
  final panel = tester.getRect(copyPanels.first);
  expect((panel.left, panel.width), (10.0, 370.0));
  _expectInPanel(
    tester,
    lines: const {'COPY A': 12, 'Format': 84, 'Size': 110},
    round: const Offset(12, 32),
  );
  final b = tester.getRect(copyPanels.last);
  expect(b.top, closeTo(420 + _thirdHeadLine, 4));
  final [deleteA, deleteB] = [
    for (final letter in ['A, Glass Harbour, FLAC', 'B, Glass Harbour, MP3'])
      tester.getRect(_named('Delete this copy, copy $letter')),
  ];
  expect(deleteA.top, deleteB.top);
  expect(deleteA.top, closeTo(604 + _thirdHeadLine, 4));
  expect(deleteA.top, greaterThanOrEqualTo(b.bottom));
  final decide = tester.getRect(buttonNamed('Not duplicates'));
  expect(decide.top, closeTo(654 + _thirdHeadLine, 4));
  expect(decide.top, greaterThanOrEqualTo(deleteA.bottom));
  _expectAbovePlayer(tester, decide);
}

void _expectWide(WidgetTester tester) {
  _expectTabs(tester, const [(926, 90.4), (1028.4, 137.4)]);
  expectButtonsAt(tester, const {'Back': Rect.fromLTWH(40, 72, 103.6, 44)});
  expectTextsAt(tester, const {
    '2 pairs to review  ·  a preview pauses your music': Offset(48, 143),
    'PAIR 1 OF 2  ·  VERY LIKELY SAME RECORDING': Offset(50, 196),
  });
  final a = tester.getRect(copyPanels.first);
  final b = tester.getRect(copyPanels.last);
  expect((a.left, a.right), (48.0, 612.0));
  expect((b.left, b.right), (652.0, 1216.0));
  expect([a.top, b.top], everyElement(closeTo(226, 1)));
  expect(
    _inWindow(tester, 'Glass Harbour').first.topLeft,
    offsetMoreOrLessEquals(const Offset(156, 250), epsilon: 3),
  );
  _expectInPanel(
    tester,
    lines: const {'COPY A': 72, 'Format': 180, 'Size': 224},
    round: const Offset(26, 108),
  );
  final decide = tester.getRect(buttonNamed('Not duplicates'));
  expect(decide.top, closeTo(624, 4));
  _expectAbovePlayer(tester, decide);
}

Finder _named(String spokenLabel) => find.byWidgetPredicate(
  (part) => part is Button && part.spokenLabel == spokenLabel,
);

/// [part] is all on the page, which ends where the player bar begins.
void _expectAbovePlayer(WidgetTester tester, Rect part) {
  expect(
    part.bottom,
    lessThanOrEqualTo(tester.getRect(find.byType(DuplicatesPage)).bottom),
  );
}

void _stateTests() {
  const unreachable = ErrorStatus(
    message: 'Possible duplicates needs a connection',
    canRetry: false,
  );
  const failed = ErrorStatus(
    message: "Couldn't load possible duplicates.",
    canRetry: true,
  );
  for (final (name, state, words) in [
    (
      'loading',
      duplicatesState(
        status: const LoadingStatus(),
        summaryStatus: const LoadingStatus(),
        header: null,
        openCount: null,
        dismissedCount: null,
      ),
      'Loading…',
    ),
    (
      'empty_open',
      duplicatesState(
        status: const EmptyStatus(message: 'No pairs to review'),
        openCount: 0,
      ),
      'No pairs to review',
    ),
    (
      'empty_dismissed',
      duplicatesState(
        filter: .dismissed,
        status: const EmptyStatus(message: 'No dismissed pairs'),
      ),
      'No dismissed pairs',
    ),
    (
      'unreachable',
      duplicatesState(
        status: unreachable,
        summaryStatus: unreachable,
        header: null,
        openCount: null,
        dismissedCount: null,
        isOffline: true,
      ),
      'Possible duplicates needs a connection',
    ),
    (
      'failed',
      duplicatesState(status: failed, header: null),
      "Couldn't load possible duplicates.",
    ),
    (
      'dismissed',
      duplicatesState(filter: .dismissed, dismissedCount: 1, canGoNext: false),
      'Pair 1 of 1',
    ),
  ]) {
    testWidgets('the page in the state "$name"', (tester) async {
      await _draw(
        tester,
        name,
        state: state,
        expectDrawn: (_) {
          expect(
            find.textContaining(
              RegExp(RegExp.escape(words), caseSensitive: false),
            ),
            findsWidgets,
          );
          if (name == 'dismissed') {
            expect(buttonNamed('Restore'), findsOneWidget);
            expect(buttonNamed('Not duplicates'), findsNothing);
          }
        },
      );
    });
  }
}

void _copyStateTests() {
  for (final (name, state, copies, words) in [
    (
      'deleting',
      duplicatesState(),
      copyState(canDelete: false, deleteStatus: 'Deleting'),
      'Deleting',
    ),
    (
      'no_delete',
      duplicatesState(),
      copyState(offersDelete: false, canDelete: false),
      'Format',
    ),
    (
      'missing_file',
      duplicatesState(
        pair: approvedPair(
          a: approvedCopy(
            'a',
            format: 'FLAC',
            bitrate: '900 kbps',
            added: '3 Dec 2026',
            fileProblem: 'File missing on the server',
          ),
        ),
      ),
      copyState(),
      'File missing on the server',
    ),
    (
      'unknown_size',
      duplicatesState(),
      copyState(
        trackA: libraryCopy('a', size: null, bitDepth: null),
        hasTrackB: false,
      ),
      'Format',
    ),
  ]) {
    testWidgets('the page in the state "$name"', (tester) async {
      await _draw(
        tester,
        name,
        state: state,
        copies: copies,
        showsEndOnWide: true,
        expectDrawn: (_) {
          expect(
            find.textContaining(RegExp(words), skipOffstage: false),
            findsWidgets,
          );
          if (name == 'no_delete') {
            expect(buttonNamed('Delete this copy'), findsNothing);
          }
          if (name == 'unknown_size') {
            expect(find.text('Size', skipOffstage: false), findsNothing);
          }
        },
      );
    });
  }
}
