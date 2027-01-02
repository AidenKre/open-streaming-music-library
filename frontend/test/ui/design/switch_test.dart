import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/switch.dart';
import 'package:frontend/ui/design/tokens.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/pressables.dart';
import '../../helpers/tints.dart';
import '../../helpers/typed_parts.dart';

const _reason = 'The server decides this. Ask the person who runs it.';

final _switch = find.byKey(const ValueKey('Rediscover'));

/// A switch named Rediscover that adds what it reports to [reports].
Switch _rediscover({
  required bool isOn,
  List<bool>? reports,
  bool enabled = true,
  String? lockedBecause,
}) => Switch(
  key: const ValueKey('Rediscover'),
  label: 'Rediscover',
  isOn: isOn,
  onChanged: (isOn) => reports?.add(isOn),
  enabled: enabled,
  lockedBecause: lockedBecause,
);

void main() {
  setUpAll(loadAppFonts);

  _stateTests();
  _changeTests();
  _unchangeableTests();
  _inkTests();
  _heldTests();
  _sizeTests();
}

void _stateTests() {
  for (final (:isOn, :characters) in [
    (isOn: true, characters: '[√]On'),
    (isOn: false, characters: '[]Off'),
  ]) {
    testWidgets('a switch that is ${isOn ? 'on' : 'off'} is drawn and spoken '
        'as such', (tester) async {
      await showPressables(tester, [_rediscover(isOn: isOn)]);

      final typed = typedIn(tester, _switch);
      expect(typed.split('').toSet(), characters.split('').toSet());
      expect(spokenLabels(tester), ['Rediscover']);
      expect(
        spokenNode('Rediscover'),
        isSemantics(
          hasToggledState: true,
          isToggled: isOn,
          hasEnabledState: true,
          isEnabled: true,
          hasTapAction: true,
        ),
      );
    });
  }
}

void _changeTests() {
  testWidgets('a switch reports the other state by finger, key and screen '
      'reader, and stays as it is until it is told', (tester) async {
    final reports = <bool>[];
    await showPressables(tester, [_rediscover(isOn: false, reports: reports)]);

    await tester.tap(_switch);
    await pressKey(tester, LogicalKeyboardKey.tab);
    await pressKey(tester, LogicalKeyboardKey.space);
    await pressKey(tester, LogicalKeyboardKey.enter);
    tester.semantics.tap(find.semantics.byLabel('Rediscover'));
    await tester.pump();
    expect(reports, [true, true, true, true]);
    expect(spokenNode('Rediscover'), isSemantics(isToggled: false));
    expect(typedIn(tester, _switch), contains('Off'));

    reports.clear();
    await showPressables(tester, [_rediscover(isOn: true, reports: reports)]);
    expect(spokenNode('Rediscover'), isSemantics(isToggled: true));
    await pressKey(tester, LogicalKeyboardKey.space);
    expect(reports, [false]);
  });
}

void _unchangeableTests() {
  for (final (:name, :enabled, :lockedBecause) in [
    (name: 'disabled', enabled: false, lockedBecause: null),
    (name: 'locked', enabled: true, lockedBecause: _reason),
  ]) {
    testWidgets('a $name switch takes no press and no focus, and a screen '
        'reader hears that it cannot be changed', (tester) async {
      final reports = <bool>[];
      final pressable = Pressables();
      await showPressables(tester, [
        SizedBox(
          width: 300,
          child: _rediscover(
            isOn: true,
            reports: reports,
            enabled: enabled,
            lockedBecause: lockedBecause,
          ),
        ),
        pressable('next'),
      ]);

      await tester.tapAt(tester.getTopLeft(_switch) + const Offset(20, 24));
      await pressKey(tester, LogicalKeyboardKey.tab);
      await pressKey(tester, LogicalKeyboardKey.space);
      expect(reports, isEmpty);
      expect(pressable.reports, ['next: tap']);

      expect(
        spokenNode('Rediscover'),
        isSemantics(
          hasToggledState: true,
          isToggled: true,
          hasEnabledState: true,
          isEnabled: false,
          hasTapAction: false,
        ),
      );
      expect(spokenLabels(tester), ['Rediscover', ?lockedBecause, '']);
    });
  }

  testWidgets('a screen reader stops at the reason of a locked switch on its '
      'own, also beside another text', (tester) async {
    await showPressables(tester, [
      Semantics(
        container: true,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text('Downloads'),
            _rediscover(isOn: true, lockedBecause: _reason),
          ],
        ),
      ),
    ]);

    expect(spokenNode(_reason).label, _reason);
    expect(spokenLabels(tester), contains(_reason));
  });

  testWidgets('the reason of a locked switch stands below it, whole and on as '
      'many lines as it needs', (tester) async {
    setTextScale(tester, 1.3);
    await showPressables(tester, [
      SizedBox(
        width: 240,
        child: _rediscover(isOn: false, lockedBecause: _reason),
      ),
    ]);

    final reason = tester.getRect(find.text(_reason));
    final box = tester.getRect(_switch);
    expect(reason.top, greaterThanOrEqualTo(box.top + 48));
    expect(reason.height, greaterThan(40));
    expect(reason.expandToInclude(box), box);
    expect(tester.takeException(), isNull);
  });
}

