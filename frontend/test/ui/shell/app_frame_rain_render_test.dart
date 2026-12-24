import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/top_bar/top_bar.dart';
import 'package:frontend/ui/design/tokens.dart';
import 'package:frontend/ui/shell/app_frame.dart';
import 'package:frontend/ui/shell/frame_top_bar.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../features/top_bar/fake_top_bar.dart';
import '../../helpers/app_fonts.dart';
import '../../helpers/osml_app.dart';
import '../../helpers/osml_themes.dart';
import '../../helpers/render_capture.dart';
import '../../helpers/sample_bell.dart';
import '../design/approved_places.dart' show approvedFrameTimes;
import '../design/covered_page_sample.dart' show SamplePage;
import '../design/rain_sample.dart';
import '../design/sample_pictures.dart';
import 'app_frame_samples.dart';
import 'app_frame_wide_samples.dart';
import 'frame_rain.dart';

/// A window of an approved picture, and where the rain lands in it.
typedef _Window = ({Size size, double edge});

const _Window _phone = (size: Size(390, 844), edge: 732);
const _Window _desktop = (size: Size(1280, 800), edge: 738);

/// Where the docked queue begins in the approved picture.
const _queueLeft = 866.0;

const _queueKey = ValueKey('docked queue');

void main() {
  setUpAll(loadAppFonts);
  setUp(() => SharedPreferences.setMockInitialValues({}));

  _renderTests();
  _queueRenderTests();
}

void _renderTests() {
  for (final window in [_phone, _desktop]) {
    for (final theme in osmlThemes.keys) {
      testWidgets('the approved Home at ${window.size.width} px stands on the '
          'ground, and the rain falls behind it onto the bar, $theme', (
        tester,
      ) async {
        await _draw(tester, window, theme, state: 'home_$theme');
      });
    }

    testWidgets('the approved Home at ${window.size.width} px stands on the '
        'ground without rain where the system reduces motion', (tester) async {
      final system = tester.platformDispatcher;
      addTearDown(system.clearAccessibilityFeaturesTestValue);
      system.accessibilityFeaturesTestValue = const FakeAccessibilityFeatures(
        reduceMotion: true,
      );
      await _draw(
        tester,
        window,
        'dark',
        state: 'reduce_motion_dark',
        rains: false,
      );
    });
  }
}

void _queueRenderTests() {
  testWidgets('the approved Home beside the docked queue stands on the ground, '
      'and the queue hides the rain behind it', (tester) async {
    await _draw(
      tester,
      _desktop,
      'dark',
      state: 'home_queue_dark',
      isQueueOpen: true,
    );
    expect(
      tester.getRect(find.byKey(_queueKey)),
      const Rect.fromLTRB(_queueLeft, WideTopBar.height, 1280, 738),
    );
  });
}

/// Draws the page at each time of the approved frames.
Future<void> _draw(
  WidgetTester tester,
  _Window window,
  String theme, {
  required String state,
  bool rains = true,
  bool isQueueOpen = false,
}) async {
  final cover = sampleCover();
  final tokens = osmlThemes[theme]!;
  for (final MapEntry(key: name, value: time) in approvedFrameTimes.entries) {
    await captureRenders(
      tester,
      page: 'app_frame_rain',
      state: '${state}_$name',
      widths: [window.size.width],
      height: window.size.height,
      builder: (_) => ProviderScope(
        overrides: topBarFakes(topBarSamples['online']!),
        child: osmlApp(
          tokens,
          _HomeFrame(tokens, cover, isQueueOpen: isQueueOpen),
        ),
      ),
      beforeCapture: (tester) async {
        // The settings are read and the bars measured, in no time.
        await tester.pump();
        await tester.pump();
        await tester.pump(time);
      },
    );
    expect(tester.takeException(), isNull);
    expect(tester.getRect(frameGround), Offset.zero & window.size);
    expect(isRaining(tester), rains);
    if (rains) expect(landingOf(tester), closeTo(window.edge, 0.01));
  }
}

/// The approved Home in the frame of the app, with the sample parts in its
/// places. The words of the page are painted.
class _HomeFrame extends StatelessWidget {
  const _HomeFrame(this.tokens, this.cover, {required this.isQueueOpen});

  final OsmlTokens tokens;
  final ui.Image cover;
  final bool isQueueOpen;

  SamplePage get _widePage =>
      isQueueOpen ? homeOnWideWithQueue.splitAt(_queueLeft).left : homeOnWide;

  /// The part of the approved page that the docked queue takes, on its paper.
  Widget _buildQueue() => ColoredBox(
    key: _queueKey,
    color: tokens.color(.panelAlt),
    child: homeOnWideWithQueue
        .splitAt(_queueLeft)
        .right
        .build(
          tokens,
          cover,
          left: _queueLeft,
          top: WideTopBar.height,
          hasGround: false,
        ),
  );

  @override
  Widget build(BuildContext context) {
    final isWide = MediaQuery.sizeOf(context) == _desktop.size;
    return AppFrame(
      tab: .home,
      onSelectTab: (_) {},
      queueCount: 7,
      markLettering: 'aiden music',
      markLabel: 'Aiden Music',
      bell: const SizedBox(width: 84, child: SampleBell(count: 3)),
      shuffleButton: const ShuffleLibraryButton(),
      connection: const ConnectionText(),
      miniPlayer: (_, _) => SampleMiniPlayer(cover: cover),
      playerControls: (_, _) => SamplePlayerControls(cover: cover),
      onOpenPlayer: () {},
      onPressNowPlaying: () {},
      onPressQueue: () {},
      isQueueOpen: isQueueOpen,
      dockedQueue: _buildQueue(),
      onAskForQueue: () {},
      onQueuePlaceChanged: (_) {},
      onBottomHeightChanged: (_) {},
      child: isWide
          ? _widePage.build(
              tokens,
              cover,
              top: WideTopBar.height,
              hasGround: false,
            )
          : homeOnCompact.build(tokens, cover, hasGround: false),
    );
  }
}
