import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/settings/settings.dart';
import 'package:frontend/features/settings/settings_viewmodel.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/navigation.dart';
import 'package:frontend/models/app/sync_line.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/services/history/history_diagnostics.dart';

import '../../../helpers/app_fonts.dart';
import '../../../ui/shell/sample_app_frame.dart';
import '../settings_harness.dart';
import '../sync_and_storage_sources.dart';
import 'settings_page_stage.dart';
import 'settings_samples.dart';

/// Sync & storage as the app makes it, among the sample content of the approved
/// pages.
void main() {
  setUpAll(loadAppFonts);

  _idleTests();
  _stateTests();
}

const _notifications = LinkRow(
  id: 'notifications',
  title: 'Notifications',
  subtitle: '3 need your attention',
  destination: OpenDownloads(),
);

/// The page of the approved pictures with the rows that [sources] make. The
/// covers take [coverBytes], which is not read yet when null.
Future<SettingsState> _pageOf(
  SyncAndStorageSources sources, {
  required bool isWide,
  required int? coverBytes,
}) async {
  final page = SettingsHarness(
    sync: sources,
    rows: const {
      SettingsSection.syncAndStorage: [_notifications],
    },
  );
  await page.container.read(trackSyncProvider.future);
  expect(page.state.sections, hasLength(1));
  if (coverBytes != null) {
    sources.covers.sizes.single.complete(coverBytes);
    await sources.covers.sizes.single.future;
  }
  await page.container.pump();
  return settingsState({
    for (final SettingsSectionState(:section, :rows) in approvedSettings(
      isWide: isWide,
    ).sections)
      section: section == .syncAndStorage
          ? page.state.sections.single.rows
          : rows,
  });
}

Future<void> _draw(
  WidgetTester tester,
  SyncAndStorageSources sources, {
  required String name,
  required bool isWide,
  String theme = 'dark',
  bool isQueueOpen = false,
  int? coverBytes = 48300000,
  required void Function() expectDrawn,
}) async {
  final state = await tester.runAsync(
    () => _pageOf(sources, isWide: isWide, coverBytes: coverBytes),
  );
  await drawInSampleFrame(
    tester,
    openSettings(),
    page: 'settings_sync',
    name: name,
    tab: .home,
    overrides: [
      ...settingsFakes(state!),
      navigationProvider.overrideWithBuild(
        (_, _) => const NavigationState(
          tab: .home,
          stacks: {
            .home: [OpenSettings()],
          },
        ),
      ),
    ],
    windows: [isWide ? wideWindow : compactWindow],
    theme: theme,
    isQueueOpen: isQueueOpen,
    prepare: (_) async {
      if (!isWide || isQueueOpen) await pressSection(tester, .syncAndStorage);
    },
    expectDrawn: (_) => expectDrawn(),
  );
}

const _upToDate = HistoryDiagnostics();

void _idleTests() {
  for (final theme in const ['dark', 'light']) {
    testWidgets('on a wide layout the drawn rows keep their places above the '
        'two others, in the $theme theme', (tester) async {
      await _draw(
        tester,
        SyncAndStorageSources(history: _upToDate),
        name: 'idle_$theme',
        isWide: true,
        theme: theme,
        expectDrawn: () {
          expectTextsAt(tester, const {
            'SYNC & STORAGE': Offset(798, 234),
            'History sync': Offset(800, 270),
            'Up to date': Offset(800, 291),
            'Notifications': Offset(800, 324),
            'Library sync': Offset(800, 378),
            'Cover cache': Offset(800, 432),
          });
          expectButtonsAt(tester, const {
            'Details History sync': Rect.fromLTWH(1150, 268, 90, 44),
            'Sync now Library sync': Rect.fromLTWH(1122, 376, 118, 44),
            'Clear Cover cache': Rect.fromLTWH(1122, 430, 118, 44),
          });
          expect(
            linesReading(tester, '48 MB  ·  Downloaded covers are kept'),
            hasLength(1),
          );
        },
      );
    });

    testWidgets('on a phone the rows stand below one another, in the $theme '
        'theme', (tester) async {
      await _draw(
        tester,
        SyncAndStorageSources(history: _upToDate),
        name: 'idle_$theme',
        isWide: false,
        theme: theme,
        expectDrawn: () {
          expect(markedSections(tester), ['Sync & storage']);
          final [history, sync, covers] = [
            for (final title in const [
              'History sync',
              'Library sync',
              'Cover cache',
            ])
              linesReading(tester, title).single,
          ];
          expect(sync.top - history.top, closeTo(108, 0.1));
          expect(covers.top - sync.top, closeTo(54, 0.1));
        },
      );
    });
  }

  testWidgets('beside the docked queue', (tester) async {
    await _draw(
      tester,
      SyncAndStorageSources(history: _upToDate),
      name: 'idle_docked',
      isWide: true,
      isQueueOpen: true,
      expectDrawn: () =>
          expect(find.bySemanticsLabel('Clear Cover cache'), findsOneWidget),
    );
  });
}

void _stateTests() {
  for (final (name, line, isOffline, coverBytes, text) in const [
    ('syncing', SyncingLine(), false, 48300000, SyncingLine.sentence),
    ('failed', SyncFailedLine(), false, 48300000, SyncFailedLine.sentence),
    (
      'refused',
      SyncRefusedLine(
        "This account's music folder on the server is not usable.",
      ),
      false,
      48300000,
      "This account's music folder on the server is not usable.",
    ),
    (
      'restored',
      ServerRestoredLine(),
      false,
      48300000,
      ServerRestoredLine.sentence,
    ),
    ('offline', NoSyncLine(), true, 48300000, 'Unavailable while offline'),
    ('unknown', NoSyncLine(), false, null, 'Downloaded covers are kept'),
  ]) {
    for (final isWide in const [false, true]) {
      testWidgets('$name, ${isWide ? 'wide' : 'on a phone'}', (tester) async {
        await _draw(
          tester,
          SyncAndStorageSources(
            line: line,
            offline: isOffline,
            // Nothing of the device is read yet.
            history: coverBytes == null ? null : _upToDate,
          ),
          name: name,
          isWide: isWide,
          coverBytes: coverBytes,
          expectDrawn: () {
            expect(find.text(text).hitTestable(), findsOneWidget);
            expect(
              find.text('Up to date'),
              coverBytes == null ? findsNothing : findsOneWidget,
            );
          },
        );
      });
    }
  }
}
