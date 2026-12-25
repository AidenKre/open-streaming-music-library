import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/app/toast_message.dart';
import 'package:frontend/ui/design/menu.dart';
import 'package:frontend/ui/design/panel_route.dart';
import 'package:frontend/ui/design/toast.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/pressables.dart';
import '../design/buttons.dart' show buttonNamed;
import '../design/panel_stage.dart' show compactBar, compactWindow, goBack;
import '../design/toast_stage.dart' show letPass;
import 'app_frame_stage.dart' show setWindow;
import 'app_root_stage.dart';

/// A toast and the menu that is open at the same time.
void main() {
  setUpAll(loadAppFonts);

  _sheetTests();
  _anchoredTests();
}

final _toast = find.byType(Toast);

/// A menu of [count] rows, each 44 pixels high.
Widget _rows(int count, {double width = double.infinity}) {
  final parts = Pressables();
  return SizedBox(
    width: width,
    child: Column(
      mainAxisSize: .min,
      children: [
        for (var row = 1; row <= count; row++)
          parts('row $row', hasMenu: false, drawing: Size(width, 44)),
      ],
    ),
  );
}

void _expectRowsFree(WidgetTester tester, int count) {
  for (var row = 1; row <= count; row++) {
    final place = tester.getRect(named('row $row'));
    for (final at in [place.centerLeft, place.center, place.centerRight]) {
      final point = Offset(at.dx.clamp(place.left + 1, place.right - 1), at.dy);
      final hit = tester.hitTestOnBinding(point);
      expect(
        hit.path.map((entry) => entry.target),
        contains(tester.renderObject(named('drawing of row $row'))),
        reason: 'row $row at $point',
      );
    }
  }
}

void _tell(RootStage stage) => stage.effects.showToast(
  ToastMessage(
    'Song plays next.',
    action: ToastAction(.undo, onPressed: () => stage.heard.add('undone')),
  ),
);

void _sheetTests() {
  testWidgets('a menu at the bottom has every row free of a toast, whichever '
      'came first, and Undo works meanwhile', (tester) async {
    const safeArea = EdgeInsets.only(top: 24);
    final stage = RootStage(tester)..frame = 'north';
    await stage.show();
    setWindow(tester, compactWindow, safeArea: safeArea);
    stage.bottomHeight = compactBar.bar;
    await stage.settle();
    Future<void> openMenu() async {
      unawaited(
        showPanel<void>(
          tester.element(named('page')),
          place: .bottom,
          builder: (_) => _rows(14),
        ),
      );
      await stage.settle();
    }

    _tell(stage);
    await stage.settle();
    final before = tester.getRect(_toast);
    await openMenu();
    _expectRowsFree(tester, 14);
    expect(tester.getRect(_toast).top, closeTo(24 + 10, 0.1));

    await goBack(tester);
    expect(tester.getRect(_toast), before);

    await openMenu();
    _tell(stage);
    await stage.settle();
    _expectRowsFree(tester, 14);
    await tester.tap(buttonNamed('Undo'));
    await stage.settle();
    expect(stage.heard, contains('undone'));
    expect(stage.toast, isNull);
    _expectRowsFree(tester, 14);
  });
}

void _anchoredTests() {
  testWidgets('a menu beside the pointer has every row free of a toast, which '
      'has its whole time once the menu is closed', (tester) async {
    final stage = RootStage(tester)..frame = 'north';
    await stage.show();
    setWindow(tester, const Size(1280, 800));
    stage.bottomHeight = 62;
    _tell(stage);
    await stage.settle();
    final before = tester.getRect(_toast);
    unawaited(
      showMenu(
        tester.element(named('page')),
        anchor: const Offset(900, 520) & Size.zero,
        builder: (_) => _rows(5, width: 330),
      ),
    );
    await stage.settle();
    expect(tester.getRect(named('row 3')).overlaps(before), isTrue);
    _expectRowsFree(tester, 5);

    stage.effects.showToast(const ToastMessage('Download is done.'));
    await stage.settle();
    _expectRowsFree(tester, 5);
    await letPass(tester, 5000);

    await goBack(tester);
    expect(stage.toast, 'Download is done.');
    expect(tester.getRect(_toast).bottom, closeTo(before.bottom, 0.1));
    await letPass(tester, 3500);
    expect(stage.toast, 'Download is done.');
    await letPass(tester, 600);
    expect(stage.toast, isNull);
  });
}
