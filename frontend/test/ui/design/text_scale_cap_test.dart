import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/text_scale_cap.dart';

/// Pumps [child] under a system text scale of [scale].
Future<void> _pumpAt(WidgetTester tester, double scale, Widget child) =>
    tester.pumpWidget(
      MediaQuery(
        data: MediaQueryData(textScaler: TextScaler.linear(scale)),
        child: Directionality(
          textDirection: TextDirection.ltr,
          child: Center(child: child),
        ),
      ),
    );

/// What a 10 pixel font becomes under [scale] inside [wrap].
Future<double> _scaled(
  WidgetTester tester,
  double scale, {
  required Widget Function(Widget child) wrap,
}) async {
  late double size;
  await _pumpAt(
    tester,
    scale,
    wrap(
      Builder(
        builder: (context) {
          size = MediaQuery.textScalerOf(context).scale(10);
          return const SizedBox();
        },
      ),
    ),
  );
  return size;
}

Widget _capped(Widget child) => OsmlTextScaleCap(child: child);

void main() {
  _scaleTests();
  _textTests();
}

void _scaleTests() {
  for (final (percent, scale, size) in [
    (100, 1.0, 10.0),
    (115, 1.15, 11.5),
    (130, 1.3, 13.0),
    (200, 2.0, 13.0),
  ]) {
    testWidgets('at $percent% a 10 pixel font is $size', (tester) async {
      expect(await _scaled(tester, scale, wrap: _capped), closeTo(size, 1e-9));
    });
  }

  testWidgets('a cap inside a cap changes nothing', (tester) async {
    final size = await _scaled(
      tester,
      2,
      wrap: (child) => _capped(_capped(child)),
    );

    expect(size, closeTo(13, 1e-9));
  });
}

void _textTests() {
  testWidgets('text at 200% is laid out as large as at 130%', (tester) async {
    Future<Size> sizeAt(double scale) async {
      await _pumpAt(
        tester,
        scale,
        _capped(const Text('Album', style: TextStyle(fontSize: 20))),
      );
      return tester.getSize(find.text('Album'));
    }

    final plain = await sizeAt(1);
    final capped = await sizeAt(1.3);
    final doubled = await sizeAt(2);

    expect(capped.width, greaterThan(plain.width));
    expect(doubled, capped);
  });
}
