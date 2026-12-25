import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/app/navigation.dart';
import 'package:frontend/ui/design/edit_menu.dart';
import 'package:frontend/ui/design/menu_paper.dart';
import 'package:frontend/ui/design/panel_route.dart';
import 'package:frontend/ui/design/text_field.dart';
import 'package:frontend/ui/shell/destination_answer.dart';
import 'package:frontend/ui/shell/destination_switch.dart';

import '../../helpers/album_destination.dart';
import '../../helpers/pressables.dart';
import '../../helpers/pump_app.dart';
import '../../helpers/text_fields.dart' hide phoneWindow;
import '../design/choosing.dart' show targetNamed;
import 'app_frame_stage.dart' show setWindow;
import 'signed_in_stage.dart';

late SignedInStage _stage;

/// The list and the edit menu of a text field, where the frame or a panel has
/// taken the room for the keyboard and the safe areas already.
void main() {
  _stage = SignedInStage();
  _listAboveTests();
  _listBelowTests();
  _editMenuTests();
}

const _safeArea = EdgeInsets.only(top: 47, bottom: 34);
const _keyboard = 336.0;

/// The upper edge of the keyboard in a window 844 pixels high.
const _keyboardTop = 508.0;

final _artist = named('artist');

/// Where a field can stand: on a page of the frame, or in a panel over it.
enum _Around { page, panel }

List<String> _names(int count) => [for (var i = 1; i <= count; i++) 'Mira $i'];

/// Shows a field with [names] as its suggestions at the [place] of all the room
/// that it has [around] it, 18 pixels from the edge and [top] from the upper.
Future<void> _showField(
  WidgetTester tester,
  _Around around, {
  required Alignment place,
  double top = 18,
  List<String> names = const [],
  String text = '',
}) async {
  final field = Align(
    alignment: place,
    child: Padding(
      padding: const EdgeInsets.all(18).copyWith(top: top),
      child: KeptField(
        key: const ValueKey('artist'),
        text: text,
        field: (text, onChanged) => TextField(
          hint: 'Artist',
          text: text,
          onChanged: onChanged,
          suggestions: names,
        ),
      ),
    ),
  );
  const under = SizedBox.expand(key: ValueKey('page'));
  await _stage.show(
    tester,
    safeArea: _safeArea,
    overrides: [
      destinationSwitchProvider.overrideWithValue(
        (_) => OpensPage(around == _Around.page ? field : under),
      ),
    ],
  );
  navigationOf(tester).open(albumDestination(1), tab: ShellTab.library);
  await tester.pumpAndSettle();
  if (around == _Around.panel) {
    unawaited(
      showPanel<void>(tester.element(named('page')), builder: (_) => field),
    );
    await tester.pumpAndSettle();
  }
}

Future<void> _raiseKeyboard(WidgetTester tester) async {
  setWindow(tester, phoneWindow, safeArea: _safeArea, keyboard: _keyboard);
  await tester.pumpAndSettle();
}

Future<void> _type(WidgetTester tester) async {
  await tester.showKeyboard(_artist);
  await tester.pump();
  await typeIn(tester, _artist, 'mir');
  await tester.pumpAndSettle();
}

/// The paper of the open list.
Rect _list(WidgetTester tester) => tester.getRect(find.byType(MenuPaper));

// Each test takes the app away before it expects anything: the database does
// not close while an app that failed still listens to it.

void _listAboveTests() {
  testWidgets('the list of a field just above the keyboard stands above the '
      'field and below the status bar, on a page and in a panel, also when it '
      'was open before the keyboard', (tester) async {
    for (final (around, count, isOpenBefore) in [
      for (final around in _Around.values)
        for (final count in [4, 30])
          for (final isOpenBefore in [false, true])
            (around, count, isOpenBefore),
    ]) {
      await _showField(
        tester,
        around,
        place: Alignment.bottomCenter,
        names: _names(count),
      );
      if (isOpenBefore) await _type(tester);
      await _raiseKeyboard(tester);
      if (!isOpenBefore) await _type(tester);
      final (frame, list) = (tester.getRect(_artist), _list(tester));
      final canPress = targetNamed(
        'Mira 1',
      ).hitTestable().evaluate().isNotEmpty;
      await teardownTree(tester);

      final reason = '${around.name}, $count names, open: $isOpenBefore';
      expect(frame.bottom, closeTo(_keyboardTop - 18, 0.1), reason: reason);
      expect(list.bottom, lessThan(frame.top), reason: reason);
      expect(list.top, greaterThanOrEqualTo(_safeArea.top), reason: reason);
      expect(canPress, isTrue, reason: reason);
    }
  });
}

void _listBelowTests() {
  testWidgets('a long list below a field ends above the home indicator, and '
      'above the keyboard once that comes up, on a page and in a panel', (
    tester,
  ) async {
    for (final around in _Around.values) {
      await _showField(
        tester,
        around,
        place: Alignment.topCenter,
        names: _names(30),
      );
      await _type(tester);
      final frame = tester.getRect(_artist);
      final before = _list(tester);
      await _raiseKeyboard(tester);
      final after = _list(tester);
      await teardownTree(tester);

      for (final (list, end) in [
        (before, phoneWindow.height - _safeArea.bottom),
        (after, _keyboardTop),
      ]) {
        final reason = '${around.name}, room to $end';
        expect(list.top, greaterThan(frame.bottom), reason: reason);
        expect(list.bottom, lessThanOrEqualTo(end), reason: reason);
      }
    }
  });
}

void _editMenuTests() {
  testWidgets('an open edit menu goes above the pointer when the keyboard '
      'takes the room below', (tester) async {
    await _showField(
      tester,
      _Around.page,
      place: Alignment.topCenter,
      // Low, but clear of the keyboard, so that the field stays where it is.
      top: 440,
      text: 'Mirage',
    );
    final pointer = letterIn(tester, _artist, 2).center;
    await tester.tapAt(
      pointer,
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryMouseButton,
    );
    await tester.pumpAndSettle();
    final menu = find.byType(EditMenu);
    final before = tester.getRect(menu);
    await _raiseKeyboard(tester);
    final after = tester.getRect(menu);
    await teardownTree(tester);

    expect(before.top, greaterThan(pointer.dy));
    expect(before.bottom, greaterThan(_keyboardTop));
    expect(after.bottom, lessThan(pointer.dy));
  });
}
