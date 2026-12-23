import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/pressable.dart';
import 'package:frontend/ui/design/tokens.dart';

import 'pump_app.dart';

/// Pressables by name, all that they reported, in order, and the states each
/// was last drawn in.
class Pressables {
  final reports = <String>[];
  final states = <String, Set<WidgetState>>{};

  /// One without a menu has only the callback for a tap.
  Widget call(
    String name, {
    bool enabled = true,
    bool hasMenu = true,
    Size drawing = const Size.square(20),
    Widget? inside,
  }) => Pressable(
    key: ValueKey(name),
    enabled: enabled,
    onTap: () => reports.add('$name: tap'),
    onLongPress: hasMenu ? () => reports.add('$name: long press') : null,
    onRightClick: hasMenu ? () => reports.add('$name: right-click') : null,
    builder: (_, states) {
      this.states[name] = {...states};
      return SizedBox.fromSize(
        key: ValueKey('drawing of $name'),
        size: drawing,
        child: inside == null ? null : Center(child: inside),
      );
    },
  );
}

Finder named(String name) => find.byKey(ValueKey(name));

Rect targetOf(WidgetTester tester, String name) => tester.getRect(named(name));

final _screen = GlobalKey();

/// Shows [children] in a line in the middle of the screen, or puts them in
/// the place of the ones shown before.
Future<void> showPressables(
  WidgetTester tester,
  List<Widget> children, {
  OsmlTokens tokens = OsmlTokens.dark,
}) async {
  await pumpApp(
    tester,
    RepaintBoundary(
      key: _screen,
      child: OsmlTheme(
        tokens: tokens,
        child: Center(
          child: Row(mainAxisSize: MainAxisSize.min, children: children),
        ),
      ),
    ),
  );
  await tester.pump();
}

/// A focus node that goes with the test.
FocusNode testFocusNode() {
  final node = FocusNode();
  addTearDown(node.dispose);
  return node;
}

Future<void> pressKey(WidgetTester tester, LogicalKeyboardKey key) async {
  await tester.sendKeyEvent(key);
  await tester.pump();
}

Future<void> pressShiftF10(WidgetTester tester) async {
  await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
  await tester.sendKeyEvent(LogicalKeyboardKey.f10);
  await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
  await tester.pump();
}

Future<void> rightClick(WidgetTester tester, String name) async {
  final mouse = await tester.startGesture(
    targetOf(tester, name).center,
    buttons: kSecondaryButton,
    kind: PointerDeviceKind.mouse,
  );
  await mouse.up();
  await mouse.removePointer();
  await tester.pump();
}

/// The smallest rectangle around every pixel of the screen in [color], null
/// when there is none.
Future<Rect?> boundsOf(WidgetTester tester, Color color) {
  final wanted = _pixelOf(color);
  return _boundsWhere(tester, (pixel) => pixel == wanted);
}

/// The smallest rectangle around all that is painted on the screen, null when
/// nothing is.
Future<Rect?> paintedBounds(WidgetTester tester) =>
    _boundsWhere(tester, (pixel) => pixel != 0);

Future<Rect?> _boundsWhere(
  WidgetTester tester,
  bool Function(int pixel) isWanted,
) async {
  final screen =
      _screen.currentContext!.findRenderObject()! as RenderRepaintBoundary;
  final (pixels, width) = (await tester.runAsync(() async {
    final image = await screen.toImage();
    final data = await image.toByteData();
    final result = (data!.buffer.asUint32List(), image.width);
    image.dispose();
    return result;
  }))!;

  Rect? bounds;
  for (final (index, pixel) in pixels.indexed) {
    if (!isWanted(pixel)) continue;
    final at = Offset((index % width).toDouble(), (index ~/ width).toDouble());
    final square = at & const Size.square(1);
    bounds = bounds?.expandToInclude(square) ?? square;
  }
  return bounds;
}

/// [color] as [ui.ImageByteFormat.rawRgba] has it, read as one number.
int _pixelOf(Color color) {
  final argb = color.toARGB32();
  final bytes = Uint8List.fromList([
    argb >> 16 & 0xFF,
    argb >> 8 & 0xFF,
    argb & 0xFF,
    argb >> 24 & 0xFF,
  ]);
  return bytes.buffer.asUint32List().single;
}
