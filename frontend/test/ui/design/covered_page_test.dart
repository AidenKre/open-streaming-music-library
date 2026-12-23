import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/covered_page.dart';
import 'package:frontend/ui/design/panel_area.dart';

import '../../helpers/pressables.dart';
import '../../helpers/ticking.dart';

void main() {
  _pictureTests();
  _blurTests();
  _childTests();
  _pressTests();
}

const _black = Color(0xFF000000);
const _white = Color(0xFFFFFFFF);
const _red = Color(0xFFFF0000);
const _green = Color(0xFF00FF00);
const _blue = Color(0xFF0000FF);

/// A page whose left half is [left] and whose right half is white. It counts
/// how often it is drawn.
class _Halves extends CustomPainter {
  _Halves(this.left) : super(repaint: left);

  final ValueNotifier<Color> left;
  int drawn = 0;

  @override
  void paint(Canvas canvas, Size size) {
    drawn++;
    final (width, height) = (size.width / 2, size.height);
    canvas
      ..drawRect(
        Rect.fromLTWH(0, 0, width, height),
        Paint()..color = left.value,
      )
      ..drawRect(
        Rect.fromLTWH(width, 0, width, height),
        Paint()..color = _white,
      );
  }

  @override
  bool shouldRepaint(_Halves oldDelegate) => false;
}

/// A covered page of [_Halves] at the top left of a blue window.
class _Stage {
  _Stage(this._tester, {Color left = _black}) : _left = ValueNotifier(left) {
    addTearDown(_left.dispose);
  }

  final WidgetTester _tester;
  final ValueNotifier<Color> _left;
  final area = PanelArea();
  late final _page = _Halves(_left);
  late final _pageInLayer = _Halves(_left);

  /// Half of the page is a layer of its own, as the rows of a list are.
  late final _halves = Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Expanded(child: CustomPaint(painter: _page)),
      Expanded(
        child: RepaintBoundary(child: CustomPaint(painter: _pageInLayer)),
      ),
    ],
  );

  Future<void> show(Size size) => _tester.pumpWidget(
    RepaintBoundary(
      child: ColoredBox(
        color: _blue,
        child: Align(
          alignment: Alignment.topLeft,
          child: SizedBox.fromSize(
            size: size,
            child: CoveredPage(area: area, child: _halves),
          ),
        ),
      ),
    ),
  );

  /// Opens a panel and draws one frame.
  Future<OpenPanel> open({required bool blursPage}) async {
    final panel = area.enter(
      blursPage: blursPage,
      coversPlayer: false,
      cancel: () => true,
      remove: () {},
    );
    await _tester.pump();
    return panel;
  }

  Future<void> leave(OpenPanel panel) {
    panel.leave();
    return _tester.pump();
  }

  Future<void> changeTo(Color color) {
    _left.value = color;
    return _tester.pump();
  }

  /// How often each half of the page was drawn.
  (int, int) get drawn => (_page.drawn, _pageInLayer.drawn);

  /// The colour of the pixel at each of [places], in a picture of the window
  /// with [pixelRatio] pixels to a logical one.
  Future<List<Color>> coloursAt(
    List<Offset> places, {
    double pixelRatio = 1,
  }) async {
    final boundary = _tester.renderObject<RenderRepaintBoundary>(
      find.byType(RepaintBoundary).first,
    );
    final (bytes, width) = (await _tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: pixelRatio);
      final data = await image.toByteData();
      final width = image.width;
      image.dispose();
      return (data!.buffer.asUint8List(), width);
    }))!;
    return [for (final at in places) _colourIn(bytes, width, at * pixelRatio)];
  }
}

Color _colourIn(Uint8List bytes, int width, Offset at) {
  final start = (at.dy.floor() * width + at.dx.floor()) * 4;
  return Color.fromARGB(
    bytes[start + 3],
    bytes[start],
    bytes[start + 1],
    bytes[start + 2],
  );
}

