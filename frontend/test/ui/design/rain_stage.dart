import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/covered_page.dart';
import 'package:frontend/ui/design/panel_area.dart';

import 'print_piece.dart';

/// How long the rain shows one picture.
const rainStep = Duration(milliseconds: 100);

/// A piece of rain of [size] on a sheet, on a page that a panel can cover. Each
/// stage begins its rain anew. It counts the frames that are drawn.
class RainStage {
  RainStage(this._tester, {required this.size, required this.rain}) {
    _tester.binding.addPersistentFrameCallback((_) => _frames++);
  }

  final WidgetTester _tester;
  Size size;

  /// Builds the piece; [show] puts it on the sheet in its [size].
  Widget Function({required bool isFalling}) rain;

  final _area = PanelArea();
  OpenPanel? _panel;
  int _frames = 0;

  Future<void> show({bool isFalling = true}) => pumpPiece(
    _tester,
    SizedBox.fromSize(
      key: ObjectKey(this),
      size: size,
      child: CoveredPage(
        area: _area,
        child: rain(isFalling: isFalling),
      ),
    ),
    tokens: plainInks,
  );

  /// Opens a panel over the page.
  Future<void> cover() {
    _panel = _area.enter(blursPage: false, cancel: () => true, remove: () {});
    return _tester.pump();
  }

  Future<void> uncover() {
    _panel!.leave();
    return _tester.pump();
  }

  Future<void> hideApp() async => const [
    AppLifecycleState.inactive,
    AppLifecycleState.hidden,
    AppLifecycleState.paused,
  ].forEach(_tester.binding.handleAppLifecycleStateChanged);

  Future<void> bringAppBack() async {
    const [
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ].forEach(_tester.binding.handleAppLifecycleStateChanged);
    await _tester.pump();
  }

  /// How many frames are drawn in [span], when the screen could draw one every
  /// [step].
  Future<int> framesIn(Duration span, {Duration step = rainStep}) async {
    final before = _frames;
    for (var past = Duration.zero; past < span; past += step) {
      await _tester.pump(step);
    }
    return _frames - before;
  }
}

/// What stops the rain, each with how it goes on.
final rainStops =
    <
      String,
      ({
        Future<void> Function(RainStage stage) stop,
        Future<void> Function(RainStage stage) goOn,
      })
    >{
      'switched off': (
        stop: (stage) => stage.show(isFalling: false),
        goOn: (stage) => stage.show(),
      ),
      'behind an open panel': (
        stop: (stage) => stage.cover(),
        goOn: (stage) => stage.uncover(),
      ),
      'in an app in the background': (
        stop: (stage) => stage.hideApp(),
        goOn: (stage) => stage.bringAppBack(),
      ),
    };

/// Whether a pixel has any ink of [plainInks] on it.
bool isInked(int red, int green, int blue) => red + green + blue > 0;

/// Draws nothing, and counts how often.
class PaintCounter extends CustomPainter {
  int paints = 0;

  @override
  void paint(Canvas canvas, Size size) => paints++;

  @override
  bool shouldRepaint(PaintCounter oldDelegate) => false;
}
