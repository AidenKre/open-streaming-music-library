import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/playback/playback_requests.dart';
import 'package:frontend/ui/search_page.dart';

import '../../helpers/pump_app.dart';
import '../../helpers/run_async_until.dart';
import '../design/buttons.dart' show buttonNamed;
import 'app_frame_stage.dart' show setWindow;
import 'signed_in_stage.dart';

late SignedInStage _stage;

/// Shuffle library and the connection in the signed-in frame, over the real
/// library and its actions.
void main() {
  _stage = SignedInStage();
  _shuffleTests();
}

Future<void> _showsButton(WidgetTester tester, String name) => runAsyncUntil(
  tester,
  () => buttonNamed(name).hitTestable().evaluate().isNotEmpty,
  reason: 'the button $name',
);

/// The tracks that a press on the button [name] plays, in the order of their
/// ids.
Future<List<String>> _shuffledBy(WidgetTester tester, String name) async {
  final calls = _stage.harness.audio.calls..clear();
  await tester.tap(buttonNamed(name));
  await runAsyncUntil(tester, () => calls.isNotEmpty, reason: 'the start');
  await tester.pumpAndSettle();
  final call = calls.single;
  expect(call['method'], 'playWholeList');
  expect(call['shuffle'], ShuffleStart.random);
  return [...call['uuids']! as List<String>]..sort();
}

void _shuffleTests() {
  testWidgets('a wide frame shuffles the whole library whatever Search shows, '
      'and offline, on the same page, all that is on the device; a narrow one '
      'has no such button', (tester) async {
    await _stage.show(tester, size: desktopWindow);
    navigationOf(tester).selectTab(.search);
    await tester.pumpAndSettle();
    await typeSearch(tester, 'Remote');
    await _showsButton(tester, 'Shuffle library');
    expect(find.text('online'), findsOneWidget);
    expect(await _shuffledBy(tester, 'Shuffle library'), ['d1', 's1']);

    final page = tester.state(find.byType(SearchPage));
    _stage.harness.offline.set(true);
    await _showsButton(tester, 'Shuffle downloaded');
    expect(find.text('offline'), findsOneWidget);
    expect(await _shuffledBy(tester, 'Shuffle downloaded'), ['d1']);
    expect(tester.state(find.byType(SearchPage)), same(page));

    setWindow(tester, phoneWindow);
    await tester.pumpAndSettle();
    expect(buttonNamed('Shuffle downloaded'), findsNothing);
    expect(find.text('offline'), findsNothing);
    await teardownTree(tester);
  });
}
