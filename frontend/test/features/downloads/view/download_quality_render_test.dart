import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/album/album.dart';
import 'package:frontend/features/downloads/downloads.dart';
import 'package:frontend/features/downloads/downloads_viewmodel.dart';
import 'package:frontend/features/settings/settings.dart';
import 'package:frontend/features/settings/settings_viewmodel.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/navigation.dart';
import 'package:frontend/services/activity/activity_registration.dart';
import 'package:frontend/services/app_settings.dart';
import 'package:frontend/services/device_storage.dart';
import 'package:frontend/services/download_providers.dart';
import 'package:frontend/ui/design/choice_list.dart';
import 'package:frontend/ui/design/panel_route.dart';
import 'package:frontend/ui/design/pressable.dart';
import 'package:frontend/ui/design/torn_sheet.dart';
import 'package:frontend/ui/shell/settings_rows.dart';

import '../../../helpers/app_fonts.dart';
import '../../../helpers/osml_themes.dart';
import '../../../ui/design/buttons.dart' show buttonNamed;
import '../../../ui/shell/sample_app_frame.dart';
import '../../album/view/album_page_stage.dart'
    show albumFakes, albumState, shownAlbum;
import '../../settings/settings_harness.dart';
import '../../settings/view/settings_page_stage.dart' hide settingsRow;
import '../../settings/view/settings_samples.dart';
import 'changed_downloads_samples.dart' show approvedUsage, approvedVolumeBytes;
import 'download_quality_samples.dart';

/// The question for a quality over the pages that it is asked from, and the row
/// of Settings that asks for the default.
void main() {
  setUpAll(loadAppFonts);

  _onceTests();
  _defaultTests();
  _largeTextTests();
  _rowTests();
}

/// Opens the question over [page], and has [expectDrawn] look at it. Unless a
/// test says otherwise, that checks that its parts stand as on the approved
/// sheet.
Future<void> _draw(
  WidgetTester tester,
  Widget page,
  DownloadQualityPrompt prompt, {
  required String name,
  required ShellTab tab,
  String theme = 'dark',
  double textScale = 1,
  required List<Override> overrides,
  void Function(WidgetTester tester, Size window) expectDrawn = _expectSheet,
}) => drawInSampleFrame(
  tester,
  page,
  page: 'download_quality',
  name: name,
  tab: tab,
  theme: theme,
  textScale: textScale,
  overrides: [...overrides, ...qualityFakes(prompt)],
  prepare: (_) async {
    unawaited(
      showPanel<void>(
        tester.element(find.byWidget(page)),
        builder: (_) => const DownloadQualityDialog(),
      ),
    );
    await tester.pumpAndSettle();
  },
  expectDrawn: (window) => expectDrawn(tester, window),
);

void _expectSheet(WidgetTester tester, Size window) {
  final paper = tester.getRect(find.byType(TornSheet));
  Rect onPaper(Finder part) =>
      tester.getRect(part).shift(Offset.zero - paper.topLeft);
  Matcher at(Rect place) => rectMoreOrLessEquals(place, epsilon: 1);

  // Everything from the top left corner of the approved sheet.
  final isCompact = window == compactWindow;
  final (:size, :name, :nameWidth, :purpose, :firstRow, :cancel) = isCompact
      ? (
          size: const Size(342, 480),
          name: 47.0,
          nameWidth: 199.0,
          purpose: 94.0,
          firstRow: const Rect.fromLTWH(26, 134, 290, 48),
          cancel: const Rect.fromLTWH(91, 412, 160, 48),
        )
      : (
          size: const Size(420, 494),
          name: 52.0,
          nameWidth: 256.0,
          purpose: 103.5,
          firstRow: const Rect.fromLTWH(36, 146, 348, 48),
          cancel: const Rect.fromLTWH(105, 424, 210, 48),
        );
  expect(paper.left, closeTo(isCompact ? 16 : 430, 0.1));
  expect(paper.width, closeTo(size.width, 0.1));
  expect(paper.height, closeTo(size.height, 1.5));

  final title = linesReading(tester, 'DOWNLOAD QUALITY').single;
  expect(title.center.dy - paper.top, closeTo(name, 2));
  expect(title.width, closeTo(nameWidth, 1));
  final whatFor = find.textContaining('For ').hitTestable();
  expect(onPaper(whatFor).center.dy, closeTo(purpose, 2));

  for (final (index, title) in const [
    'Original',
    '320 kbps',
    '256 kbps',
    '192 kbps',
    '128 kbps',
  ].indexed) {
    final row = find.descendant(
      of: find.byType(ChoiceList<String>),
      matching: find.ancestor(
        of: find.text(title),
        matching: find.byType(Pressable),
      ),
    );
    expect(
      onPaper(row),
      at(firstRow.translate(0, 54.0 * index)),
      reason: title,
    );
  }
  expect(onPaper(buttonNamed('Cancel')), at(cancel));
}

