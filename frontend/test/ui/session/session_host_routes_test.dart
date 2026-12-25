import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/ui/session/session_host.dart';
import 'package:frontend/ui/session_controller.dart';

import '../../helpers/pump_app.dart';
import '../fake_session_controls.dart';

/// What the session host puts above its root, and takes away again.
void main() {
  _pushTests();
  _onTopTests();
  _closeTests();
}

/// A page with its [name] on it.
class _Page extends StatelessWidget {
  const _Page(this.name);

  final String name;

  @override
  Widget build(BuildContext context) => Scaffold(body: Text(name));
}

/// A navigator of its own, as a tab has one, whose first page is [name].
Widget _nested(String name) => Navigator(
  onGenerateRoute: (_) => MaterialPageRoute<void>(builder: (_) => _Page(name)),
);

/// Shows a session host over a tab with the page 'root'. The page of every
/// destination is 'answer'.
Future<void> _show(WidgetTester tester) => pumpApp(
  tester,
  SessionHost(root: _nested('root'), pageOf: (_, _) => const _Page('answer')),
  overrides: [sessionControlsProvider.overrideWithValue(FakeSessionControls())],
);

Element _at(WidgetTester tester, String name) =>
    tester.element(find.text(name, skipOffstage: false));

Future<void> _push(WidgetTester tester, String from, Widget page) async {
  SessionHost.push(_at(tester, from), page);
  await tester.pumpAndSettle();
}

Future<void> _back(WidgetTester tester) async {
  await tester.binding.handlePopRoute();
  await tester.pumpAndSettle();
}

void _pushTests() {
  testWidgets('a page is put on top of all that is on the host, and Back takes '
      'the pages away one by one', (tester) async {
    await _show(tester);
    await _push(tester, 'root', const _Page('one'));
    // The root is covered by now.
    await _push(tester, 'root', const _Page('two'));
    expect(find.text('two'), findsOneWidget);
    await _back(tester);
    expect(find.text('one'), findsOneWidget);
    await _back(tester);
    expect(find.text('root'), findsOneWidget);
    await teardownTree(tester);
  });

  testWidgets('without a session host nothing is pushed and nothing closed', (
    tester,
  ) async {
    await pumpApp(tester, const _Page('alone'));
    final alone = _at(tester, 'alone');
    unawaited(
      showDialog<void>(context: alone, builder: (_) => const Text('question')),
    );
    await tester.pumpAndSettle();
    SessionHost.push(alone, const _Page('one'));
    SessionHost.closeAboveRoot(alone);
    expect(SessionHost.openOnTop(alone, const OpenSearch()), isFalse);
    await tester.pumpAndSettle();
    expect(find.text('one'), findsNothing);
    expect(find.text('question'), findsOneWidget);
    await teardownTree(tester);
  });
}

void _onTopTests() {
  testWidgets('only a caller that stands on the host itself, above the root, '
      'gets a page on top of it', (tester) async {
    await _show(tester);

    Future<bool> openFrom(String caller) async {
      final isOpened = SessionHost.openOnTop(
        _at(tester, caller),
        const OpenConversions(),
      );
      await tester.pumpAndSettle();
      expect(
        find.text('answer'),
        isOpened ? findsOneWidget : findsNothing,
        reason: caller,
      );
      return isOpened;
    }

    expect(await openFrom('root'), isFalse);
    await _push(tester, 'root', _nested('inside a page above'));
    expect(await openFrom('inside a page above'), isFalse);
    expect(await openFrom('root'), isFalse, reason: 'covered by now');

    await _push(tester, 'root', const _Page('above'));
    expect(await openFrom('above'), isTrue);
    await _back(tester);
    expect(find.text('above'), findsOneWidget);
    await teardownTree(tester);
  });
}

void _closeTests() {
  testWidgets('all above the root closes, also a page that refuses to go, and '
      'whoever waits for an answer gets null', (tester) async {
    await _show(tester);
    unawaited(
      Navigator.of(_at(tester, 'root')).push(
        MaterialPageRoute<void>(builder: (_) => const _Page('page of a tab')),
      ),
    );
    await tester.pumpAndSettle();
    await _push(tester, 'root', const _Page('one'));
    await _push(
      tester,
      'root',
      const PopScope<Object?>(canPop: false, child: _Page('stays')),
    );
    final answers = <String, bool?>{};
    final context = _at(tester, 'stays');
    unawaited(
      showModalBottomSheet<bool>(
        context: context,
        builder: (_) => const Text('sheet'),
      ).then((answer) => answers['sheet'] = answer),
    );
    unawaited(
      showDialog<bool>(
        context: context,
        builder: (_) => const Text('question'),
      ).then((answer) => answers['question'] = answer),
    );
    await tester.pumpAndSettle();
    expect(find.text('question'), findsOneWidget);

    SessionHost.closeAboveRoot(context);
    // The same command twice.
    SessionHost.closeAboveRoot(_at(tester, 'page of a tab'));
    await tester.pumpAndSettle();
    expect(answers, {'sheet': null, 'question': null});
    for (final gone in ['one', 'stays', 'sheet', 'question']) {
      expect(find.text(gone, skipOffstage: false), findsNothing, reason: gone);
    }
    expect(find.text('page of a tab'), findsOneWidget);
    expect(find.byType(SessionHost), findsOneWidget);
    await teardownTree(tester);
  });
}
