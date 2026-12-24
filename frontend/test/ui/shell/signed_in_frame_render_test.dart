import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/navigation.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/scenarios/fakes/sample_library.dart';
import 'package:frontend/ui/browse/browse_pages.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/home/home_page.dart';
import 'package:frontend/ui/search_page.dart';
import 'package:frontend/ui/shell/app_frame.dart';
import 'package:frontend/ui/shell/detail_pages.dart';
import 'package:frontend/ui/shell/frame_tabs.dart';
import 'package:frontend/ui/widgets/mini_player.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../helpers/frame_parts.dart';
import '../../helpers/osml_themes.dart';
import '../../helpers/pump_app.dart';
import '../../helpers/render_capture.dart';
import '../design/buttons.dart' show buttonNamed;
import 'signed_in_stage.dart';

late SignedInStage _stage;

/// The old pages in the frame, with the song and the queue of the approved
/// pages.
void main() {
  _stage = SignedInStage();
  _renderTests();
}

/// Each root, and an album on top of Home.
const _pages = {
  'home': HomePage,
  'library': ArtistsBrowsePage,
  'search': SearchPage,
  'album': AlbumDetailPage,
};

void _renderTests() {
  for (final state in _pages.keys) {
    for (final theme in osmlThemes.keys) {
      for (final size in [phoneWindow, desktopWindow]) {
        testWidgets(
          '$state in the frame at ${size.width} px, $theme',
          (tester) => _draw(tester, state, theme, size),
        );
      }
    }
  }
}

Future<void> _draw(
  WidgetTester tester,
  String state,
  String theme,
  Size size,
) async {
  SharedPreferences.setMockInitialValues({'settings.theme': theme});
  await captureRenders(
    tester,
    page: 'signed_in_frame',
    state: '${state}_$theme',
    widths: [size.width],
    height: size.height,
    builder: (_) => _stage.app(),
    beforeCapture: (tester) async {
      await _bringTo(tester, state);
      expect(tester.takeException(), isNull);
      expect(find.byType(_pages[state]!), findsOneWidget);
      final frame = tester.element(find.byType(AppFrame));
      expect(OsmlTheme.of(frame), same(osmlThemes[theme]));
      size == phoneWindow ? _expectPhoneBars(tester) : _expectWideBars(tester);
      expect(frameTopBar, state == 'album' ? findsNothing : findsOneWidget);
    },
  );
  await teardownTree(tester);
}

Future<void> _bringTo(WidgetTester tester, String state) async {
  await tester.pumpAndSettle();
  _stage.harness.audio.showPlaying(sampleLibrary.playing, following: 7);
  switch (state) {
    case 'library':
      navigationOf(tester).selectTab(ShellTab.library);
    case 'search':
      navigationOf(tester).selectTab(ShellTab.search);
    case 'album':
      effectsOf(
        tester,
      ).open(const OpenAlbum(AlbumScope(artistId: 1, albumId: 10)));
  }
  await tester.pumpAndSettle();
}

/// The places are those of the approved pages.
void _expectPhoneBars(WidgetTester tester) {
  expect(
    tester.getRect(find.byType(FrameTabs)),
    const Rect.fromLTRB(0, 788, 390, 844),
  );
  expect(frameTab('Queue 7'), findsOneWidget);
  expect(tester.getRect(find.byType(MiniPlayer)).bottom, 788);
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
