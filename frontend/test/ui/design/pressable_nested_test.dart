import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/pressable.dart';
import 'package:frontend/ui/design/tokens.dart';

import '../../helpers/pump_app.dart';

final _part = UniqueKey();

/// Shows a pressable row around [inside], its states and taps written to
/// [states] and [reports].
Future<void> _showRow(
  WidgetTester tester, {
  required Widget inside,
  required List<String> reports,
  Set<WidgetState>? states,
}) => pumpApp(
  tester,
  OsmlTheme(
    tokens: OsmlTokens.dark,
    child: Center(
      child: Pressable(
        onTap: () => reports.add('row'),
        builder: (_, drawn) {
          states
            ?..clear()
            ..addAll(drawn);
          return SizedBox(
            width: 300,
            height: 100,
            child: Center(child: inside),
          );
        },
      ),
    ),
  ),
);

void main() {
  _pressTests();
  _keyboardTests();
}

void _pressTests() {
  testWidgets('a press on a button in a row is never one on the row, also '
      'when the button is disabled during it', (tester) async {
    final reports = <String>[];
    final row = <WidgetState>{};
    Future<void> show({required bool enabled}) => _showRow(
      tester,
      reports: reports,
      states: row,
      inside: Pressable(
        key: _part,
        enabled: enabled,
        onTap: () => reports.add('button'),
        builder: (_, _) => const SizedBox.square(dimension: 20),
      ),
    );
    await show(enabled: true);

    final finger = await tester.startGesture(
      tester.getCenter(find.byKey(_part)),
    );
    await tester.pump(kPressTimeout);
    expect(row, isEmpty);

    await show(enabled: false);
    await finger.up();
    await tester.pump();
    expect(reports, isEmpty);
  });
}

void _keyboardTests() {
  testWidgets('Enter and Space in another part of a row do not tap the '
      'row', (tester) async {
    final reports = <String>[];
    await _showRow(
      tester,
      reports: reports,
      inside: Focus(
        key: _part,
        autofocus: true,
        child: const SizedBox.square(dimension: 20),
      ),
    );
    await tester.pump();

    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    expect(reports, isEmpty);

    Focus.of(tester.element(find.byKey(_part))).requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    expect(reports, ['row']);
  });
}
