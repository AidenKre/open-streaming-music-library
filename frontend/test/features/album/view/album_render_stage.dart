import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/album/album.dart';
import 'package:frontend/features/album/album_viewmodel.dart';
import 'package:frontend/features/player/player_viewmodel.dart';
import 'package:frontend/ui/shell/app_frame.dart';

import '../../../helpers/mouse.dart';
import '../../../helpers/osml_app.dart';
import '../../../helpers/osml_themes.dart';
import '../../../helpers/render_capture.dart';
import '../../../helpers/test_offline.dart';
import '../../../ui/common/cover_stage.dart'
    show CoverScope, approvedCovers, untilEveryPicture;
import '../../../ui/design/approved_places.dart' show approvedLetterTolerance;
import '../../../ui/design/motion_stage.dart' show runFor;
import '../../../ui/design/print_piece.dart' show linesOf, targetsOf;
import '../../../ui/shell/sample_frame.dart';
import '../../player/view/player_stage.dart' show playerOverrides, playerWith;
import '../../top_bar/fake_top_bar.dart';
import 'album_page_stage.dart';

/// Draws the page in the frame of the app, as the approved pages have it, in
/// each of [windows], as `album_<name>_<width>w_1x.png`. Once the covers are
/// there and [prepare] is done, [time] goes by and [expectDrawn] looks at it.
Future<void> drawAlbum(
  WidgetTester tester,
  AlbumState state, {
  required String name,
  List<Size> windows = const [compactWindow, wideWindow],
  String theme = 'dark',
  PlayerState? player,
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
      builder: (_) => ProviderScope(
        overrides: [
          ...albumFakes(state),
          ...playerOverrides(player ?? _nightDrive),
          ...topBarFakes(topBarSamples['online']!),
        ],
        child: CoverScope(
          covers: covers,
          offline: TestOffline(false),
          style: .asciiFullColor,
          motion: motion,
          child: osmlApp(
            osmlThemes[theme]!,
            AppFrameWithSamples(
              isQueueOpen: isQueueOpen,
              child: const AlbumPage(album: shownAlbum),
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
