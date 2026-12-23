import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/page_ground.dart';
import 'package:frontend/ui/design/tokens.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/contrast.dart';
import '../../helpers/image_ledger.dart';
import '../../helpers/osml_themes.dart';
import 'print_stage.dart';

const _phone = Size(390, 844);
const _desktop = Size(1280, 800);

/// The ground over the whole screen, with [over] on it.
Future<void> _show(
  WidgetTester tester, {
  OsmlTokens tokens = OsmlTokens.dark,
  Key? key,
  List<Widget> over = const [],
}) => tester.pumpWidget(
  PrintStage(
    tokens: tokens,
    children: [
      Positioned.fill(key: key, child: const PageGround()),
      ...over,
    ],
  ),
);

/// Makes the window [width] wide and shows it [after] the time since the last
/// frame.
Future<void> _resize(
  WidgetTester tester,
  double width, {
  Duration after = Duration.zero,
}) async {
  tester.view.physicalSize = Size(width, 600) * tester.view.devicePixelRatio;
  await tester.pump(after);
}

/// What the whole screen looks like.
Future<Uint8List> _seen(WidgetTester tester, double width) async =>
    (await stagePixels(tester)).bytesIn(Offset.zero & Size(width, 600));

/// What the ground looks like on a screen [width] wide that never had another
/// size or theme.
Future<Uint8List> _fresh(
  WidgetTester tester,
  double width, {
  OsmlTokens tokens = OsmlTokens.dark,
}) async {
  await tester.pumpWidget(const SizedBox());
  tester.view.physicalSize = Size(width, 600) * tester.view.devicePixelRatio;
  await _show(tester, tokens: tokens);
  return _seen(tester, width);
}

/// How often what draws the ground is painted while [act] runs.
Future<int> _paintsDuring(
  WidgetTester tester,
  Future<void> Function() act,
) async {
  var paints = 0;
  debugOnProfilePaint = (object) {
    // A layer that is only put in its place again is announced too.
    if (object.isRepaintBoundary && !object.debugNeedsPaint) return;
    if (_draws(object) && _isInGround(tester, object)) paints++;
  };
  try {
    await act();
  } finally {
    debugOnProfilePaint = null;
  }
  return paints;
}

/// Whether [object] is the last of its branch, so that it draws and does not
/// only hold others.
bool _draws(RenderObject object) {
  var hasChild = false;
  object.visitChildren((_) => hasChild = true);
  return !hasChild;
}

bool _isInGround(WidgetTester tester, RenderObject object) {
  final grounds = {
    for (final ground in find.byType(PageGround).evaluate())
      ground.renderObject,
  };
  for (RenderObject? at = object; at != null; at = at.parent) {
    if (grounds.contains(at)) return true;
  }
  return false;
}

/// A page that is longer than the screen.
Widget _page(Color color) => ListView(
  children: [
    for (var row = 0; row < 40; row++)
      Padding(
        padding: const EdgeInsets.all(20),
        child: ColoredBox(color: color, child: const SizedBox(height: 40)),
      ),
  ],
);

void main() {
  setUpAll(loadAppFonts);

  _onceTests();
  _imageTests();
  _resizeTests();
  _themeTests();
  _drawingTests();
  _contrastTests();
  _pressTests();
}

void _onceTests() {
  testWidgets('scrolling a page over the ground and going to another page '
      'paint nothing of it', (tester) async {
    useScreen(tester);
    final images = ImageLedger();
    final navigator = GlobalKey<NavigatorState>();
    PageRoute<void> route(Color color) => PageRouteBuilder<void>(
      opaque: false,
      pageBuilder: (_, _, _) => _page(color),
    );
    final pages = Positioned.fill(
      child: Navigator(
        key: navigator,
        onGenerateRoute: (_) => route(const Color(0xFF804020)),
      ),
    );

    final first = await _paintsDuring(
      tester,
      () => _show(tester, over: [pages]),
    );
    expect(first, greaterThan(0), reason: 'the counter sees the first paint');
    expect(images.made, 1);

    final later = await _paintsDuring(tester, () async {
      await tester.drag(find.byType(ListView), const Offset(0, -300));
      await tester.pumpAndSettle();
      navigator.currentState!.push(route(const Color(0xFF208040))).ignore();
      await tester.pumpAndSettle();
      navigator.currentState!.pop();
      await tester.pumpAndSettle();
    });
    expect(later, 0);
    expect(images.made, 1);
  });

  testWidgets('what changes in the same layer as the ground does not paint it '
      'again', (tester) async {
    useScreen(tester);
    Future<void> showBox(double left) => _show(
      tester,
      over: [
        Positioned(
          left: left,
          top: 100,
          child: const ColoredBox(
            color: Color(0xFF804020),
            child: SizedBox.square(dimension: 80),
          ),
        ),
      ],
    );
    await showBox(20);

    final paints = await _paintsDuring(tester, () async {
      await showBox(60);
      await showBox(100);
    });
    expect(paints, 0);
  });

  testWidgets('a ground that takes the place of an equal one uses its image', (
    tester,
  ) async {
    useScreen(tester);
    final images = ImageLedger();

    await _show(tester, key: const ValueKey('one page'));
    await _show(tester, key: const ValueKey('the next page'));
    expect(images.made, 1);
    expect(images.live, hasLength(1));

    await tester.pumpWidget(const SizedBox());
    expect(images.live, isEmpty);
  });
}

