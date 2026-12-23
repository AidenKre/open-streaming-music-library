import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/layout.dart';

void main() {
  _boundaryTests();
  _fallbackTests();
  _fourthClassTests();
  _frameTests();
}

String _nameOf(OsmlLayout layout) =>
    layout.responsive(compact: 'compact', medium: 'medium', wide: 'wide');

void _boundaryTests() {
  for (final (width, name, atLeastMedium, atLeastWide) in [
    (0.0, 'compact', false, false),
    (599.0, 'compact', false, false),
    (600.0, 'medium', true, false),
    (999.0, 'medium', true, false),
    (1000.0, 'wide', true, true),
  ]) {
    test('a width of $width is $name', () {
      final layout = OsmlLayout.forWidth(width);

      expect(_nameOf(layout), name);
      expect(layout.atLeast(.compact), isTrue);
      expect(layout.atLeast(.medium), atLeastMedium);
      expect(layout.atLeast(.wide), atLeastWide);
    });
  }
}

void _fallbackTests() {
  test('a class without a value takes the one of the nearest narrower '
      'class', () {
    final medium = OsmlLayout.forWidth(999);
    final wide = OsmlLayout.forWidth(1000);

    expect(medium.responsive(compact: 2, wide: 6), 2);
    expect(wide.responsive(compact: 2, medium: 4), 4);
    expect(wide.responsive(compact: 2), 2);
  });
}

void _fourthClassTests() {
  test('a class added between two others takes the values of the narrower '
      'one', () {
    const roomy = OsmlWidthClass(from: 800);
    OsmlLayout at(double width) => OsmlLayout.forWidth(
      width,
      table: const [.compact, .medium, roomy, .wide],
    );

    expect(at(799).atLeast(roomy), isFalse);
    expect(at(800).atLeast(roomy), isTrue);
    expect(at(800).atLeast(.medium), isTrue);
    expect(at(800).atLeast(.wide), isFalse);
    expect(at(1000).atLeast(roomy), isTrue);
    expect(_nameOf(at(800)), 'medium');
    expect(at(800).responsive(compact: 2, wide: 6), 2);
  });

  test('a class added above the widest takes the values of the widest', () {
    const huge = OsmlWidthClass(from: 1600);
    OsmlLayout at(double width) => OsmlLayout.forWidth(
      width,
      table: const [.compact, .medium, .wide, huge],
    );

    expect(at(1599).atLeast(huge), isFalse);
    expect(at(1600).atLeast(huge), isTrue);
    expect(at(1600).atLeast(.wide), isTrue);
    expect(_nameOf(at(1600)), 'wide');
  });

  test('a class that is not in the table is refused', () {
    expect(
      () => OsmlLayout.forWidth(900).atLeast(const OsmlWidthClass(from: 800)),
      throwsAssertionError,
    );
  });
}

/// A page of 840 pixels that adds its layout to [seen] each time it is built.
Widget _page(List<OsmlLayout> seen) => SizedBox(
  width: 840,
  child: OsmlLayoutBuilder(
    builder: (context, layout) {
      seen.add(layout);
      return const SizedBox.expand();
    },
  ),
);

/// Pumps [child] at the left of a window of 1600 pixels.
Future<void> _pump(WidgetTester tester, Widget child) {
  tester.view.physicalSize = const Size(1600, 800);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  return tester.pumpWidget(
    Align(alignment: Alignment.centerLeft, child: child),
  );
}

/// Pumps a frame [width] pixels wide with [page] at its left.
Future<void> _pumpFrame(WidgetTester tester, double width, Widget page) =>
    _pump(
      tester,
      SizedBox(
        width: width,
        child: OsmlLayoutBuilder(
          builder: (context, layout) =>
              Align(alignment: Alignment.centerLeft, child: page),
        ),
      ),
    );

void _frameTests() {
  testWidgets('a page of 840 pixels in a frame of 1280 is wide', (
    tester,
  ) async {
    final seen = <OsmlLayout>[];
    await _pumpFrame(tester, 1280, _page(seen));

    expect(seen.map(_nameOf), ['wide']);
  });

  testWidgets(
    'the same page without a frame is medium, and compact where medium has '
    'no value',
    (tester) async {
      final seen = <OsmlLayout>[];
      await _pump(tester, _page(seen));

      expect(_nameOf(seen.single), 'medium');
      expect(seen.single.responsive(compact: 2, wide: 6), 2);
    },
  );

  testWidgets('a page is built again when the class of its frame changes and '
      'not when only the width does', (tester) async {
    final seen = <OsmlLayout>[];
    final page = _page(seen);

    await _pumpFrame(tester, 1280, page);
    await _pumpFrame(tester, 1100, page);
    expect(seen.map(_nameOf), ['wide']);

    await _pumpFrame(tester, 900, page);
    expect(seen.map(_nameOf), ['wide', 'medium']);
  });
}
