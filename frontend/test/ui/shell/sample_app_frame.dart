import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/notifications/notifications.dart';
import 'package:frontend/features/player/player.dart';
import 'package:frontend/features/player/player_viewmodel.dart';
import 'package:frontend/features/top_bar/top_bar.dart';
import 'package:frontend/models/app/navigation.dart' show ShellTab;
import 'package:frontend/models/app/toast_message.dart';
import 'package:frontend/services/settings_service.dart' show CoverStyle;
import 'package:frontend/ui/design/panel_area.dart';
import 'package:frontend/ui/shell/app_frame.dart';
import 'package:frontend/ui/shell/shown_toast.dart';

import '../../features/player/view/player_stage.dart'
    show playerOverrides, playerWith;
import '../../features/top_bar/fake_top_bar.dart';
import '../../helpers/osml_app.dart';
import '../../helpers/osml_themes.dart';
import '../../helpers/render_capture.dart';
import '../../helpers/sample_bell.dart';
import '../../helpers/test_offline.dart';
import '../common/cover_stage.dart'
    show CoverScope, approvedCovers, untilEveryPicture;
import '../design/approved_places.dart' show approvedLetterTolerance;
import '../design/motion_stage.dart' show runFor;
import '../design/page_stage.dart' show compactWindow, wideWindow;
import '../design/print_piece.dart' show linesOf, targetsOf;
import 'app_frame_wide_samples.dart' show SampleDockedQueue;

/// Draws [child] in the frame of the app, as the approved pages have it, in
/// each of [windows], as `<page>_<name>_<width>w_<textScale>x.png`. Once the
/// covers are there and [prepare] is done, [time] goes by and [expectDrawn]
/// looks at it. Where it [rains], nothing waits for the page to stand still.
/// [toast] is shown over the frame where the app shows one. Without [hasBell]
/// the frame has no bell, as on some approved pages. With [hasNotifications]
/// the bell and the banners are those of the notifications, over the activity
/// feed that [overrides] give. [dockedQueue] is what
/// stands in the panel for the queue while [isQueueOpen].
Future<void> drawInSampleFrame(
  WidgetTester tester,
  Widget child, {
  required String page,
  required String name,
  ShellTab tab = .library,
  List<Override> overrides = const [],
  List<Size> windows = const [compactWindow, wideWindow],
  String theme = 'dark',
  double textScale = 1,
  PlayerState? player,
  int queueCount = 7,
  ToastMessage? toast,
  bool isQueueOpen = false,
  Widget dockedQueue = const SampleDockedQueue(),
  bool isOffline = false,
  bool hasBell = true,
  bool hasNotifications = false,
  Set<int> covers = const {0},
  CoverStyle coverStyle = .asciiFullColor,
  bool motion = false,
  bool rains = false,
  Duration time = Duration.zero,
  Future<void> Function(Size window)? prepare,
  required void Function(Size window) expectDrawn,
}) async {
  final pictures = await approvedCovers(tester, covers);
  for (final window in windows) {
    await captureRenders(
      tester,
      page: page,
      state: name,
      widths: [window.width],
      height: window.height,
      textScales: [textScale],
      builder: (_) => ProviderScope(
        overrides: [
          ...overrides,
          ...playerOverrides(player ?? _nightDrive),
          ...topBarFakes(topBarSamples[isOffline ? 'offline' : 'online']!),
        ],
        child: CoverScope(
          covers: pictures,
          offline: TestOffline(isOffline),
          style: coverStyle,
          motion: motion,
          rains: rains,
          child: osmlApp(
            osmlThemes[theme]!,
            _UnderToast(
              toast,
              frame: (onHeight) => _SampleFrame(
                tab: tab,
                queueCount: queueCount,
                isQueueOpen: isQueueOpen,
                dockedQueue: dockedQueue,
                hasBell: hasBell,
                hasNotifications: hasNotifications,
                onBottomHeightChanged: onHeight,
                child: child,
              ),
            ),
          ),
        ),
      ),
      beforeCapture: (tester) async {
        await untilEveryPicture(tester);
        await prepare?.call(window);
        await runFor(tester, time);

        expect(tester.takeException(), isNull);
        expectDrawn(window);
      },
    );
  }
}

