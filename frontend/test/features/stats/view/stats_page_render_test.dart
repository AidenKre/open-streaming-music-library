import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/stats/stats.dart';
import 'package:frontend/features/stats/stats_viewmodel.dart';
import 'package:frontend/features/stats/view/stats_period_buttons.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/app/navigation.dart';
import 'package:frontend/models/condition_texts.dart';
import 'package:frontend/ui/design/box.dart';

import '../../../helpers/app_fonts.dart';
import '../../../ui/shell/sample_app_frame.dart' hide linesReading;
import 'stats_page_stage.dart';
import 'stats_samples.dart';

/// The page in the frame of the app, with the sample content of the approved
/// pages and at the places that they have it.
void main() {
  setUpAll(loadAppFonts);

  _approvedTests();
  _themeTests();
  _dockedTests();
  _heavyTests();
  _statusTests();
  _noteTests();
}

Future<void> _draw(
  WidgetTester tester,
  StatsState state, {
  required String name,
  List<Size> windows = const [compactWindow, wideWindow],
  String theme = 'dark',
  bool isQueueOpen = false,
  required void Function(Size window) expectDrawn,
}) => drawInSampleFrame(
  tester,
  const StatsPage(),
  page: 'stats',
  name: name,
  tab: .home,
  overrides: statsFakes(state),
  windows: windows,
  theme: theme,
  isQueueOpen: isQueueOpen,
  prepare: (_) async {
    ProviderScope.containerOf(
      tester.element(find.byType(StatsPage)),
    ).read(navigationCommandsProvider).open(const OpenStats(), tab: .home);
    await tester.pump();
  },
  expectDrawn: expectDrawn,
);

/// Checks the buttons above the numbers and the first line of the numbers, by
/// the places that every approved page has them at.
void _expectHead(WidgetTester tester, Size window, {bool isAllTime = false}) {
  final isWide = window == wideWindow;
  expectTextsAt(tester, {
    'LISTENING TIME': isWide ? const Offset(50, 256) : const Offset(20, 264),
    'QUALIFIED PLAYS': isWide ? const Offset(342, 256) : const Offset(210, 264),
    'UNIQUE TRACKS': isWide ? const Offset(634, 256) : const Offset(20, 336),
  });
  expectTextsAt(tester, {
    'DAY': isWide ? const Offset(65, 203) : const Offset(21, 155),
    'ALL TIME': isWide ? const Offset(399.4, 203) : const Offset(251.4, 155),
  });
  if (isAllTime) {
    expectTextsAt(tester, {
      'Since 14 Mar 2024': isWide
          ? const Offset(1063, 204)
          : const Offset(18, 208),
    });
    return;
  }
  if (isWide) return;
  expectTextsAt(tester, const {
    '<': Offset(31.3, 207),
    '>': Offset(223.3, 207),
  });
}

void _approvedTests() {
  for (final MapEntry(key: name, value: state) in approvedStats.entries) {
    testWidgets('the numbers of one $name stand as approved', (tester) async {
      await _draw(
        tester,
        state,
        name: name,
        expectDrawn: (window) {
          _expectHead(tester, window, isAllTime: name == 'all_time');
          final chart = switch ((name, window == wideWindow)) {
            ('month', _) => const <String, Offset>{},
            ('day', false) => const {
              'MINUTES PER HOUR': Offset(18, 414),
              '12 AM': Offset(18, 459),
              '7:00': Offset(18, 489),
              '24': Offset(356, 579),
            },
            ('year', false) => const {
              'HOURS PER MONTH': Offset(18, 414),
              'Jan': Offset(18, 459),
              'Feb': Offset(18, 489),
            },
            ('week', false) => const {
              'MINUTES PER DAY': Offset(18, 414),
              'Mon': Offset(57, 554),
              'Sun': Offset(337, 554),
            },
            ('week', true) => const {
              '23 - 29 Nov 2026': Offset(819.4, 196),
              'MINUTES PER DAY': Offset(50, 332),
              'Mon': Offset(163, 486),
              'Sun': Offset(1109, 486),
              '100': Offset(64, 389),
            },
            ('day', true) => const {'MINUTES PER HOUR': Offset(50, 332)},
            ('year', true) => const {'HOURS PER MONTH': Offset(50, 332)},
            (_, true) => const {'DAYS PER YEAR': Offset(50, 332)},
            (_, false) => const {'DAYS PER YEAR': Offset(18, 414)},
          };
          expectTextsAt(tester, chart);
        },
      );
    });
  }
}

