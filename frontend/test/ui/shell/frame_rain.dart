import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/page_ground.dart';
import 'package:frontend/ui/design/rain_drips.dart';
import 'package:frontend/ui/design/rain_layer.dart';

final frameGround = find.byType(PageGround);
final frameRain = find.byType(RainLayer);
final frameDrips = find.byType(RainDrips);

/// Whether it rains in the frame. The rain and the drips have to agree.
bool isRaining(WidgetTester tester) {
  final falling = {
    for (final layer in tester.widgetList<RainLayer>(frameRain))
      layer.isFalling,
    for (final drips in tester.widgetList<RainDrips>(frameDrips))
      drips.isFalling,
  };
  expect(falling.length, lessThan(2), reason: 'only one of them falls');
  return falling.contains(true);
}

/// How far below the top of the window the rain lands, null when it lands on
/// nothing.
double? landingOf(WidgetTester tester) {
  final edge = tester.widget<RainLayer>(frameRain).edge;
  return edge == null ? null : tester.getTopLeft(frameRain).dy + edge;
}
