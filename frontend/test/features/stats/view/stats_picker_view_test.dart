// The period picker as the page draws it over itself.
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/stats/stats.dart';
import 'package:frontend/features/stats/stats_viewmodel.dart';
import 'package:frontend/features/stats/view/stats_picker.dart';
import 'package:frontend/models/stats_period.dart';

import '../../../helpers/activity_fakes.dart' show testValue;
import '../../../helpers/app_fonts.dart';
import '../../../ui/design/print_piece.dart' show linesOf, targetsOf;
import '../fake_stats_commands.dart';
import 'picker_samples.dart';
import 'stats_page_stage.dart';

void main() {
  setUpAll(loadAppFonts);

  _commandTests();
  _openingTests();
}

final _picker = find.byType(StatsPickerSheet);

/// The page over a state that [set] changes.
Future<({FakeStatsCommands commands, Future<void> Function(StatsState) set})>
_show(WidgetTester tester, StatsState first) async {
  final commands = FakeStatsCommands();
  final held = testValue(first);
  await showOnStatsStage(
    tester,
    const StatsPage(),
    window: compactWindow,
    overrides: [
      statsStateProvider.overrideWithBuild((ref, _) => ref.watch(held)),
      statsCommandsProvider.overrideWithValue(commands),
    ],
  );
  await _settle(tester);
  return (
    commands: commands,
    set: (StatsState state) async {
      ProviderScope.containerOf(
        tester.element(find.byType(StatsPage)),
      ).read(held.notifier).set(state);
      await _settle(tester);
    },
  );
}

Future<void> _settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
  await tester.pump(const Duration(milliseconds: 300));
}

Future<void> _press(WidgetTester tester, String name) async {
  final target = targetsOf(
    tester,
    _picker,
  ).singleWhere((target) => target.name == name);
  await tester.tapAt(tester.getTopLeft(_picker) + target.rect.center);
  await tester.pump();
}

StatsState _state(StatsFrame frame, StatsPicker? picker) =>
    statsState(frame: frame, picker: picker);

void _commandTests() {
  testWidgets('each button and day of the picker sends its command, and a day '
      'to come sends none', (tester) async {
    final (:commands, :set) = await _show(tester, _state(.week, weekPicker));

    // The chosen day is pressed over its whole row, as the others are.
    expect(
      [
        for (final target in targetsOf(tester, _picker))
          if (target.name == 'button 23 November 2026' ||
              target.name == 'button 16 November 2026')
            target.rect.height,
      ],
      [44, 44],
    );
    for (final name in [
      'button Previous month',
      'button Next month',
      'button 16 November 2026',
      'button 4 December 2026',
      'button This week',
      'button Close',
    ]) {
      await _press(tester, name);
    }

    expect(commands.calls, [
      'picker previous',
      'picker next',
      'pick ${DateTime.utc(2026, 11, 16)}',
      'current',
      'close picker',
    ]);

    // The page of today cannot be turned on.
    await set(
      _state(
        .day,
        daysPage(
          'December 2026',
          DateTime.utc(2026, 11, 30),
          month: 12,
          isChosen: (_) => false,
          canGoNext: false,
        ),
      ),
    );
    commands.calls.clear();
    await _press(tester, 'button Next month');
    expect(commands.calls, isEmpty);
  });

  testWidgets('a press beside the picker closes it', (tester) async {
    final (:commands, set: _) = await _show(tester, _state(.year, yearPicker));

    await tester.tapAt(const Offset(200, 800));
    await _settle(tester);

    expect(commands.calls, ['close picker']);
    expect(_picker, findsNothing);
  });
}

void _openingTests() {
  testWidgets('the picker opens and closes with its state, and shows each page '
      'it is turned to', (tester) async {
    final (commands: _, :set) = await _show(tester, _state(.month, null));
    expect(_picker, findsNothing);
    Iterable<String> words() => [
      for (final line in linesOf(tester, _picker)) line.text,
    ];

    await set(_state(.month, monthPicker));
    expect(words(), containsAll(['2026', 'Jan', 'Dec']));
    await set(_state(.year, yearPicker));
    expect(words(), containsAll(['2021 - 2026', '2021', 'THIS YEAR']));
    Color? colorOf(String year) => tester
        .widget<Text>(find.descendant(of: _picker, matching: find.text(year)))
        .style
        ?.color;
    // 2021 has no listens, 2024 has.
    expect(colorOf('2021'), isNot(colorOf('2024')));
    await set(_state(.day, dayPicker));
    expect(words(), containsAll(['December 2026', 'Mon', 'Sun', 'TODAY']));
    await set(_state(.day, null));
    expect(_picker, findsNothing);
  });
}
