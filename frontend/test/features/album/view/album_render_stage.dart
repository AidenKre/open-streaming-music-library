import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/album/album.dart';
import 'package:frontend/features/album/album_viewmodel.dart';
import 'package:frontend/features/player/player_viewmodel.dart';
import 'package:frontend/models/app/toast_message.dart';

import '../../../helpers/mouse.dart';
import '../../../ui/shell/sample_app_frame.dart';
import 'album_page_stage.dart';

export '../../../ui/shell/sample_app_frame.dart'
    show expectButtonsAt, expectTextsAt, linesReading;

/// Draws the page as [drawInSampleFrame] does, as
/// `album_<name>_<width>w_<textScale>x.png`.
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
  bool isOffline = false,
  bool isQueueOpen = false,
  bool motion = false,
  Duration time = Duration.zero,
  Future<void> Function(Size window)? prepare,
  required void Function(Size window) expectDrawn,
}) => drawInSampleFrame(
  tester,
  const AlbumPage(album: shownAlbum),
  page: 'album',
  name: name,
  overrides: albumFakes(state),
  windows: windows,
  theme: theme,
  textScale: textScale,
  player: player,
  queueCount: queueCount,
  toast: toast,
  isOffline: isOffline,
  isQueueOpen: isQueueOpen,
  motion: motion,
  time: time,
  prepare: prepare,
  expectDrawn: expectDrawn,
);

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
