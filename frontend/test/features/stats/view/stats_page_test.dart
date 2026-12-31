// What the page shows around the chart, and what its buttons ask for.
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart' show StateProvider;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/stats/stats.dart';
import 'package:frontend/features/stats/stats_viewmodel.dart';
import 'package:frontend/features/stats/view/low_menu_button.dart';
import 'package:frontend/features/stats/view/stats_period_buttons.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/app/sync_line.dart';
import 'package:frontend/ui/design/box.dart';

import '../../../helpers/app_fonts.dart';
import '../fake_stats_commands.dart';
import 'stats_page_stage.dart';
import 'stats_samples.dart';

void main() {
  setUpAll(loadAppFonts);

  _frameTests();
  _periodTests();
  _periodNameTests();
  _periodFrameTests();
  _allTimeTests();
  _refreshTests();
  _lineTests();
  _statusTests();
  _buttonLineTests();
  _placeTests();
  _totalsTests();
}

const _windows = [compactWindow, wideWindow];

const _currentPeriod = StatsPeriod(
  title: 'December 2026',
  shortTitle: 'Dec 2026',
  canGoNext: false,
  canGoToCurrent: false,
);

void _frameTests() {
  testWidgets('each frame can be chosen but the one that is shown', (
    tester,
  ) async {
    final commands = await showStats(tester, statsState());
    for (final frame in ['Day', 'Week', 'Month', 'Year', 'All time']) {
      await pressOnPage(tester, 'tab $frame');
    }
    expect(commands.calls, [
      'frame day',
      'frame month',
      'frame year',
      'frame allTime',
    ]);
  });
}

void _periodTests() {
  for (final window in _windows) {
    testWidgets('the buttons of the period ask for the one before, the next, '
        'the current one and the picker, ${window.width} wide', (tester) async {
      final commands = await showStats(tester, statsState(), window: window);
      for (final button in [
        'Previous week',
        'Next week',
        'This week',
        'Choose a week: November 2026',
      ]) {
        await pressOnPage(tester, 'button $button');
      }
      expect(commands.calls, ['previous', 'next', 'current', 'period']);
    });
  }

  testWidgets('on the current period only the one before and the picker can be '
      'pressed', (tester) async {
    final commands = await showStats(
      tester,
      statsState(frame: .month, period: _currentPeriod),
    );
    for (final button in [
      'Next month',
      'This month',
      'Previous month',
      'Choose a month: December 2026',
    ]) {
      await pressOnPage(tester, 'button $button');
    }
    expect(commands.calls, ['previous', 'period']);
  });
}

void _periodNameTests() {
  testWidgets('a phone has the short name on the button and the long one below '
      'the title, and a wide page only the long one', (tester) async {
    await showStats(tester, statsState());
    expect(linesReading(tester, 'Nov 2026'), hasLength(1));
    final [long] = linesReading(tester, 'November 2026');
    expect(long.bottom, lessThan(targetsNamed(tester, 'tab Day').single.top));

    await showStats(tester, statsState(), window: wideWindow);
    expect(linesReading(tester, 'Nov 2026'), isEmpty);
    final [onButton] = linesReading(tester, 'November 2026');
    final [button] = targetsNamed(
      tester,
      'button Choose a week: November 2026',
    );
    expect(button.contains(onButton.center), isTrue);
  });
}

void _periodFrameTests() {
  testWidgets('on a wide page the frame of the button that names the period is '
      'as high as its label, level with the top of the others, and takes a '
      'press below it too', (tester) async {
    final commands = await showStats(tester, statsState(), window: wideWindow);
    Rect frameOf(Type button) => tester.getRect(
      find.descendant(of: find.byType(button), matching: find.byType(Box)).last,
    );
    final chooser = frameOf(LowMenuButton);
    final jump = frameOf(StatsPeriodButtons);
    expect(chooser.height, closeTo(30, 1));
    expect(jump.height, 44);
    expect(chooser.top, jump.top);

    await tester.tapAt(chooser.bottomCenter + const Offset(0, 13));
    expect(commands.calls, ['period']);
  });
}

void _allTimeTests() {
  for (final window in _windows) {
    testWidgets('all time has the day of the first listen in the place of the '
        'buttons, ${window.width} wide', (tester) async {
      await showStats(tester, statsState(), window: window);
      final [button] = targetsNamed(tester, 'button Next week');
      await showStats(
        tester,
        statsState(
          frame: .allTime,
          period: null,
          numbers: numbersOf(threeDays, since: 'Since 14 Mar 2024'),
        ),
        window: window,
      );
      final [since] = linesReading(tester, 'Since 14 Mar 2024');
      expect(since.center.dy, closeTo(button.center.dy, 3));
      expect([
        for (final word in ['Previous', 'Next', 'Choose', 'This'])
          ...find.bySemanticsLabel(RegExp('^$word ')).evaluate(),
      ], isEmpty);
    });
  }
}

void _refreshTests() {
  testWidgets('Refresh asks for new numbers, and is off when the state says '
      'so', (tester) async {
    final online = await showStats(tester, statsState());
    await pressOnPage(tester, 'button Refresh');
    expect(online.calls, ['refresh']);

    final offline = await showStats(tester, statsState(isOffline: true));
    await pressOnPage(tester, 'button Refresh');
    expect(offline.calls, isEmpty);
  });
}

