import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/app/destination_payloads.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/scenarios/fakes/item_menu_fakes.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/osml_themes.dart';
import '../../helpers/render_capture.dart';
import '../../helpers/test_container.dart';
import '../../ui/design/approved_places.dart';
import '../../ui/design/covered_page_sample.dart';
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

/// Where the letters of the lines begin on the approved wide pages. Those menus
/// have a row 'Select' of 44 pixels too, and the rows below it stand that much
/// lower there.
const _approvedInMenu = <String, Map<String, Offset>>{
  'track': {
    'Soft Moon': Offset(808, 224),
    'Play': Offset(852, 289),
    '+ Queue': Offset(852, 333),
    'Play next': Offset(1006, 333),
    'Go to album': Offset(852, 377),
    'Go to artist': Offset(852, 421),
    'Delete download': Offset(852, 465),
    'Get info': Offset(852, 509),
    'Convert': Offset(852, 553),
  },
  'album_partly': {
    'Long Division': Offset(480, 264),
    'The Quiet Engines · 2021 · 11 tracks': Offset(480, 284),
    'Play': Offset(524, 329),
    'Shuffle': Offset(524, 373),
    '+ Queue': Offset(524, 417),
    'Play next': Offset(678, 417),
    'Download': Offset(524, 461),
    'Delete downloads': Offset(524, 505),
    'Go to artist': Offset(524, 549),
  },
  'artist': {
    'Mira Velde': Offset(268, 210),
    'Artist · 5 albums · 7 singles · 56 tracks': Offset(268, 230),
    'Play': Offset(312, 275),
    'Shuffle': Offset(312, 319),
    '+ Queue': Offset(312, 363),
    'Play next': Offset(466, 363),
    'Download': Offset(312, 407),
    'Delete downloads': Offset(312, 451),
  },
};

/// The same on the approved compact pages. A sheet stands on the tabs, so each
/// row that is not in it takes the rows above down by 44 pixels: 'Select', and
/// for an album and an artist 'Get info' and 'Convert'. The tabs are 2 pixels
/// lower here.
const _approvedInSheet = <String, Map<String, Offset>>{
  'track': {
    'Soft Moon': Offset(84, 406),
    'Mira Velde · Salt and Signal': Offset(84, 426),
    'Play': Offset(70, 479),
    '+ Queue': Offset(70, 523),
    'Play next': Offset(244, 523),
    'Go to album': Offset(70, 567),
    'Go to artist': Offset(70, 611),
    'Delete download': Offset(70, 655),
    'Get info': Offset(70, 699),
    'Convert': Offset(70, 743),
  },
  'album_partly': {
    'Long Division': Offset(84, 450),
    'The Quiet Engines · 2021': Offset(84, 470),
    'Play': Offset(70, 523),
    'Shuffle': Offset(70, 567),
    '+ Queue': Offset(70, 611),
    'Play next': Offset(244, 611),
    'Download': Offset(70, 655),
    'Delete downloads': Offset(70, 699),
    'Go to artist': Offset(70, 743),
  },
  'artist': {
    'Mira Velde': Offset(84, 494),
    'Play': Offset(70, 567),
    'Shuffle': Offset(70, 611),
    '+ Queue': Offset(70, 655),
    'Download': Offset(70, 699),
    'Delete downloads': Offset(70, 743),
  },
};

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
      page: switch (name) {
        'album_partly' || 'artist' when !isAnchored => albumsOnCompact,
        _ => null,
      },
      cover: sampleCover(),
    ),
    beforeCapture: (tester) async {
      await stage.openSample(sample, isAnchored: isAnchored);

      expect(tester.takeException(), isNull, reason: name);
      if (tester.platformDispatcher.textScaleFactor != 1) return;
      final approved = isAnchored ? _approvedInMenu : _approvedInSheet;
      _expectAsApproved(tester, approved[name] ?? const {}, reason: name);
    },
  );
}

void _menuRenders(String theme) {
  for (final isAnchored in [true, false]) {
    testWidgets('the menus of every kind of item, each '
        '${isAnchored ? 'at its row' : 'as a sheet'}, in the $theme theme', (
      tester,
    ) async {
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
    for (final window in [compactWindow, wideWindow]) {
      final app = ItemMenuApp(
        tester,
        testContainer(offline: false, overrides: ScenarioItems().overrides),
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