void _pictureTests() {
  testWidgets('behind a panel a change draws no frame of the page, and a '
      'resize draws it once', (tester) async {
    final stage = _Stage(tester);
    await stage.show(const Size(200, 100));
    final (before, beforeInLayer) = stage.drawn;

    await stage.open(blursPage: true);
    final opened = stage.drawn;
    expect(opened.$1, lessThanOrEqualTo(before + 1));
    expect(opened.$2, lessThanOrEqualTo(beforeInLayer + 1));
    await stage.changeTo(_red);
    await stage.changeTo(_green);
    expect(stage.drawn, opened);

    await stage.show(const Size(160, 120));
    await tester.pump();
    final resized = (opened.$1 + 1, opened.$2 + 1);
    expect(stage.drawn, resized);
    await stage.changeTo(_red);
    expect(stage.drawn, resized);
  });

  testWidgets('the picture stands still while the page changes, and when the '
      'panel has gone the page shows its change', (tester) async {
    final stage = _Stage(tester, left: _red);
    await stage.show(const Size(200, 100));
    const halves = [Offset(50, 25), Offset(50, 75)];

    final panel = await stage.open(blursPage: false);
    await stage.changeTo(_green);
    expect(await stage.coloursAt(halves), [_red, _red]);

    await stage.leave(panel);
    expect(await stage.coloursAt(halves), [_green, _green]);
  });

  testWidgets('a page that comes while a panel is open is covered from its '
      'first frame', (tester) async {
    final stage = _Stage(tester);
    await stage.open(blursPage: true);

    await stage.show(const Size(200, 100));
    final drawn = stage.drawn;
    expect(await stage.coloursAt(const [Offset(96, 50)]), isNot([_black]));

    await stage.changeTo(_red);
    expect(stage.drawn, drawn);
  });
}

void _blurTests() {
  // Just left of where the black half meets the white one.
  const beside = Offset(96, 50);

  testWidgets('the picture is sharp until a panel asks for blur, and turns '
      'back, without drawing the page again', (tester) async {
    final stage = _Stage(tester);
    await stage.show(const Size(200, 100));
    await stage.open(blursPage: false);
    final drawn = stage.drawn;
    expect(await stage.coloursAt([beside]), [_black]);

    final dialog = await stage.open(blursPage: true);
    expect(await stage.coloursAt([beside]), isNot([_black]));
    expect(stage.drawn, drawn);

    await stage.leave(dialog);
    expect(await stage.coloursAt([beside]), [_black]);
    expect(stage.drawn, drawn);
  });

  testWidgets('the blur is 3 logical pixels wide, keeps the edges of the page '
      'and is no filter of every frame', (tester) async {
    tester.view.devicePixelRatio = 2;
    tester.view.physicalSize = const Size(600, 400);
    addTearDown(tester.view.reset);
    final stage = _Stage(tester);
    await stage.show(const Size(200, 100));

    await stage.open(blursPage: true);

    final [near, far, atEdge, outside] = await stage.coloursAt(const [
      beside,
      Offset(80, 50),
      Offset(199, 50),
      Offset(150, 101),
    ]);
    // A normal curve with a deviation of 3 leaves 12% of the white at 3.5
    // pixels from the edge, one of 1.5 only 1% and one of 6 as much as 28%.
    expect(near.r, closeTo(0.12, 0.05));
    expect(far, _black);
    expect(atEdge.r, greaterThan(0.95));
    expect(outside, _blue);
    expect(tester.layers.whereType<ImageFilterLayer>(), isEmpty);
    expect(tester.layers.whereType<BackdropFilterLayer>(), isEmpty);
  });

  testWidgets('a blurred page that ends inside a pixel lets nothing through '
      'at its edge', (tester) async {
    const ratio = 2.625;
    tester.view.devicePixelRatio = ratio;
    addTearDown(tester.view.reset);
    final stage = _Stage(tester, left: _white);
    const page = Size(100, 101);
    await stage.show(page);

    await stage.open(blursPage: true);

    final lastFullRow = (page.height * ratio).floor() - 1;
    // Not at 50, where the two halves of the page meet inside a pixel.
    final onLastFullRow = Offset(20, (lastFullRow + 0.5) / ratio);
    expect(await stage.coloursAt([onLastFullRow], pixelRatio: ratio), [_white]);
  });

  testWidgets('the picture is blurred once, however often it is painted, and '
      'once more after a resize', (tester) async {
    final stage = _Stage(tester);
    await stage.show(const Size(200, 100));
    final imagesMade = _countNewImages();

    await stage.open(blursPage: true);
    const pictureAndBlurred = 2;
    expect(imagesMade(), pictureAndBlurred);
    for (final color in const [_red, _green, _blue]) {
      await stage.changeTo(color);
    }
    expect(imagesMade(), pictureAndBlurred);

    final (drawn, _) = stage.drawn;
    await stage.show(const Size(160, 120));
    await stage.changeTo(_red);
    expect(stage.drawn.$1, drawn + 1);
    expect(imagesMade(), 2 * pictureAndBlurred);
  });

  testWidgets('after a resize the blurred picture is that of the page as it '
      'is now', (tester) async {
    final stage = _Stage(tester);
    await stage.show(const Size(200, 100));
    await stage.open(blursPage: true);
    await stage.changeTo(_red);

    await stage.show(const Size(160, 120));
    await tester.pump();

    // Far from every edge, where the blur leaves the colour as it is.
    expect(await stage.coloursAt(const [Offset(40, 30)]), [_red]);
  });
}