List<Override> _openedSettings(SettingsState state) => [
  ...settingsFakes(state),
  navigationProvider.overrideWithBuild(
    (_, _) => const NavigationState(
      tab: .home,
      stacks: {
        .home: [OpenSettings()],
      },
    ),
  ),
];

void _onceTests() {
  for (final theme in osmlThemes.keys) {
    testWidgets('the quality of one download is asked for over its album, in '
        'the $theme theme', (tester) async {
      await _draw(
        tester,
        const AlbumPage(album: shownAlbum),
        approvedOnce,
        name: 'once_$theme',
        tab: .library,
        theme: theme,
        overrides: albumFakes(albumState()),
      );
    });
  }
}

void _defaultTests() {
  for (final theme in osmlThemes.keys) {
    testWidgets('the default is asked for over Settings, in the $theme '
        'theme', (tester) async {
      await _draw(
        tester,
        openSettings(),
        approvedDefault,
        name: 'default_$theme',
        tab: .home,
        theme: theme,
        overrides: _openedSettings(approvedSettings(isWide: true)),
      );
    });
  }
}

void _largeTextTests() {
  testWidgets('with the text at 130% the sheet keeps its width and its title '
      'one line, and the last quality and Cancel stay in view', (tester) async {
    await _draw(
      tester,
      const AlbumPage(album: shownAlbum),
      approvedOnce,
      name: 'once_dark',
      tab: .library,
      textScale: 1.3,
      overrides: albumFakes(albumState()),
      expectDrawn: (tester, window) {
        final paper = tester.getRect(find.byType(TornSheet));
        expect(paper.width, closeTo(window == compactWindow ? 342 : 420, 0.1));
        expect(linesReading(tester, 'DOWNLOAD QUALITY'), hasLength(1));
        expect(find.text('128 kbps').hitTestable(), findsOneWidget);
        final lined = paper.deflate(13);
        final cancel = tester.getRect(buttonNamed('Cancel').hitTestable());
        expect(lined.expandToInclude(cancel), lined);
      },
    );
  });
}

/// The page of the approved pictures with the rows of the downloads that the
/// app makes, and the row between them that is not built yet.
Future<SettingsState> _pageWithRows({required bool isWide}) async {
  final page = SettingsHarness(
    settings: const AppSettings().withValue(Setting.downloadQuality, '192'),
    contributed: settingsRowsOverride,
    overrides: [
      activitySourcesProvider.overrideWithValue(const []),
      downloadedStatsProvider.overrideWith((_) => Stream.value(approvedUsage)),
      downloadsVolumeBytesProvider.overrideWith((_) => approvedVolumeBytes),
    ],
  );
  await page.load();
  await page.container.read(downloadedStatsProvider.future);
  await page.container.pump();
  final [quality, usage] = page.state.sections
      .singleWhere((it) => it.section == SettingsSection.downloads)
      .rows;
  return settingsState({
    for (final SettingsSectionState(:section, :rows) in approvedSettings(
      isWide: isWide,
    ).sections)
      section: section == .downloads ? [quality, rows[1], usage] : rows,
  });
}

void _rowTests() {
  for (final (theme, window, isQueueOpen) in [
    for (final theme in osmlThemes.keys) ...[
      (theme, compactWindow, false),
      (theme, wideWindow, false),
    ],
    ('dark', wideWindow, true),
  ]) {
    final isWide = window == wideWindow;
    final place = isQueueOpen ? 'beside the queue' : '${window.width} px';
    testWidgets('the row of the quality stands where the approved page has it, '
        '$place, in the $theme theme', (tester) async {
      final state = await tester.runAsync(() => _pageWithRows(isWide: isWide));
      await drawInSampleFrame(
        tester,
        openSettings(),
        page: 'settings_quality',
        name: isQueueOpen ? '${theme}_docked' : theme,
        tab: .home,
        theme: theme,
        windows: [window],
        isQueueOpen: isQueueOpen,
        overrides: _openedSettings(state!),
        expectDrawn: (_) {
          expectTextsAt(tester, {
            'Download quality': isWide
                ? const Offset(308, 216)
                : const Offset(20, 300),
            if (isWide)
              '192 kbps  ·  for new downloads only': const Offset(308, 237)
            else
              '192 kbps · new downloads only': const Offset(20, 321),
          });
          expectButtonsAt(tester, {
            'Change Download quality': switch ((isWide, isQueueOpen)) {
              (false, _) => const Rect.fromLTWH(293, 298, 81, 44),
              (true, false) => const Rect.fromLTWH(628, 214, 118, 44),
              (true, true) => const Rect.fromLTWH(698, 214, 118, 44),
            },
          });
        },
      );
    });
  }
}