void _imageTests() {
  testWidgets('the ground is in the first frame and holds one image with the '
      'pixels of the screen', (tester) async {
    for (final (screen, ratio, width, height) in const [
      (_phone, 3.0, 1170, 2532),
      (_desktop, 2.0, 2560, 1600),
    ]) {
      useScreen(tester, size: screen, pixelRatio: ratio);
      final images = ImageLedger();

      await _show(tester);
      final image = images.live.single;
      expect((image.width, image.height), (width, height));
      expect(images.made, 1);

      await tester.pumpWidget(const SizedBox());
    }
  });

  testWidgets('a ground without room prints as soon as it gets some', (
    tester,
  ) async {
    useScreen(tester, size: Size.zero);
    await _show(tester);
    expect(tester.takeException(), isNull);
    final images = ImageLedger();

    await _resize(tester, 400);
    expect(images.live, hasLength(1));

    final shown = await _seen(tester, 400);
    expect(listEquals(shown, await _fresh(tester, 400)), isTrue);
  });
}

void _resizeTests() {
  testWidgets('while the size changes the old image stays, and the new one is '
      'printed when the size has held for 200 ms', (tester) async {
    useScreen(tester, size: const Size(400, 600));
    final images = ImageLedger();
    await _show(tester);
    final old = images.live.single;

    for (var width = 410.0; width <= 450; width += 10) {
      await _resize(tester, width, after: const Duration(milliseconds: 150));
      expect(images.made, 1, reason: '$width wide');
    }
    await tester.pump(const Duration(milliseconds: 199));
    expect(images.made, 1);
    expect(images.live.single, same(old));

    await tester.pump(const Duration(milliseconds: 1));
    await tester.pump();
    expect(images.made, 2);
    expect(images.live.single, isNot(same(old)));

    final settled = await _seen(tester, 450);
    expect(listEquals(settled, await _fresh(tester, 450)), isTrue);
  });

  testWidgets('a screen with other pixels gets a ground printed in them', (
    tester,
  ) async {
    const size = Size(400, 600);
    useScreen(tester, size: size, pixelRatio: 1);
    final images = ImageLedger();
    await _show(tester);

    useScreen(tester, size: size, pixelRatio: 2);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pump();

    final image = images.live.single;
    expect((image.width, image.height), (800, 1200));
    expect(images.made, 2);
  });

  testWidgets('a size that comes back in time prints nothing', (tester) async {
    useScreen(tester, size: const Size(400, 600));
    final images = ImageLedger();
    await _show(tester);

    await _resize(tester, 440);
    await _resize(tester, 400, after: const Duration(milliseconds: 100));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump();

    expect(images.made, 1);
  });

  testWidgets('a ground that goes during a resize prints nothing more', (
    tester,
  ) async {
    useScreen(tester, size: const Size(400, 600));
    final images = ImageLedger();
    await _show(tester);
    await _resize(tester, 440);

    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(milliseconds: 300));

    expect(images.made, 1);
    expect(images.live, isEmpty);
  });
}

void _themeTests() {
  testWidgets('another theme prints the ground at once, also during a resize, '
      'and frees the old image', (tester) async {
    useScreen(tester, size: const Size(400, 600));
    final images = ImageLedger();
    await _show(tester);

    await _show(tester, tokens: OsmlTokens.light);
    expect(images.made, 2);
    expect(images.live, hasLength(1));

    await _resize(tester, 440);
    await _show(tester);
    expect(images.made, 3);
    expect(images.live, hasLength(1));

    await tester.pump(const Duration(milliseconds: 200));
    await tester.pump();
    expect(images.live, hasLength(1));

    final settled = await _seen(tester, 440);
    expect(listEquals(settled, await _fresh(tester, 440)), isTrue);
  });
}

