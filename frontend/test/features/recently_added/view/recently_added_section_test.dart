import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/recently_added/recently_added.dart';
import 'package:frontend/features/recently_added/recently_added_viewmodel.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/condition_texts.dart';

import '../../../helpers/app_fonts.dart';
import '../../../helpers/mouse.dart';
import '../fake_recently_added_commands.dart';
import 'recently_added_page_stage.dart';

void main() {
  setUpAll(loadAppFonts);

  _rowTests();
  _failedReadTests();
  _withoutRowsTests();
}

List<Override> _fakes(
  RecentlyAddedState state,
  RecentlyAddedCommands commands,
) => [
  recentlyAddedSectionStateProvider.overrideWithBuild((_, _) => state),
  recentlyAddedSectionCommandsProvider.overrideWithValue(commands),
];

/// Shows the section in the column that Home has for it on a wide page.
Future<FakeRecentlyAddedCommands> _show(
  WidgetTester tester,
  RecentlyAddedState state, {
  VoidCallback? onSeeAll,
}) async {
  final commands = FakeRecentlyAddedCommands();
  await showOnAddedStage(
    tester,
    Align(
      alignment: .topLeft,
      child: SizedBox(
        width: 336,
        child: RecentlyAddedSection(onSeeAll: onSeeAll ?? () {}),
      ),
    ),
    window: wideWindow,
    overrides: _fakes(state, commands),
  );
  return commands;
}

void _rowTests() {
  testWidgets('the section has the first four tracks, plays the pressed one '
      'and leaves See all to its page', (tester) async {
    var seeAlls = 0;
    final commands = await _show(
      tester,
      addedState(
        content: listOf(
          .tracks,
          rows: [
            for (var id = 8; id > 0; id--)
              trackRow('$id', 'Track $id', album: 'Air', when: 'Friday'),
          ],
        ),
      ),
      onSeeAll: () => seeAlls++,
    );
    for (final id in ['8', '5']) {
      final typed = wordsIn(tester, addedRowOf(.tracks, id)).join(' ');
      expect(typed, startsWith('Track $id Ann'));
      expect(typed, endsWith('Friday'));
    }
    expect(addedRowOf(.tracks, '4'), findsNothing);

    await pressButton(tester, 'See all recently added');
    expect(seeAlls, 1);
    expect(commands.calls, isEmpty);
    await tester.tap(addedRowOf(.tracks, '5'));
    await rightClickAt(tester, tester.getCenter(addedRowOf(.tracks, '7')));
    expect(commands.calls, ['tap tracks 5', 'right click tracks 7']);
  });
}

void _failedReadTests() {
  testWidgets('a later read that fails is said below the rows, and can be '
      'tried again', (tester) async {
    final commands = await _show(
      tester,
      addedState(
        content: listOf(.tracks),
        moreStatus: const ErrorStatus(
          message: libraryRowsFailedMessage,
          canRetry: true,
        ),
      ),
    );
    final message = tester.getRect(find.text(libraryRowsFailedMessage));
    final lastRow = tester.getRect(addedRowOf(.tracks, twoTracks.last.row.id));
    expect(message.top, greaterThanOrEqualTo(lastRow.bottom));
    await pressButton(tester, 'Try again');
    expect(commands.calls, ['retry']);
  });
}

void _withoutRowsTests() {
  testWidgets('without a row the section says why, or takes no room where the '
      'library has no music', (tester) async {
    final section = find.byType(RecentlyAddedSection);
    await _show(tester, withoutRows(const EmptyStatus(), tab: .tracks));
    expect(tester.getSize(section).height, 0);

    await _show(
      tester,
      withoutRows(
        const EmptyStatus(message: 'No downloaded tracks'),
        tab: .tracks,
      ),
    );
    expect(linesReading(tester, 'No downloaded tracks'), hasLength(1));

    await _show(tester, withoutRows(const LoadingStatus(), tab: .tracks));
    // As high as with its four rows, so that nothing below it moves.
    final loading = tester.getSize(section).height;
    await _show(
      tester,
      addedState(
        content: listOf(
          .tracks,
          rows: [for (final id in 'dcba'.split('')) trackRow(id, 'Oak')],
        ),
      ),
    );
    expect(tester.getSize(section).height, closeTo(loading, 0.1));

    final commands = await _show(
      tester,
      withoutRows(
        const ErrorStatus(message: libraryLoadFailedMessage, canRetry: true),
        tab: .tracks,
      ),
    );
    await pressButton(tester, 'Try again');
    expect(commands.calls, ['retry']);
  });
}
