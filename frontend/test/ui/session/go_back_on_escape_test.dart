import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/session/go_back_on_escape.dart';

void main() {
  _pageTests();
  _dismissTests();
  _fieldTests();
}

void _pageTests() {
  testWidgets('Escape goes back once, and no other key does', (tester) async {
    final stage = await _Stage.show(
      tester,
      const Focus(autofocus: true, child: Text('page')),
    );

    await tester.sendKeyEvent(LogicalKeyboardKey.backspace);
    expect(stage.backs, 0);
    await stage.pressEscape();
    expect(stage.backs, 1);
  });
}

void _dismissTests() {
  testWidgets('Escape goes to an enabled dismiss action near the focus, not '
      'back', (tester) async {
    var dismissed = 0;
    final stage = await _Stage.show(
      tester,
      Actions(
        actions: {
          DismissIntent: CallbackAction<DismissIntent>(
            onInvoke: (_) => dismissed++,
          ),
        },
        child: const Focus(autofocus: true, child: Text('overlay owner')),
      ),
    );

    await stage.pressEscape();
    expect(dismissed, 1);
    expect(stage.backs, 0);
    expect(find.text('overlay owner'), findsOneWidget);
  });

  testWidgets('Escape closes an open menu, and goes back after that', (
    tester,
  ) async {
    final stage = await _Stage.show(
      tester,
      PopupMenuButton<void>(
        itemBuilder: (_) => [const PopupMenuItem(child: Text('Sort'))],
        child: const Text('Menu'),
      ),
    );
    await tester.tap(find.text('Menu'));
    await tester.pumpAndSettle();
    expect(find.text('Sort'), findsOneWidget);

    await stage.pressEscape();
    expect(find.text('Sort'), findsNothing);
    expect(stage.backs, 0);

    await stage.pressEscape();
    expect(stage.backs, 1);
  });
}

void _fieldTests() {
  testWidgets('Escape in a field inside a dialog closes the dialog at once, '
      'and goes back after that', (tester) async {
    final stage = await _Stage.show(tester, const Text('page'));
    unawaited(
      showDialog<void>(
        context: tester.element(find.text('page')),
        useRootNavigator: false,
        builder: (_) => const AlertDialog(content: TextField(autofocus: true)),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsOneWidget);
    expect(stage.isTyping, isTrue);

    await stage.pressEscape();
    expect(find.byType(AlertDialog), findsNothing);
    expect(find.text('page'), findsOneWidget);
    expect(stage.backs, 0);

    await stage.pressEscape();
    expect(stage.backs, 1);
  });

  testWidgets('Escape closes a list of suggestions, then leaves its field, '
      'and goes back after that', (tester) async {
    final stage = await _Stage.show(
      tester,
      Autocomplete<String>(
        optionsBuilder: (typed) =>
            ['alpha', 'albatross'].where((o) => o.startsWith(typed.text)),
      ),
    );
    await tester.enterText(find.byType(TextField), 'al');
    await tester.pumpAndSettle();
    expect(find.text('albatross'), findsOneWidget);

    await stage.pressEscape();
    expect(find.text('albatross'), findsNothing);
    expect(stage.isTyping, isTrue);
    expect(find.byType(Autocomplete<String>), findsOneWidget);
    expect(stage.backs, 0);

    await stage.pressEscape();
    expect(stage.isTyping, isFalse);
    expect(stage.backs, 0);

    await stage.pressEscape();
    expect(stage.backs, 1);
  });

  testWidgets('Escape leaves a focused text field, and goes back after that', (
    tester,
  ) async {
    final stage = await _Stage.show(tester, const TextField(autofocus: true));
    expect(stage.isTyping, isTrue);

    await stage.pressEscape();
    expect(stage.isTyping, isFalse);
    expect(stage.backs, 0);

    await stage.pressEscape();
    expect(stage.backs, 1);
  });
}

/// A page on a navigator whose keys come to [goBackOnEscape].
class _Stage {
  _Stage(this._tester);

  final WidgetTester _tester;

  /// How often it went back.
  int backs = 0;

  static Future<_Stage> show(WidgetTester tester, Widget page) async {
    final stage = _Stage(tester);
    await tester.pumpWidget(
      MaterialApp(
        home: Focus(
          canRequestFocus: false,
          skipTraversal: true,
          onKeyEvent: (_, event) =>
              goBackOnEscape(event, goBack: () => stage.backs++),
          child: Navigator(
            onGenerateRoute: (_) => MaterialPageRoute<void>(
              builder: (_) => Scaffold(body: Center(child: page)),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return stage;
  }

  Future<void> pressEscape() async {
    await _tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await _tester.pumpAndSettle();
  }

  /// Whether a text field has the keyboard focus.
  bool get isTyping =>
      FocusManager.instance.primaryFocus?.context
          ?.findAncestorWidgetOfExactType<EditableText>() !=
      null;
}
