import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/downloads/downloads_viewmodel.dart';

import '../../../helpers/app_fonts.dart';
import '../../../helpers/pressables.dart';
import '../../../ui/design/buttons.dart' show buttonNamed;
import 'changed_downloads_samples.dart';
import 'downloads_page_stage.dart';

/// What a second Enter does after one on Re-download.
void main() {
  setUpAll(loadAppFonts);

  _damagedRowTests();
  _damagedAllTests();
  _changedTests();
}

Finder _buttonOf(String title, String label) =>
    find.descendant(of: downloadRow(title), matching: buttonNamed(label));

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
        await _tabTo(tester, _buttonOf('Low Bridge', 'Re-download'));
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
      await focusButton(tester, _buttonOf('Slow Light', label));
    }
    await focusButton(tester, buttonNamed('Re-download all'));
    await pressKey(tester, LogicalKeyboardKey.enter);
    await changeDownloads(tester, _damaged({'d7', 'd3'}));
    await pressKey(tester, LogicalKeyboardKey.enter);
    expect(commands.calls, ['redownload all damaged']);
  });
}

void _changedTests() {
  testWidgets('Enter twice on Re-download of a changed download does not '
      'dismiss it', (tester) async {
    final [first, second, _] = approvedChanged;
    final commands = await showDownloads(
      tester,
      downloadsState(changed: [first, second]),
      width: 1280,
    );
    await tester.tap(buttonNamed('Review'));
    await tester.pumpAndSettle();
    await _tabTo(tester, _buttonOf('Second Sky', 'Re-download'));
    await pressKey(tester, LogicalKeyboardKey.enter);
    await changeDownloads(
      tester,
      downloadsState(
        changed: [
          first,
          changedRow(
            second.id,
            second.title,
            isRedownloading: true,
            offersRedownload: false,
          ),
        ],
      ),
    );
    await pressKey(tester, LogicalKeyboardKey.enter);
    expect(commands.calls, ['redownload changed c5']);
  });
}
