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
import 'package:frontend/services/app_settings.dart';
import 'package:frontend/services/device_storage.dart';
import 'package:frontend/services/download_providers.dart';
import 'package:frontend/ui/design/choice_list.dart';
import 'package:frontend/ui/design/dialog.dart';
import 'package:frontend/ui/design/panel_route.dart';
import 'package:frontend/ui/shell/settings_rows.dart';

import '../../../helpers/app_fonts.dart';
import '../../../helpers/osml_themes.dart';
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
  _rowTests();
}

/// Opens the question over [page], and checks that its parts stand as on the
/// approved sheet.
Future<void> _draw(
  WidgetTester tester,
  Widget page,
  DownloadQualityPrompt prompt, {
  required String name,
  required ShellTab tab,
  String theme = 'dark',
  required List<Override> overrides,
}) => drawInSampleFrame(
  tester,
  page,
  page: 'download_quality',
  name: name,
  tab: tab,
  theme: theme,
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
  expectDrawn: (window) => _expectSheet(tester, window),
);

void _expectSheet(WidgetTester tester, Size window) {
  double middleOf(String text) => linesReading(tester, text).single.center.dy;
  final purpose = tester.getCenter(find.textContaining('For ').hitTestable());
  // On the approved sheet, from the middle of what the choice is for.
  final (first, last) = window == compactWindow ? (56.0, 272.0) : (57.5, 273.5);
  expect(middleOf('Original') - purpose.dy, closeTo(first, 2));
  expect(middleOf('128 kbps') - purpose.dy, closeTo(last, 2));

  final sheet = tester.getRect(find.byType(Dialog));
  final row = tester.getRect(find.byType(ChoiceList<String>));
  final margin = window == compactWindow ? 26.0 : 36.0;
  expect(row.left - sheet.left, moreOrLessEquals(margin));
  expect(sheet.right - row.right, moreOrLessEquals(margin));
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

/// The page of the approved pictures with the rows of the downloads that the
/// app makes, and the row between them that is not built yet.
Future<SettingsState> _pageWithRows({required bool isWide}) async {
  final page = SettingsHarness(
    settings: const AppSettings().withValue(Setting.downloadQuality, '192'),
    contributed: settingsRowsOverride,
    overrides: [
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
