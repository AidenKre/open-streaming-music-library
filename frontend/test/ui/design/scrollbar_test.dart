import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/scrollbar.dart';
import 'package:frontend/ui/design/tokens.dart';

import '../../helpers/mouse.dart';
import '../../helpers/osml_themes.dart';
import 'print_piece.dart';

const _onThumb = Offset(393, 40);
const _onTrack = Offset(393, 180);
const _onList = Offset(100, 100);

/// Inside the bar, but left of the thumb as it is drawn.
const _besideThumb = Offset(388, 40);

/// Outside the bar, by less than the width of a finger.
const _besideBar = Offset(377, 40);

/// The bar of a list at its top: 200 of its 500 pixels are in sight. The rough
/// cut of the track leaves its last row of pixels in a paler colour.
const _thumbAtTop = Rect.fromLTRB(391, 0, 396, 80);
const _trackUnderIt = Rect.fromLTRB(392, 80, 395, 199);

/// A list 400 wide of rows of 50, under a scrollbar. Shown a second time
/// it is the same list with other rows.
class _List {
  final controller = ScrollController();

  Future<void> show(
    WidgetTester tester, {
    double height = 200,
    int rows = 10,
    Widget firstRow = const SizedBox(),
    bool shownAtFirst = true,
    OsmlTokens tokens = OsmlTokens.dark,
  }) async {
    await pumpPiece(
      tester,
      tokens: tokens,
      SizedBox(
        width: 400,
        height: height,
        child: OsmlScrollbar(
          controller: controller,
          shownAtFirst: shownAtFirst,
          child: ListView(
            controller: controller,
            padding: EdgeInsets.zero,
            itemExtent: 50,
            children: [
              firstRow,
              for (var row = 1; row < rows; row++) const SizedBox(),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }
}

_List _newList() {
  final list = _List();
  addTearDown(list.controller.dispose);
  return list;
}

Offset _at(WidgetTester tester, Offset place) =>
    tester.getTopLeft(find.byType(OsmlScrollbar)) + place;

InkTest _exactly(Color color) {
  final wanted = color.toARGB32() & 0xFFFFFF;
  return (red, green, blue) => (red << 16 | green << 8 | blue) == wanted;
}

/// The colours a bar can have that are on the screen, each with the rectangle
/// around it.
Future<Map<OsmlColor, Rect>> _look(
  WidgetTester tester, {
  OsmlTokens tokens = OsmlTokens.dark,
}) async {
  final painting = await paintingOf(tester);
  final look = <OsmlColor, Rect>{};
  for (final color in const [
    OsmlColor.firstInk,
    OsmlColor.tap,
    OsmlColor.border,
    OsmlColor.borderStrong,
  ]) {
    final bounds = painting.boundsOf(_exactly(tokens.color(color)));
    if (bounds != null) look[color] = bounds;
  }
  return look;
}

Future<TestGesture> _mouseOver(WidgetTester tester, Offset place) async {
  final mouse = await mouseAt(tester, _at(tester, place));
  await tester.pumpAndSettle();
  return mouse;
}

Future<void> _click(WidgetTester tester, Offset place) async {
  final mouse = await _mouseOver(tester, place);
  await mouse.down(_at(tester, place));
  await mouse.up();
  await mouse.removePointer();
  await tester.pumpAndSettle();
}

void main() {
  _lookTests();
  _mouseTests();
  _pointerKindTests();
  _hiddenBarTests();
  _platformTests();
  _contentTests();
}

void _lookTests() {
  for (final MapEntry(key: theme, value: tokens) in osmlThemes.entries) {
    testWidgets('in the $theme theme the track is stronger under a mouse, and '
        'the thumb has the ink of a press while it is dragged', (tester) async {
      final list = _newList();
      await list.show(tester, tokens: tokens);
      Future<Map<OsmlColor, Rect>> look() => _look(tester, tokens: tokens);
      const resting = {
        OsmlColor.firstInk: _thumbAtTop,
        OsmlColor.border: _trackUnderIt,
      };
      const hovered = {
        OsmlColor.firstInk: _thumbAtTop,
        OsmlColor.borderStrong: _trackUnderIt,
      };
      expect(await look(), resting);

      final mouse = await _mouseOver(tester, _onTrack);
      expect(await look(), hovered);

      await mouse.moveTo(_at(tester, _besideBar));
      await tester.pumpAndSettle();
      expect(await look(), resting, reason: 'a press there is one on the list');

      await mouse.moveTo(_at(tester, _onThumb));
      await tester.pumpAndSettle();
      expect(await look(), hovered);

      await mouse.down(_at(tester, _onThumb));
      await mouse.moveBy(const Offset(-200, 40));
      await tester.pumpAndSettle();
      expect(await look(), {
        OsmlColor.tap: const Rect.fromLTRB(391, 40, 396, 120),
        OsmlColor.borderStrong: const Rect.fromLTRB(392, 0, 395, 199),
      });

      await mouse.up();
      await tester.pumpAndSettle();
      expect(await look(), {
        OsmlColor.firstInk: const Rect.fromLTRB(391, 40, 396, 120),
        OsmlColor.border: const Rect.fromLTRB(392, 0, 395, 199),
      });
      await mouse.removePointer();
    });
  }

  testWidgets('the edges of the thumb and of the track wander, as if cut by '
      'hand', (tester) async {
    await _newList().show(tester);
    final painting = await paintingOf(tester);
    for (final (color, edge) in const [
      (OsmlColor.firstInk, Rect.fromLTWH(391, 10, 1, 60)),
      (OsmlColor.border, Rect.fromLTWH(392, 90, 1, 100)),
    ]) {
      final ink = _exactly(OsmlTokens.dark.color(color));
      final filled = {
        for (var y = edge.top; y < edge.bottom; y++)
          painting.boundsOf(ink, within: Rect.fromLTWH(edge.left, y, 1, 1)) !=
              null,
      };
      expect(filled, {true, false}, reason: color.name);
    }
  });

  testWidgets('a mouse that leaves the list straight from the bar takes the '
      'hovered look with it', (tester) async {
    final list = _newList();
    await list.show(tester);
    final mouse = await _mouseOver(tester, _onTrack);
    expect(await _look(tester), {
      OsmlColor.firstInk: _thumbAtTop,
      OsmlColor.borderStrong: _trackUnderIt,
    });

    await mouse.moveTo(_at(tester, const Offset(430, 180)));
    await tester.pumpAndSettle();
    expect(await _look(tester), {
      OsmlColor.firstInk: _thumbAtTop,
      OsmlColor.border: _trackUnderIt,
    });
    await mouse.removePointer();
  });
}

void _mouseTests() {
  testWidgets('the thumb is dragged from anywhere in the width of the bar, '
      'and the list goes as far in its rows', (tester) async {
    final list = _newList();
    await list.show(tester);

    final mouse = await _mouseOver(tester, _besideThumb);
    await mouse.down(_at(tester, _besideThumb));
    await mouse.moveBy(const Offset(0, 40));
    await tester.pumpAndSettle();
    expect(list.controller.offset, closeTo(100, 0.1));

    await mouse.moveBy(const Offset(0, 400));
    await tester.pumpAndSettle();
    expect(list.controller.offset, closeTo(300, 0.1));

    await mouse.up();
    await mouse.removePointer();
  });

  testWidgets('a click on the track turns a page towards it', (tester) async {
    final list = _newList();
    await list.show(tester);

    await _click(tester, _onTrack);
    expect(list.controller.offset, closeTo(160, 0.1));

    await _click(tester, const Offset(388, 10));
    expect(list.controller.offset, closeTo(0, 0.1));
  });

  for (final (:name, :place) in const [
    (name: 'track', place: _onTrack),
    (name: 'thumb', place: _onThumb),
  ]) {
    testWidgets('a trackpad pan over the $name of the shown bar scrolls the '
        'list as one over the list does', (tester) async {
      final list = _newList();
      await list.show(tester);

      for (final start in [_onList, place]) {
        list.controller.jumpTo(0);
        await _pan(tester, start);
        expect(
          list.controller.offset,
          closeTo(100, 0.1),
          reason: 'from $start',
        );
      }
    });
  }

  testWidgets('a trackpad flick over the bar carries the list on as far as one '
      'over the list does', (tester) async {
    final list = _newList();
    await list.show(tester, rows: 100);

    final offsets = <double>[];
    for (final start in [_onList, _onTrack]) {
      list.controller.jumpTo(0);
      await _flick(tester, start);
      offsets.add(list.controller.offset);
    }
    final [overList, overBar] = offsets;
    expect(overList, greaterThan(150), reason: 'the fingers went 100');
    expect(overBar, closeTo(overList, 0.1));
  });
}

/// Two fingers on a trackpad go up by 100 pixels in a tenth of a second and
/// leave it at that speed, the pointer at [place].
Future<void> _flick(WidgetTester tester, Offset place) async {
  final fingers = await tester.createGesture(kind: PointerDeviceKind.trackpad);
  await fingers.panZoomStart(_at(tester, place));
  for (var step = 1; step <= 10; step++) {
    await fingers.panZoomUpdate(
      _at(tester, place),
      pan: Offset(0, -10.0 * step),
      timeStamp: Duration(milliseconds: 10 * step),
    );
  }
  await fingers.panZoomEnd(timeStamp: const Duration(milliseconds: 101));
  await tester.pumpAndSettle();
}

/// Two fingers on a trackpad go up by 100 pixels, the pointer at [place].
Future<void> _pan(WidgetTester tester, Offset place) async {
  final fingers = await tester.createGesture(kind: PointerDeviceKind.trackpad);
  await fingers.panZoomStart(_at(tester, place));
  for (var step = 1; step <= 5; step++) {
    await fingers.panZoomUpdate(
      _at(tester, place),
      pan: Offset(0, -20.0 * step),
    );
  }
  await fingers.panZoomEnd();
  await tester.pumpAndSettle();
}

void _pointerKindTests() {
  testWidgets('a mouse and a trackpad show the bar and a finger hides it, '
      'whichever was last', (tester) async {
    final list = _newList();
    await list.show(tester, shownAtFirst: false);
    final place = _at(tester, _onList);
    Future<void> finger() => tester.tapAt(place);
    Future<void> mouse() async {
      final mouse = await _mouseOver(tester, _onList);
      await mouse.moveBy(const Offset(5, 0));
      await mouse.removePointer();
    }

    Future<void> wheel() async {
      final wheel = TestPointer(90, PointerDeviceKind.mouse)..hover(place);
      await tester.sendEventToBinding(wheel.scroll(const Offset(0, 10)));
    }

    Future<void> trackpad() async {
      final fingers = await tester.createGesture(
        kind: PointerDeviceKind.trackpad,
      );
      await fingers.panZoomStart(place);
      await fingers.panZoomUpdate(place, pan: const Offset(0, -40));
      await fingers.panZoomEnd();
    }

    expect(await _look(tester), isEmpty);
    for (final (index, (use, :shown)) in [
      (finger, shown: false),
      (mouse, shown: true),
      (finger, shown: false),
      (finger, shown: false),
      (wheel, shown: true),
      (mouse, shown: true),
      (finger, shown: false),
      (trackpad, shown: true),
      (finger, shown: false),
    ].indexed) {
      await use();
      await tester.pumpAndSettle();
      expect(
        await _look(tester),
        shown ? isNotEmpty : isEmpty,
        reason: '$index',
      );
    }
  });

  for (final (:name, :start, :offset) in [
    (
      name: 'beside the bar',
      start: const Offset(377, 80),
      offset: lessThan(100),
    ),
    (
      name: 'on the thumb',
      start: const Offset(393, 80),
      offset: lessThanOrEqualTo(100),
    ),
  ]) {
    testWidgets('a finger $name hides it for as long as it scrolls and never '
        'drags the thumb, which a mouse then can', (tester) async {
      final list = _newList();
      await list.show(tester);
      list.controller.jumpTo(100);
      await tester.pumpAndSettle();
      expect(await _look(tester), isNotEmpty);

      final finger = await tester.startGesture(_at(tester, start));
      for (var step = 0; step < 3; step++) {
        await finger.moveBy(const Offset(0, 20));
        await tester.pumpAndSettle();
        expect(await _look(tester), isEmpty, reason: 'step $step');
      }
      await finger.up();
      await tester.pumpAndSettle();
      expect(await _look(tester), isEmpty);
      expect(list.controller.offset, offset);

      list.controller.jumpTo(0);
      final mouse = await _mouseOver(tester, _onThumb);
      await mouse.down(_at(tester, _onThumb));
      await mouse.moveBy(const Offset(0, 40));
      await tester.pumpAndSettle();
      expect(list.controller.offset, closeTo(100, 0.1));
      await mouse.up();
      await mouse.removePointer();
    });
  }
}

void _hiddenBarTests() {
  testWidgets('a hidden bar leaves a finger at the edge to the list', (
    tester,
  ) async {
    final list = _newList();
    await list.show(tester, shownAtFirst: false);

    for (final swipe in ['first', 'second']) {
      list.controller.jumpTo(0);
      await tester.pumpAndSettle();
      final finger = await tester.startGesture(_at(tester, _onTrack));
      for (var step = 0; step < 5; step++) {
        await finger.moveBy(const Offset(0, -20));
        await tester.pump();
      }
      await finger.up();
      await tester.pumpAndSettle();
      expect(list.controller.offset, greaterThan(50), reason: '$swipe swipe');
    }
  });
}

void _platformTests() {
  testWidgets(
    'on a phone and on a desktop alike the bar is there at first when its '
    'caller says so, and is the only one',
    (tester) async {
      for (final shownAtFirst in [true, false]) {
        final list = _newList();
        await list.show(tester, shownAtFirst: shownAtFirst);
        expect(
          await _look(tester),
          shownAtFirst ? isNotEmpty : isEmpty,
          reason: 'shownAtFirst: $shownAtFirst',
        );
        expect(
          find.bySubtype<RawScrollbar>().evaluate(),
          hasLength(lessThan(2)),
        );
        await tester.pumpWidget(const SizedBox());
      }
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.iOS,
      TargetPlatform.macOS,
    }),
  );
}

void _contentTests() {
  testWidgets('the bar comes and goes as the list grows out of sight and '
      'back', (tester) async {
    final list = _newList();
    await list.show(tester, rows: 4);
    expect(await _look(tester), isEmpty);

    await list.show(tester);
    expect(await _look(tester), {
      OsmlColor.firstInk: _thumbAtTop,
      OsmlColor.border: _trackUnderIt,
    });

    await list.show(tester, rows: 4);
    expect(await _look(tester), isEmpty);
  });

  testWidgets('a bar with no height paints without an error', (tester) async {
    await _newList().show(tester, height: 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a row inside the list that shrinks until it fits leaves the bar '
      'of the list as it is', (tester) async {
    final list = _newList();
    for (final covers in [8, 2]) {
      await list.show(
        tester,
        firstRow: ListView(
          scrollDirection: Axis.horizontal,
          itemExtent: 100,
          children: [
            for (var cover = 0; cover < covers; cover++) const SizedBox(),
          ],
        ),
      );
      expect(await _look(tester), {
        OsmlColor.firstInk: _thumbAtTop,
        OsmlColor.border: _trackUnderIt,
      }, reason: '$covers covers');
    }
  });
}
