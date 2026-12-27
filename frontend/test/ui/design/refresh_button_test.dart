import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/box.dart';
import 'package:frontend/ui/design/refresh_button.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/pressables.dart';
import '../../helpers/typed_parts.dart';
import 'print_piece.dart';

final _button = find.byType(RefreshButton);

/// A page's refresh whose runs end when the test says so.
class _Refresh {
  final runs = <Completer<void>>[];

  Future<void> call() {
    runs.add(Completer());
    return runs.last.future;
  }
}

void main() {
  setUpAll(loadAppFonts);

  _pressTests();
  _failureTests();
  _spokenTests();
  _lookTests();
}

void _pressTests() {
  testWidgets('each press refreshes once, by finger, key and screen reader, '
      'and none counts until that has ended', (tester) async {
    final refresh = _Refresh();
    await showPressables(tester, [RefreshButton(onRefresh: refresh.call)]);
    final presses = [
      () => tester.tap(_button),
      () async {
        await pressKey(tester, LogicalKeyboardKey.tab);
        await pressKey(tester, LogicalKeyboardKey.enter);
      },
      () async => tester.semantics.tap(find.semantics.byLabel('Refresh')),
    ];

    for (final (index, press) in presses.indexed) {
      await press();
      await tester.pump();
      expect(refresh.runs, hasLength(index + 1));

      await tester.tap(_button);
      await pressKey(tester, LogicalKeyboardKey.enter);
      expect(refresh.runs, hasLength(index + 1), reason: 'busy');

      refresh.runs.last.complete();
      // Heard first, then drawn: a pump without a time does not do both.
      await tester.pump(Duration.zero);
    }
  });

  testWidgets('two presses before the next frame refresh once', (tester) async {
    final refresh = _Refresh();
    await showPressables(tester, [RefreshButton(onRefresh: refresh.call)]);

    await tester.tap(_button);
    await tester.tap(_button);
    expect(refresh.runs, hasLength(1));
  });

  testWidgets('one that is off refreshes nothing', (tester) async {
    final refresh = _Refresh();
    await showPressables(tester, [
      RefreshButton(enabled: false, onRefresh: refresh.call),
    ]);

    await tester.tap(_button);
    await pressKey(tester, LogicalKeyboardKey.tab);
    await pressKey(tester, LogicalKeyboardKey.enter);
    expect(refresh.runs, isEmpty);
  });

  testWidgets('a refresh may end after its button is gone', (tester) async {
    final refresh = _Refresh();
    await showPressables(tester, [RefreshButton(onRefresh: refresh.call)]);
    await tester.tap(_button);
    await showPressables(tester, const []);

    refresh.runs.single.complete();
    await tester.pump();
    expect(tester.takeException(), isNull);
  });
}

void _failureTests() {
  for (final (time, fail) in <(String, Future<void> Function())>[
    ('at once', () => throw StateError('offline')),
    ('later', () => Future.error(StateError('offline'))),
  ]) {
    testWidgets('a refresh that fails $time is reported, and the next press '
        'refreshes again', (tester) async {
      var calls = 0;
      await showPressables(tester, [
        RefreshButton(
          onRefresh: () {
            calls++;
            return calls == 1 ? fail() : Future.value();
          },
        ),
      ]);

      await tester.tap(_button);
      await tester.pump();
      expect(tester.takeException(), isStateError);

      await tester.tap(_button);
      await tester.pump();
      expect(calls, 2);
      expect(tester.takeException(), isNull);
    });
  }
}

void _spokenTests() {
  testWidgets('a screen reader finds a button Refresh, which is off while it '
      'is busy', (tester) async {
    final refresh = _Refresh();
    await showPressables(tester, [RefreshButton(onRefresh: refresh.call)]);
    void expectSpoken({required bool isOn}) {
      expect(spokenLabels(tester), ['Refresh']);
      expect(
        spokenNode('Refresh'),
        isSemantics(
          isButton: true,
          hasEnabledState: true,
          isEnabled: isOn,
          hasTapAction: isOn,
        ),
      );
    }

    expectSpoken(isOn: true);
    await tester.tap(_button);
    await tester.pump();
    expectSpoken(isOn: false);

    refresh.runs.single.complete();
    await tester.pump();
    expectSpoken(isOn: true);
  });
}

void _lookTests() {
  testWidgets('it is a square of 44 pixels with its sign, and with the mark of '
      'what goes on while it is busy', (tester) async {
    final refresh = _Refresh();
    for (final textScale in [1.0, 1.3]) {
      await tester.pumpWidget(const SizedBox());
      await pumpPiece(
        tester,
        RefreshButton(onRefresh: refresh.call),
        textScale: textScale,
      );
      final size = tester.getSize(_button);
      expect(typedIn(tester, _button), '<~>');
      final frame = find.descendant(of: _button, matching: find.byType(Box));
      expect(tester.getSize(frame), const Size(44, 44), reason: '$textScale');

      await tester.tap(_button);
      await tester.pump();
      expect(typedIn(tester, _button), '~');
      expect(tester.getSize(_button), size);
    }
  });
}