/// How many images were made since the call.
int Function() _countNewImages() {
  var made = 0;
  final before = ui.Image.onCreate;
  ui.Image.onCreate = (_) => made++;
  addTearDown(() => ui.Image.onCreate = before);
  return () => made;
}

Future<OpenPanel> _openPanel(WidgetTester tester, PanelArea area) async {
  final panel = area.enter(
    blursPage: true,
    coversPlayer: false,
    cancel: () => true,
    remove: () {},
  );
  await tester.pump();
  return panel;
}

void _childTests() {
  testWidgets('after the panel the page has its scroll place and its typed '
      'text', (tester) async {
    final area = PanelArea();
    final scroll = ScrollController(keepScrollOffset: false);
    addTearDown(scroll.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Material(
          child: CoveredPage(
            area: area,
            child: ListView(
              controller: scroll,
              children: const [TextField(), SizedBox(height: 3000)],
            ),
          ),
        ),
      ),
    );
    await tester.enterText(find.byType(TextField), 'salt');
    await tester.pump();
    scroll.jumpTo(20);
    await tester.pump();

    final panel = await _openPanel(tester, area);
    panel.leave();
    await tester.pump();

    expect(scroll.offset, 20);
    expect(find.text('salt').hitTestable(), findsOneWidget);
  });

  testWidgets('a ticker of the page stands still while a panel is open', (
    tester,
  ) async {
    final area = PanelArea();
    var ticks = 0;
    await tester.pumpWidget(
      CoveredPage(
        area: area,
        child: Ticking(onTick: () => ticks++),
      ),
    );
    Future<int> ticksInThreeFrames() async {
      final before = ticks;
      for (var frame = 0; frame < 3; frame++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      return ticks - before;
    }

    expect(await ticksInThreeFrames(), 3);

    final panel = await _openPanel(tester, area);
    expect(await ticksInThreeFrames(), 0);

    panel.leave();
    await tester.pump();
    expect(await ticksInThreeFrames(), 3);
  });
}

void _pressTests() {
  testWidgets('behind a panel the page takes no press and a screen reader '
      'finds only the bar', (tester) async {
    final semantics = tester.ensureSemantics();
    final area = PanelArea();
    final pressed = <String>[];
    Widget button(String name) =>
        TextButton(onPressed: () => pressed.add(name), child: Text(name));
    await tester.pumpWidget(
      MaterialApp(
        home: Column(
          children: [
            CoveredPage(area: area, child: button('Select')),
            button('Pause'),
          ],
        ),
      ),
    );
    Future<void> pressBoth() async {
      await tester.tapAt(tester.getCenter(find.text('Select')));
      await tester.tapAt(tester.getCenter(find.text('Pause')));
    }

    final panel = await _openPanel(tester, area);
    await pressBoth();
    expect(pressed, ['Pause']);
    expect(find.semantics.byLabel('Select'), findsNothing);
    expect(find.semantics.byLabel('Pause'), findsOne);

    panel.leave();
    await tester.pump();
    await pressBoth();
    expect(pressed, ['Pause', 'Select', 'Pause']);
    expect(find.semantics.byLabel('Select'), findsOne);
    semantics.dispose();
  });

  testWidgets('a button of the page that had the focus takes no key while a '
      'panel is open', (tester) async {
    final area = PanelArea();
    final focus = testFocusNode();
    var presses = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: CoveredPage(
          area: area,
          child: TextButton(
            focusNode: focus,
            onPressed: () => presses++,
            child: const Text('Select'),
          ),
        ),
      ),
    );
    Future<void> focusButton() {
      focus.requestFocus();
      return tester.pump();
    }

    await focusButton();
    expect(focus.hasFocus, isTrue);
    final panel = await _openPanel(tester, area);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    expect(presses, 0);

    panel.leave();
    await tester.pump();
    await focusButton();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    expect(presses, 1);
  });
}
