import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/app/destination_payloads.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/scenarios/fakes/item_menu_fakes.dart';
import 'package:frontend/services/settings_service.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/osml_themes.dart';
import '../../helpers/reduced_motion.dart';
import '../../helpers/render_capture.dart';
import '../../helpers/test_container.dart';
import '../../ui/design/approved_places.dart';
import '../../ui/design/panel_stage.dart';
import '../../ui/design/sample_pictures.dart';
import 'item_menu_samples.dart';
import 'item_menu_stage.dart';

void main() {
  setUpAll(loadAppFonts);

  for (final theme in osmlThemes.keys) {
    _menuRenders(theme);
    _questionRender(theme);
  }
}

void _expectAsApproved(
  WidgetTester tester,
  Map<String, Offset> places, {
  required String reason,
}) {
  for (final MapEntry(key: words, value: at) in places.entries) {
    expect(
      tester.getTopLeft(find.text(words)),
      within(distance: approvedLetterTolerance, from: at),
      reason: '$reason: $words',
    );
  }
}

Future<void> _renderSample(
  WidgetTester tester,
  String name, {
  required bool isAnchored,
  required String theme,
}) async {
  final stage = ItemMenuStage(tester);
  final sample = menuSamples[name]!;
  final window = isAnchored ? wideWindow : compactWindow;
  await captureRenders(
    tester,
    page: 'item_menu_$theme',
    state: '${name}_${isAnchored ? 'anchored' : 'sheet'}',
    widths: [window.width],
    height: window.height,
    textScales: const [1, 1.3],
    builder: (_) => stage.build(
      window: window,
      tokens: osmlThemes[theme]!,
      page: isAnchored ? null : sample.pageBehindSheet,
      cover: sampleCover(),
    ),
    beforeCapture: (tester) async {
      await stage.openSample(sample, isAnchored: isAnchored);

      expect(tester.takeException(), isNull, reason: name);
      if (tester.platformDispatcher.textScaleFactor != 1) return;
      final approved = isAnchored
          ? sample.approvedInMenu
          : sample.approvedInSheet;
      if (approved != null) _expectAsApproved(tester, approved, reason: name);
    },
  );
}

void _menuRenders(String theme) {
  for (final isAnchored in [true, false]) {
    testWidgets('the menus of every kind of item, each '
        '${isAnchored ? 'at its row' : 'as a sheet'}, in the $theme theme', (
      tester,
    ) async {
      reduceMotion(tester);
      for (final name in menuSamples.keys) {
        await _renderSample(tester, name, isAnchored: isAnchored, theme: theme);
      }
    });
  }
}

/// The album 'Paper Hearts', of which 3 tracks are on the device.
const _album = LibraryItemSubject(AlbumScope(artistId: 1, albumId: 2));

void _questionRender(String theme) {
  testWidgets('the question before downloads are deleted, in the $theme '
      'theme', (tester) async {
    reduceMotion(tester);
    for (final window in [compactWindow, wideWindow]) {
      final app = ItemMenuApp(
        tester,
        testContainer(
          offline: false,
          settings: const AppSettings(),
          overrides: ScenarioItems().overrides,
        ),
      );
      await captureRenders(
        tester,
        page: 'item_menu_$theme',
        state: 'question',
        widths: [window.width],
        height: window.height,
        builder: (_) => app.build(
          window: window,
          tokens: osmlThemes[theme]!,
          cover: sampleCover(),
        ),
        beforeCapture: (tester) async {
          await app.openMenuOf(_album);
          await tester.pumpAndSettle();
          await tester.tap(find.text('Delete downloads'));
          await tester.pumpAndSettle();

          expect(tester.takeException(), isNull);
          expect(app.showsMenu, isFalse);
          expect(spokenOnOpening(), 'Delete 3 downloads?');
        },
      );
    }
  });
}