void _inkTests() {
  testWidgets('a switch has other inks on and off, and again when it cannot be '
      'changed', (tester) async {
    for (final (isOn, enabled, lockedBecause, box, word) in [
      (true, true, null, OsmlColor.firstInk, OsmlColor.text),
      (false, true, null, OsmlColor.borderStrong, OsmlColor.textMuted),
      (true, false, null, OsmlColor.border, OsmlColor.textMuted),
      (false, false, null, OsmlColor.border, OsmlColor.textDisabled),
      (false, true, _reason, OsmlColor.border, OsmlColor.textDisabled),
    ]) {
      await showPressables(tester, [
        _rediscover(isOn: isOn, enabled: enabled, lockedBecause: lockedBecause),
      ]);

      // The box and the word stand in the first row, above the reason.
      final inks = textStylesIn(
        tester,
        find.descendant(of: _switch, matching: find.byType(Row)).first,
      ).map((style) => style.color).toList();
      final reason = 'on: $isOn, enabled: $enabled, locked: $lockedBecause';
      expect(inks.first, OsmlTokens.dark.color(box), reason: reason);
      expect(inks.last, OsmlTokens.dark.color(word), reason: reason);
    }
  });
}

void _heldTests() {
  testWidgets('a switch is tinted while it is held, and one that cannot be '
      'changed is not', (tester) async {
    for (final enabled in [true, false]) {
      await showPressables(tester, [
        _rediscover(isOn: false, enabled: enabled),
      ]);
      expect(tintsIn(tester, _switch), isEmpty);

      final finger = await tester.startGesture(tester.getCenter(_switch));
      await tester.pump(kPressTimeout);
      expect(tintsIn(tester, _switch), hasLength(enabled ? 1 : 0));

      await finger.cancel();
      await tester.pump();
      expect(tintsIn(tester, _switch), isEmpty);
    }
  });
}

void _sizeTests() {
  testWidgets('a switch is as large off as on, so its box stays where it is', (
    tester,
  ) async {
    for (final scale in [1.0, 1.3]) {
      setTextScale(tester, scale);
      await showPressables(tester, [_rediscover(isOn: true)]);
      final on = tester.getRect(_switch);
      await showPressables(tester, [_rediscover(isOn: false)]);

      expect(tester.getRect(_switch), on, reason: 'at $scale');
    }
  });

  testWidgets('a switch and its reason are typed larger with the text, up to '
      '130%', (tester) async {
    final sizes = <double, List<Size>>{};
    for (final scale in [1.0, 1.3, 2.0]) {
      setTextScale(tester, scale);
      await showPressables(tester, [
        _rediscover(isOn: true, lockedBecause: 'Set by the server.'),
      ]);
      sizes[scale] = textSizesIn(tester, _switch);
    }

    for (final (index, size) in sizes[1.0]!.indexed) {
      expect(sizes[1.3]![index].width, greaterThan(size.width));
    }
    expect(sizes[2.0], sizes[1.3]);
  });
}