void _themeTests() {
  for (final name in ['month', 'week']) {
    testWidgets('the numbers of one $name in the light theme', (tester) async {
      await _draw(
        tester,
        approvedStats[name]!,
        name: '${name}_light',
        theme: 'light',
        windows: [compactWindow, if (name == 'month') wideWindow],
        expectDrawn: (window) => _expectHead(tester, window),
      );
    });
  }
}

void _dockedTests() {
  testWidgets('beside the open queue the buttons of the period stand above the '
      'frames', (tester) async {
    await _draw(
      tester,
      approvedStats['month']!,
      name: 'month_docked',
      windows: const [wideWindow],
      isQueueOpen: true,
      expectDrawn: (_) {
        expectTextsAt(tester, const {
          'DAY': Offset(65, 203),
          'THIS MONTH': Offset(705, 143),
          'November 2026': Offset(410, 136),
          'QUALIFIED PLAYS': Offset(242, 256),
          'UNIQUE TRACKS': Offset(434, 256),
          'ACTIVE DAYS': Offset(626, 256),
        });
        final [button] = targetsNamed(tester, 'button This month');
        final frame = tester.getRect(
          find
              .descendant(
                of: find.byType(StatsPeriodButtons),
                matching: find.byType(Box),
              )
              .last,
        );
        expect(frame.top, closeTo(130, 0.1));
        expect(frame.right, closeTo(816, 0.1));
        expect(button.height, greaterThanOrEqualTo(44));
      },
    );
  });

  testWidgets('beside the open queue the day of the first listen stands where '
      'the buttons do', (tester) async {
    await _draw(
      tester,
      approvedStats['all_time']!,
      name: 'all_time_docked',
      windows: const [wideWindow],
      isQueueOpen: true,
      expectDrawn: (_) {
        expectTextsAt(tester, const {
          'DAY': Offset(65, 203),
          'Since 14 Mar 2024': Offset(664, 144),
        });
      },
    );
  });
}

void _heavyTests() {
  testWidgets('a heavy day has its numbers beside the bars', (tester) async {
    await _draw(
      tester,
      heavyDay,
      name: 'heavy_day',
      expectDrawn: (window) {
        _expectHead(tester, window);
        expect(linesReading(tester, '58'), hasLength(1));
        expect(barsOnPage(tester), hasLength(window == wideWindow ? 24 : 10));
      },
    );
  });

  testWidgets('a heavy week is told in hours', (tester) async {
    await _draw(
      tester,
      heavyWeek,
      name: 'heavy_week',
      windows: const [compactWindow],
      expectDrawn: (_) {
        expect(linesReading(tester, 'HOURS PER DAY'), hasLength(1));
        expect(linesReading(tester, '7.9'), hasLength(1));
        expect(linesReading(tester, '8'), hasLength(1));
      },
    );
  });
}

void _statusTests() {
  for (final (name, status, windows) in [
    (
      'none',
      const EmptyStatus(message: noListensMessage),
      const [compactWindow, wideWindow],
    ),
    ('loading', const LoadingStatus(), const [compactWindow]),
    (
      'error',
      const ErrorStatus(message: statsLoadFailedMessage, canRetry: true),
      const [compactWindow],
    ),
  ]) {
    testWidgets('the page keeps its frames and buttons: $name', (tester) async {
      await _draw(
        tester,
        statsState(status: status, frame: .month),
        name: name,
        windows: windows,
        expectDrawn: (_) {
          expect(targetsNamed(tester, 'tab Month'), hasLength(1));
          expect(targetsNamed(tester, 'button Previous month'), hasLength(1));
          expect(linesReading(tester, 'UNIQUE TRACKS'), isEmpty);
        },
      );
    });
  }
}

void _noteTests() {
  for (final (name, note, windows) in [
    (
      'note_not_synced',
      historyNotSyncedMessage,
      const [compactWindow, wideWindow],
    ),
    (
      'note_not_uploaded',
      '3 listens from this device are not uploaded yet.',
      const [compactWindow],
    ),
  ]) {
    testWidgets('the note above the numbers: $name', (tester) async {
      final week = approvedStats['week']!;
      await _draw(
        tester,
        statsState(
          note: note,
          frame: week.frame,
          period: week.period,
          numbers: week.numbers,
        ),
        name: name,
        windows: windows,
        expectDrawn: (_) {
          final words = wordsOnPage(tester).join(' ');
          expect(words, contains(note));
          expect(words, contains('UNIQUE TRACKS'));
        },
      );
    });
  }
}
