import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/album/album.dart';
import 'package:frontend/features/player/player.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/navigation.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/scenarios/fakes/sample_library.dart';
import 'package:frontend/ui/browse/browse_pages.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/home/home_page.dart';
import 'package:frontend/ui/search_page.dart';
import 'package:frontend/ui/shell/app_frame.dart';
import 'package:frontend/ui/shell/frame_tabs.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../helpers/frame_parts.dart';
import '../../helpers/osml_themes.dart';
import '../../helpers/pump_app.dart';
import '../../helpers/render_capture.dart';
import '../../helpers/signed_in_app.dart';
import '../design/buttons.dart' show buttonNamed;
import 'frame_rain.dart';
import 'signed_in_stage.dart';

late SignedInStage _stage;

/// The old pages and that of an album in the frame, over its ground and its
/// rain, with the song and the queue of the approved pages.
void main() {
  _stage = SignedInStage();
  _renderTests();
}

/// Each root, and an album on top of Home.
enum _Shown {
  home(HomePage),
  library(ArtistsBrowsePage),
  search(SearchPage),
  album(AlbumPage);

  const _Shown(this.page);

  final Type page;
}

void _renderTests() {
  for (final shown in _Shown.values) {
    for (final theme in osmlThemes.keys) {
      for (final size in [phoneWindow, desktopWindow]) {
        testWidgets(
          '${shown.name} in the frame at ${size.width} px, $theme',
          (tester) => _draw(tester, shown, theme, size),
        );
      }
    }
  }
}

Future<void> _draw(
  WidgetTester tester,
  _Shown shown,
  String theme,
  Size size,
) async {
  SharedPreferences.setMockInitialValues({'settings.theme': theme});
  await captureRenders(
    tester,
    page: 'signed_in_frame',
    state: '${shown.name}_$theme',
    widths: [size.width],
    height: size.height,
    builder: (_) => _stage.app(
      home: signedInApp(markLettering: 'aiden music', markLabel: 'Aiden Music'),
    ),
    beforeCapture: (tester) async {
      await _bringTo(tester, shown);
      expect(tester.takeException(), isNull);
      expect(find.byType(shown.page), findsOneWidget);
      final frame = tester.element(find.byType(AppFrame));
      expect(OsmlTheme.of(frame), same(osmlThemes[theme]));
      size == phoneWindow ? _expectPhoneBars(tester) : _expectWideBars(tester);
      // The page of an album has a first line of its own on a phone.
      expect(
        frameTopBar,
        shown == .album && size == phoneWindow ? findsNothing : findsOneWidget,
      );
      expect(tester.getRect(frameGround), Offset.zero & size);
      expect(isRaining(tester), isTrue);
    },
  );
  await teardownTree(tester);
}

Future<void> _bringTo(WidgetTester tester, _Shown shown) async {
  await tester.pumpAndSettle();
  switch (shown) {
    case .home:
      break;
    case .library:
      navigationOf(tester).selectTab(ShellTab.library);
    case .search:
      navigationOf(tester).selectTab(ShellTab.search);
    case .album:
      effectsOf(
        tester,
      ).open(const OpenAlbum(AlbumScope(artistId: 1, albumId: 10)));
  }
  await tester.pumpAndSettle();
  // Last, because the bars beside the title of what plays never come to rest.
  _stage.harness.audio.showPlaying(sampleLibrary.playing, following: 7);
  await tester.pump();
  await tester.pump(const Duration(seconds: 1));
}

/// The places are those of the approved pages.
void _expectPhoneBars(WidgetTester tester) {
  expect(
    tester.getRect(find.byType(FrameTabs)),
    const Rect.fromLTRB(0, 788, 390, 844),
  );
  expect(frameTab('Queue 7'), findsOneWidget);
  expect(tester.getRect(find.byType(MiniPlayerSection)).bottom, 788);
}

void _expectWideBars(WidgetTester tester) {
  for (final (label, left, right) in const [
    ('Now playing', 912, 1076),
    ('Queue 7', 1090, 1216),
  ]) {
    final button = tester.getRect(buttonNamed(label));
    expect(button.left, closeTo(left, 1), reason: label);
    expect(button.right, closeTo(right, 1), reason: label);
    expect(button.center.dy, closeTo(769, 1), reason: label);
  }
  expect(find.text('Night Drive'), findsOneWidget);
}