void _lineTests() {
  for (final window in _windows) {
    testWidgets('a sync that failed and the note stand above the frames, and '
        'the numbers stay, ${window.width} wide', (tester) async {
      final commands = await showStats(
        tester,
        statsState(syncLine: const SyncFailedLine(), note: 'Two are missing.'),
        window: window,
      );
      final [sync] = linesReading(tester, SyncFailedLine.sentence);
      final [note] = linesReading(tester, 'Two are missing.');
      expect(sync.bottom, lessThan(note.top));
      expect(note.bottom, lessThan(targetsNamed(tester, 'tab Day').single.top));
      expect(linesReading(tester, '150'), isNotEmpty);

      await pressOnPage(tester, 'button Try again');
      expect(commands.calls, ['refresh']);
    });
  }

  testWidgets('the line of a restored server leads to the settings', (
    tester,
  ) async {
    final commands = await showStats(
      tester,
      statsState(syncLine: const ServerRestoredLine()),
    );
    await pressOnPage(tester, 'button Settings');
    expect(commands.calls, ['settings']);
  });
}

void _statusTests() {
  for (final (name, status, words) in [
    ('loads', const LoadingStatus(), 'Loading…'),
    ('has no listens', const EmptyStatus(message: noListensMessage), null),
    (
      'failed',
      const ErrorStatus(message: statsLoadFailedMessage, canRetry: true),
      statsLoadFailedMessage,
    ),
  ]) {
    testWidgets('a page that $name has no numbers, and another frame can be '
        'chosen', (tester) async {
      final commands = await showStats(tester, statsState(status: status));
      expect(find.textContaining(words ?? noListensMessage), findsWidgets);
      expect(linesReading(tester, 'UNIQUE TRACKS'), isEmpty);
      await pressOnPage(tester, 'tab Year');
      expect(commands.calls, ['frame year']);
    });
  }

  testWidgets('Try again reads the numbers that could not be read', (
    tester,
  ) async {
    final commands = await showStats(
      tester,
      statsState(
        status: const ErrorStatus(
          message: statsLoadFailedMessage,
          canRetry: true,
        ),
      ),
    );
    await pressOnPage(tester, 'button Try again');
    expect(commands.calls, ['retry']);
  });
}

void _buttonLineTests() {
  testWidgets(
    'the buttons of every frame and the day of the first listen stand '
    'on the same line, however wide the page',
    (tester) async {
      for (var width = 1000.0; width <= 1280; width += 20) {
        final window = Size(width, 800);
        bool isAboveFrames(String text) =>
            linesReading(tester, text).single.bottom <
            linesReading(tester, 'DAY').single.top;

        final raised = <String, bool>{};
        for (final name in ['day', 'week', 'month', 'year']) {
          final state = approvedStats[name]!;
          await showStats(tester, state, window: window);
          raised[name] = isAboveFrames(state.frame.currentLabel!.toUpperCase());
        }
        await showStats(tester, approvedStats['all_time']!, window: window);
        raised['all_time'] = isAboveFrames('Since 14 Mar 2024');
        expect(raised.values.toSet(), hasLength(1), reason: '$width: $raised');
      }
    },
  );
}

void _placeTests() {
  for (final (name, status) in [
    ('load again', const LoadingStatus()),
    (
      'could not be read',
      const ErrorStatus(message: statsLoadFailedMessage, canRetry: true),
    ),
  ]) {
    testWidgets('the page comes back where it was after numbers that $name', (
      tester,
    ) async {
      final shown = StateProvider<StatsState>((_) => heavyDay);
      await showOnStatsStage(
        tester,
        const StatsPage(),
        // Lower than the page, so that it scrolls.
        window: const Size(390, 600),
        overrides: [
          statsStateProvider.overrideWithBuild((ref, _) => ref.watch(shown)),
          statsCommandsProvider.overrideWithValue(FakeStatsCommands()),
        ],
      );
      Future<void> show(StatsState state) async {
        ProviderScope.containerOf(
          tester.element(find.byType(StatsPage)),
        ).read(shown.notifier).state = state;
        await tester.pump();
        await tester.pump();
      }

      final atTop = barsOnPage(tester).first.rect.top;
      await tester.drag(find.byType(StatsPage), const Offset(0, -60));
      await tester.pump();
      final before = barsOnPage(tester).first.rect.top;
      expect(before, lessThan(atTop - 20));

      await show(statsState(status: status));
      expect(barsOnPage(tester), isEmpty);
      await show(heavyDay);
      expect(barsOnPage(tester).first.rect.top, closeTo(before, 0.1));
    });
  }
}

void _totalsTests() {
  for (final (window, perLine) in [(compactWindow, 2), (wideWindow, 4)]) {
    testWidgets('the totals stand $perLine beside each other, each value under '
        'its label, ${window.width} wide', (tester) async {
      await showStats(tester, statsState(), window: window);
      final labels = [
        for (final total in sampleTotals)
          linesReading(tester, total.label.toUpperCase()).single,
      ];
      final values = [
        for (final total in sampleTotals)
          linesReading(tester, total.value).first,
      ];
      for (final (index, label) in labels.indexed) {
        final first = labels[index - index % perLine];
        expect(label.top, closeTo(first.top, 0.1));
        expect(values[index].left, closeTo(label.left, 3));
        expect(values[index].center.dy, greaterThan(label.bottom));
        if (index % perLine > 0) {
          expect(label.left, greaterThan(labels[index - 1].right));
        }
      }
      expect({for (final label in labels) label.top}, hasLength(4 ~/ perLine));
      expect(_spokenValue(tester, 'Qualified plays'), '150');
    });
  }
}

String _spokenValue(WidgetTester tester, String label) =>
    tester.getSemantics(find.bySemanticsLabel(label)).value;