void _drawingTests() {
  for (final MapEntry(key: theme, value: tokens) in osmlThemes.entries) {
    testWidgets('the ground is opaque and has both inks along the right edge, '
        'on wide also a wedge at the left, $theme', (tester) async {
      const green = Color(0xFF00FF00);
      final ground = tokens.color(.background);

      for (final screen in [_phone, _desktop]) {
        useScreen(tester, size: screen);
        await tester.pumpWidget(
          PrintStage(
            key: UniqueKey(),
            tokens: tokens,
            children: const [
              Positioned.fill(child: ColoredBox(color: green)),
              Positioned.fill(child: PageGround()),
            ],
          ),
        );
        final pixels = await stagePixels(tester);
        final page = Offset.zero & screen;
        bool showsGreen(Color color) =>
            color.g - color.r > 0.1 && color.g - color.b > 0.1;
        expect(pixels.boundsOf(page, showsGreen), isNull);

        final right = Rect.fromLTRB(
          page.right - 34,
          0,
          page.right,
          page.bottom,
        );
        final elsewhere = Rect.fromLTRB(0, 0, right.left, page.bottom);
        for (final inInk in [isBlue, isMauve]) {
          final print = pixels.boundsOf(right, inInk)!;
          expect(print.height, greaterThan(page.height * 0.7));
          expect(pixels.boundsOf(elsewhere, inInk), isNull);
        }

        final lower = page.height * 0.6;
        final left = Rect.fromLTRB(0, lower, 12, page.bottom);
        final beside = Rect.fromLTRB(60, lower, 160, page.bottom);
        final wedge = pixels.inkOn(ground, left);
        final plain = pixels.inkOn(ground, beside);
        expect(plain, greaterThan(0), reason: 'grain');
        expect(
          wedge > 4 * plain,
          screen == _desktop,
          reason: 'at the left edge of $screen: $wedge, beside it: $plain',
        );
      }
    });
  }

  testWidgets('during a resize the old image is stretched over the box', (
    tester,
  ) async {
    useScreen(tester, size: const Size(400, 600));
    await _show(tester);
    await _resize(tester, 480);

    final pixels = await stagePixels(tester);
    final edge = pixels.boundsOf(const Rect.fromLTWH(0, 0, 480, 600), isMauve)!;
    expect(edge.left, greaterThan(400));
    expect(edge.right, greaterThan(470));
  });
}

void _contrastTests() {
  // Where text stands on the pages of the approved drawing.
  final pages = {
    _phone: const EdgeInsets.symmetric(horizontal: 14),
    _desktop: const EdgeInsets.symmetric(horizontal: 40),
  };
  const inks = [
    OsmlColor.text,
    OsmlColor.textMuted,
    OsmlColor.error,
    OsmlColor.success,
    OsmlColor.warning,
  ];
  for (final MapEntry(key: theme, value: tokens) in osmlThemes.entries) {
    testWidgets('text, muted text and the state colours keep 4.5:1 on every '
        'pixel of the ground where text can stand, $theme', (tester) async {
      for (final MapEntry(key: screen, value: margin) in pages.entries) {
        useScreen(tester, size: screen);
        await _show(tester, tokens: tokens, key: ValueKey(screen));
        final pixels = await stagePixels(tester);
        final printed = pixels.coloursIn(
          margin.deflateRect(Offset.zero & screen),
        );
        expect(printed.length, greaterThan(1), reason: 'there is grain');

        for (final ink in inks) {
          final least = printed
              .map((color) => contrastRatio(tokens.color(ink), color))
              .reduce((a, b) => a < b ? a : b);
          expect(
            least,
            greaterThanOrEqualTo(4.5),
            reason: '${ink.name} at ${screen.width}',
          );
        }
      }
    });
  }
}

void _pressTests() {
  testWidgets('a press on the ground goes to what lies behind it', (
    tester,
  ) async {
    useScreen(tester);
    var presses = 0;
    await tester.pumpWidget(
      PrintStage(
        children: [
          Positioned.fill(
            child: GestureDetector(behavior: .opaque, onTap: () => presses++),
          ),
          const Positioned.fill(child: PageGround()),
        ],
      ),
    );
    await tester.tapAt(const Offset(200, 400));
    expect(presses, 1);
  });
}