final _nightDrive = playerWith(
  coverArtId: 0,
  shuffleOn: true,
  repeatMode: .all,
);

/// Shows [toast], if any, over a frame, which is given what takes the height of
/// its bars.
class _UnderToast extends StatefulWidget {
  const _UnderToast(this.toast, {required this.frame});

  final ToastMessage? toast;
  final Widget Function(ValueChanged<double> onHeight) frame;

  @override
  State<_UnderToast> createState() => _UnderToastState();
}

class _UnderToastState extends State<_UnderToast> {
  final _area = PanelArea();
  double _frameHeight = 0;

  @override
  Widget build(BuildContext context) => Stack(
    children: [
      Positioned.fill(
        child: widget.frame((height) => setState(() => _frameHeight = height)),
      ),
      if (widget.toast case final message?)
        ShownToast(
          id: 1,
          message: message,
          area: _area,
          frameHeight: _frameHeight,
          onEnd: () {},
        ),
    ],
  );
}

/// The frame of the app around a page, with the sample content of the approved
/// pages.
class _SampleFrame extends StatelessWidget {
  const _SampleFrame({
    required this.tab,
    required this.queueCount,
    required this.isQueueOpen,
    required this.dockedQueue,
    required this.hasBell,
    required this.hasNotifications,
    required this.onBottomHeightChanged,
    required this.child,
  });

  final ShellTab tab;
  final int queueCount;
  final bool isQueueOpen;
  final Widget dockedQueue;
  final bool hasBell;
  final bool hasNotifications;
  final ValueChanged<double> onBottomHeightChanged;
  final Widget child;

  static void _ignore() {}

  @override
  Widget build(BuildContext context) => AppFrame(
    tab: tab,
    onSelectTab: (_) {},
    queueCount: queueCount,
    markLettering: 'aiden music',
    markLabel: 'Aiden Music',
    bell: hasNotifications
        ? const BellSection()
        : hasBell
        ? const SampleBell(count: 3)
        : null,
    banners: hasNotifications ? const BannerRegion() : null,
    shuffleButton: const ShuffleLibraryButton(),
    connection: const ConnectionText(),
    miniPlayer: (_, openPlayer) => MiniPlayerSection(onOpenPlayer: openPlayer),
    playerControls: (_, openPlayer) =>
        PlayerBarSection(onOpenPlayer: openPlayer),
    onOpenPlayer: _ignore,
    onPressNowPlaying: _ignore,
    onPressQueue: _ignore,
    isQueueOpen: isQueueOpen,
    dockedQueue: dockedQueue,
    onAskForQueue: _ignore,
    onQueuePlaceChanged: (_) {},
    onBottomHeightChanged: onBottomHeightChanged,
    child: child,
  );
}

/// The whole window, with a panel over the frame.
final _app = find.byType(WidgetsApp);

/// The places of the lines that read [text], from the top.
List<Rect> linesReading(WidgetTester tester, String text) => [
  for (final line in linesOf(tester, _app))
    if (line.text == text) line.rect,
];

/// Checks that each of [buttons], by its spoken name, has the middle and the
/// width that an approved page gives it. The place that takes a press may be
/// higher than its frame.
void expectButtonsAt(WidgetTester tester, Map<String, Rect> buttons) {
  final targets = targetsOf(tester, _app);
  for (final MapEntry(key: name, value: approved) in buttons.entries) {
    final places = [
      for (final target in targets)
        if (target.name == 'button $name')
          Rect.fromCenter(
            center: target.rect.center,
            width: target.rect.width,
            height: approved.height,
          ),
    ];
    expect(
      places,
      contains(
        rectMoreOrLessEquals(approved, epsilon: approvedLetterTolerance),
      ),
      reason: name,
    );
  }
}

/// Checks that a line that reads each of [texts] begins where an approved page
/// has it.
void expectTextsAt(WidgetTester tester, Map<String, Offset> texts) {
  for (final MapEntry(key: text, value: approved) in texts.entries) {
    expect(
      [for (final line in linesReading(tester, text)) line.topLeft],
      contains(
        offsetMoreOrLessEquals(approved, epsilon: approvedLetterTolerance),
      ),
      reason: text,
    );
  }
}
