import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/top_bar/top_bar.dart';
import 'package:frontend/features/top_bar/top_bar_viewmodel.dart';
import 'package:frontend/ui/design/button.dart';

import '../../helpers/mouse.dart';
import '../../helpers/osml_app.dart';
import '../../helpers/page_smoke.dart';
import '../../helpers/pump_app.dart';
import '../../helpers/typed_parts.dart';
import 'fake_top_bar.dart';

void main() {
  _wordTests();
  _roomTests();
  _pressTests();
  _smokeTests();
}

const _both = Align(
  alignment: .topLeft,
  child: Wrap(
    spacing: 20,
    children: [ShuffleLibraryButton(), ConnectionText()],
  ),
);

Future<FakeTopBarCommands> _show(WidgetTester tester, TopBarState state) async {
  final commands = FakeTopBarCommands();
  await pumpApp(
    tester,
    _both,
    overrides: topBarFakes(state, commands: commands),
    wrap: (page, overrides) => ProviderScope(
      key: UniqueKey(),
      overrides: overrides,
      child: osmlApp(.dark, page),
    ),
  );
  return commands;
}

void _wordTests() {
  testWidgets('the connection reads online, with the number of tracks where '
      'it is known, or offline alone', (tester) async {
    for (final (state, words) in const [
      (TopBarState(isOffline: false), '*online'),
      (TopBarState(isOffline: false, trackCount: 0), '*online0tracks'),
      (TopBarState(isOffline: false, trackCount: 1), '*online1track'),
      (TopBarState(isOffline: false, trackCount: 48213), '*online48,213tracks'),
      (TopBarState(isOffline: true), 'xoffline'),
    ]) {
      await _show(tester, state);
      expect(typedIn(tester, find.byType(ConnectionText)), words);
      expect(find.byType(Button), findsNothing);
    }
  });
}

void _roomTests() {
  testWidgets('the room of the button stays free while there is nothing to '
      'shuffle, online and offline', (tester) async {
    final room = find.byType(ShuffleLibraryButton);
    for (final name in ['online', 'offline']) {
      final TopBarState(:isOffline, :shuffle) = topBarSamples[name]!;
      await _show(tester, TopBarState(isOffline: isOffline, shuffle: shuffle));
      final width = tester.getSize(find.byType(Button)).width;
      expect(tester.getSize(room).width, width, reason: name);

      await _show(tester, TopBarState(isOffline: isOffline));
      expect(find.byType(Button), findsNothing, reason: name);
      expect(tester.getSize(room).width, width, reason: name);
    }
  });
}

void _pressTests() {
  testWidgets('a press on the button is sent, but not while it is busy or '
      'off', (tester) async {
    for (final (name, calls) in [
      ('online', ['shuffle']),
      ('offline', ['shuffle']),
      ('busy', isEmpty),
      ('offline_nothing_downloaded', isEmpty),
    ]) {
      final state = topBarSamples[name]!;
      final commands = await _show(tester, state);
      expect(spokenLabels(tester), contains(startsWith(state.shuffle!.label)));
      await tester.tap(find.byType(ShuffleLibraryButton), warnIfMissed: false);
      expect(commands.calls, calls, reason: name);
    }
  });

  testWidgets('a mouse over the button and a screen reader are told why it is '
      'off, and nothing while it is on', (tester) async {
    const reason = 'Nothing here plays offline.';
    const away = Offset(700, 500);
    final mouse = await mouseAt(tester, away);
    for (final (name, tells) in [
      ('offline_nothing_downloaded', findsOneWidget),
      ('offline', findsNothing),
    ]) {
      await _show(tester, topBarSamples[name]!);
      final isSpoken = spokenLabels(tester).join('\n').contains(reason);
      expect(isSpoken, tells == findsOneWidget, reason: name);

      await mouse.moveTo(tester.getCenter(find.byType(ShuffleLibraryButton)));
      await tester.pump();
      expect(find.text(reason), tells, reason: name);
      await mouse.moveTo(away);
    }
    await mouse.removePointer();
  });
}

void _smokeTests() {
  testWidgets(
    'the button and the connection hold in each state, at every width and size '
    'of text',
    (tester) => smokePage<TopBarState>(
      tester,
      page: _both,
      states: topBarSamples,
      // They have no LoadStatus: what is not known is left out.
      statusOf: null,
      overridesFor: topBarFakes,
    ),
  );
}
