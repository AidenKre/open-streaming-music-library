import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/page_ground.dart';
import 'package:frontend/ui/design/rain_drips.dart';
import 'package:frontend/ui/design/rain_layer.dart';

import '../../helpers/painted_parts.dart';

final frameGround = find.byType(PageGround);
final frameRain = find.byType(RainLayer);
final frameDrips = find.byType(RainDrips);

/// After this time the rain and the drips begin again.
const rainRound = Duration(seconds: 20);

/// How long the rain shows one picture.
const _rainStep = Duration(milliseconds: 100);

/// How often the rain and the drips are painted in one [rainRound] each.
Future<({int rain, int drips})> paintsOfRain(WidgetTester tester) async {
  Future<void> letItRain() async {
    for (var past = Duration.zero; past < rainRound; past += _rainStep) {
      await tester.pump(_rainStep);
    }
  }

  return (
    rain: await paintsDuring(tester, frameRain, letItRain),
    drips: await paintsDuring(tester, frameDrips, letItRain),
  );
}

/// Lets it rain for two rounds, and expects that both the rain and the drips
/// move.
Future<void> expectBothFall(WidgetTester tester) async {
  final paints = await paintsOfRain(tester);
  expect(paints.rain, greaterThan(0), reason: 'rain');
  expect(paints.drips, greaterThan(0), reason: 'drips');
}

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
