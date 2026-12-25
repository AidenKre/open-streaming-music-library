import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/album/album.dart';
import 'package:frontend/features/album/album_viewmodel.dart';
import 'package:frontend/features/player/player.dart';
import 'package:frontend/features/player/player_viewmodel.dart';
import 'package:frontend/features/top_bar/top_bar.dart';
import 'package:frontend/models/app/toast_message.dart';
import 'package:frontend/ui/shell/app_frame.dart';
import 'package:frontend/ui/shell/shown_toast.dart';

import '../../../helpers/mouse.dart';
import '../../../helpers/osml_app.dart';
import '../../../helpers/osml_themes.dart';
import '../../../helpers/render_capture.dart';
import '../../../helpers/sample_bell.dart';
import '../../../helpers/test_offline.dart';
import '../../../ui/common/cover_stage.dart'
    show CoverScope, approvedCovers, untilEveryPicture;
import '../../../ui/design/approved_places.dart' show approvedLetterTolerance;
import '../../../ui/design/motion_stage.dart' show runFor;
import '../../../ui/design/print_piece.dart' show linesOf, targetsOf;
import '../../../ui/shell/app_frame_wide_samples.dart' show SampleDockedQueue;
import '../../player/view/player_stage.dart' show playerOverrides, playerWith;
import '../../top_bar/fake_top_bar.dart';
import 'album_page_stage.dart';

/// Draws the page in the frame of the app, as the approved pages have it, in
/// each of [windows], as `album_<name>_<width>w_<textScale>x.png`. Once the
/// covers are there and [prepare] is done, [time] goes by and [expectDrawn]
/// looks at it. [toast] is shown over the frame where the app shows one, and
/// [connection] names the sample of the top bar.
Future<void> drawAlbum(
  WidgetTester tester,
  AlbumState state, {
  required String name,
  List<Size> windows = const [compactWindow, wideWindow],
  String theme = 'dark',
  double textScale = 1,
  PlayerState? player,
  int queueCount = 7,
  ToastMessage? toast,
  String connection = 'online',
  bool isQueueOpen = false,
  bool motion = false,
  Duration time = Duration.zero,
  Future<void> Function(Size window)? prepare,
  required void Function(Size window) expectDrawn,
}) async {
  final covers = await approvedCovers(tester, {0});
  for (final window in windows) {
    await captureRenders(
      tester,
      page: 'album',
      state: name,
      widths: [window.width],
      height: window.height,
      textScales: [textScale],
      builder: (_) => ProviderScope(
        overrides: [
          ...albumFakes(state),
          ...playerOverrides(player ?? _nightDrive),
          ...topBarFakes(topBarSamples[connection]!),
        ],
        child: CoverScope(
          covers: covers,
          offline: TestOffline(false),
          style: .asciiFullColor,
          motion: motion,
          child: osmlApp(
            osmlThemes[theme]!,
            _UnderToast(
              toast,
              frame: (onHeight) => _Frame(
                isQueueOpen: isQueueOpen,
                queueCount: queueCount,
                onBottomHeightChanged: onHeight,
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
          frameHeight: _frameHeight,
          onEnd: () {},
        ),
    ],
  );
}

/// The frame of the app around the page, with the sample content of the
/// approved pages.
class _Frame extends StatelessWidget {
  const _Frame({
    required this.isQueueOpen,
    required this.queueCount,
    required this.onBottomHeightChanged,
  });

  final bool isQueueOpen;
  final int queueCount;
  final ValueChanged<double> onBottomHeightChanged;

  static void _ignore() {}

  @override
  Widget build(BuildContext context) => AppFrame(
    tab: .library,
    onSelectTab: (_) {},
    queueCount: queueCount,
    markLettering: 'aiden music',
    markLabel: 'Aiden Music',
    bell: const SampleBell(count: 3),
    shuffleButton: const ShuffleLibraryButton(),
    connection: const ConnectionText(),
    miniPlayer: (_, openPlayer) => MiniPlayerSection(onOpenPlayer: openPlayer),
    playerControls: (_, openPlayer) =>
        PlayerBarSection(onOpenPlayer: openPlayer),
    onOpenPlayer: _ignore,
    onPressNowPlaying: _ignore,
    onPressQueue: _ignore,
    isQueueOpen: isQueueOpen,
    dockedQueue: const SampleDockedQueue(),
    onAskForQueue: _ignore,
    onQueuePlaceChanged: (_) {},
    onBottomHeightChanged: onBottomHeightChanged,
    child: const AlbumPage(album: shownAlbum),
  );
}

/// Scrolls until the slim head has just come: the title of the album in small
/// letters at the top. The bar of select mode has the same line at the bottom.
Future<void> scrollToSlimHead(WidgetTester tester) async {
  for (var offset = 380.0; offset <= 700; offset += 4) {
    await scrollAlbumTo(tester, offset);
    final titles = linesReading(tester, 'Salt and Signal');
    if (titles.any((line) => line.top < 60)) return;
  }
  fail('The slim head has not come.');
}

/// Puts a mouse over the row of the track [id], until the end of the test.
Future<void> hoverAlbumRow(WidgetTester tester, String id) async {
  final mouse = await mouseAt(tester, tester.getCenter(albumRowOf(id)));
  addTearDown(mouse.removePointer);
  await tester.pump();
}

final _app = find.byType(AppFrame);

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
