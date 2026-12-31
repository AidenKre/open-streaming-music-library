// The ranking page is connected to its state and its commands.
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/stats/stats.dart';
import 'package:frontend/features/stats/stats_viewmodel.dart';
import 'package:frontend/models/app/load_status.dart';

import '../../../helpers/app_fonts.dart';
import '../../../helpers/pump_app.dart';
import '../../../ui/design/print_piece.dart' show linesOf, targetsOf;
import '../fake_ranking_commands.dart';
import 'ranking_samples.dart';
import 'stats_page_stage.dart' show showOnStatsStage, compactWindow;

void main() {
  setUpAll(loadAppFonts);

  _contentTests();
  _commandTests();
  _moreTests();
}

final _page = find.byType(RankingPage);

Future<FakeRankingCommands> _show(
  WidgetTester tester,
  RankingState state,
) async {
  final commands = FakeRankingCommands();
  await showOnStatsStage(
    tester,
    RankingPage(samplePage),
    window: compactWindow,
    overrides: rankingFakes(state, commands: commands),
  );
  return commands;
}

List<String> _words(WidgetTester tester) => [
  for (final line in linesOf(tester, _page)) line.text,
];

Future<void> _press(WidgetTester tester, String name) async {
  final target = targetsOf(tester, _page).firstWhere((it) => it.name == name);
  await tester.tapAt(target.rect.center);
  await tester.pump();
}

void _contentTests() {
  testWidgets('the header has the count, and a row its rank, title and '
      'plays', (tester) async {
    await _show(
      tester,
      rankingState(rows: [rankingRow(7, 'Salt Line', plays: 18)]),
    );

    expect(_words(tester), containsAll(['Top tracks', '7', 'Salt Line']));
    expect(_words(tester), contains('84 tracks played in November 2026'));
    expect(_words(tester).join(' '), contains('18 plays'));
    await teardownTree(tester);
  });

  testWidgets('a row that left the library says so and has no Play', (
    tester,
  ) async {
    final commands = await _show(
      tester,
      rankingState(rows: [rankingRow(1, 'Salt Line', plays: 2, isGone: true)]),
    );

    expect(_words(tester).join(' '), contains('No longer available'));
    expect([
      for (final target in targetsOf(tester, _page)) target.name,
    ], isNot(contains('button Play Salt Line')));
    await tester.tapAt(tester.getCenter(find.text('Salt Line')));
    expect(commands.calls, isEmpty);
    await teardownTree(tester);
  });

  testWidgets('a Play that is off says why and sends nothing', (tester) async {
    final commands = await _show(
      tester,
      rankingState(
        rows: [rankingRow(1, 'Salt Line', plays: 2, canPlay: false)],
        canPlay: false,
        playOffReason: 'Nothing here plays offline.',
        isOffline: true,
      ),
    );

    expect(_words(tester), contains('Nothing here plays offline.'));
    await _press(tester, 'button Play Salt Line');
    await _press(tester, 'button Shuffle');
    expect(commands.calls, isEmpty);
    await teardownTree(tester);
  });
}

void _commandTests() {
  testWidgets('a row, its Play and the buttons over the list each send their '
      'command', (tester) async {
    final commands = await _show(
      tester,
      rankingState(rows: [rankingRow(1, 'Salt Line', plays: 2)]),
    );

    await tester.tapAt(tester.getCenter(find.text('Salt Line')));
    await tester.pump();
    await _press(tester, 'button Play Salt Line');
    await _press(tester, 'button Play');
    await _press(tester, 'button Shuffle');
    await tester.longPressAt(tester.getCenter(find.text('Salt Line')));
    await tester.pump();

    expect(commands.calls, [
      'tap Salt Line',
      'play row Salt Line',
      'play',
      'shuffle',
      'long press Salt Line',
    ]);
    await teardownTree(tester);
  });
}

void _moreTests() {
  testWidgets('the next rows are asked for only when there are some and the '
      'end is near', (tester) async {
    final commands = await _show(
      tester,
      rankingState(moreStatus: const LoadingStatus()),
    );
    await tester.pump();
    expect(commands.calls, contains('more'));
    await teardownTree(tester);

    final done = await _show(tester, rankingState());
    await tester.pump();
    expect(done.calls, isEmpty);
    await teardownTree(tester);
  });

  testWidgets('a later page that failed has Try again after the rows', (
    tester,
  ) async {
    final commands = await _show(
      tester,
      rankingState(
        rows: [rankingRow(1, 'Salt Line', plays: 2)],
        moreStatus: const ErrorStatus(
          message: rankingRowsFailedMessage,
          canRetry: true,
        ),
      ),
    );

    expect(_words(tester), contains(rankingRowsFailedMessage));
    await _press(tester, 'button Try again');
    expect(commands.calls, ['retry']);
    await teardownTree(tester);
  });
}
