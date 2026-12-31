// The page's own rows of Sync & storage, from what they are made of.
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/settings/settings_viewmodel.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/effects_queue.dart';
import 'package:frontend/models/app/navigation.dart';
import 'package:frontend/models/app/sync_line.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/services/history/history_diagnostics.dart';

import '../../../helpers/memory_cover_cache.dart';
import '../../../helpers/run_async_until.dart';
import '../settings_harness.dart';
import '../sync_and_storage_sources.dart';

const _refusal = 'The music folder on the server is gone.';
const _syncId = 'syncAndStorage.library';
const _coversId = 'syncAndStorage.covers';
const _historyId = 'syncAndStorage.history';

/// The page once the library sync has answered.
Future<SettingsHarness> _open(
  SyncAndStorageSources sources, {
  List<SettingsRow> others = const [],
}) async {
  final page = SettingsHarness(
    sync: sources,
    rows: {SettingsSection.syncAndStorage: others},
  );
  await page.container.read(trackSyncProvider.future);
  return page;
}

SettingsRowState _row(SettingsHarness page, String id) =>
    page.shownRows.singleWhere((row) => row.id == id);

void main() {
  _sectionTests();
  _syncTests();
  _coverTests();
  _coversAgainTests();
  _historyTests();
  _failedHistoryTests();
}

void _sectionTests() {
  test('the rows of other features follow History sync, and a search finds '
      'Library sync by what its button says', () async {
    final page = await _open(
      SyncAndStorageSources(),
      others: const [
        LinkRow(
          id: 'other',
          title: 'Notifications',
          destination: OpenDownloads(),
        ),
      ],
    );
    expect(page.state.sections.single.section, SettingsSection.syncAndStorage);
    expect(page.shownTitles, [
      'History sync',
      'Notifications',
      'Library sync',
      'Cover cache',
    ]);

    page.commands.search('sync now');
    expect(page.shownTitles, ['Library sync']);
  });

  test('a search finds Cover cache by what its button clears and by the room '
      'it takes', () async {
    final page = await _open(SyncAndStorageSources());

    for (final word in const [
      'clear',
      'clear cache',
      'space',
      'room',
      'size',
    ]) {
      page.commands.search(word);

      expect(page.shownTitles, ['Cover cache'], reason: word);
    }
  });
}

void _syncTests() {
  for (final (state, line, subtitle, control) in const [
    ('nothing to say', NoSyncLine(), null, ActionControl(label: 'Sync now')),
    (
      'a sync that runs',
      SyncingLine(),
      'Syncing your library…',
      ActionControl(label: 'Sync now', isRunning: true),
    ),
    (
      'a failure',
      SyncFailedLine(),
      null,
      ActionControl(label: 'Sync now', failure: "Couldn't sync your library."),
    ),
    (
      'a refusal',
      SyncRefusedLine(_refusal),
      null,
      ActionControl(label: 'Sync now', failure: _refusal),
    ),
    (
      'a restored server',
      ServerRestoredLine(),
      null,
      ActionControl(
        label: 'Sync now',
        lockedReason:
            "The server's library looks restored from an older backup. This "
            "device can't sync with it until it is reset.",
      ),
    ),
    (
      'restored listens',
      ListensRestoredLine(),
      null,
      ActionControl(label: 'Sync now'),
    ),
  ]) {
    test('Library sync with $state', () async {
      final page = await _open(SyncAndStorageSources(line: line));
      final row = _row(page, _syncId);
      expect((row.subtitle, row.control), (subtitle, control));
    });
  }

  test('offline Sync now is locked and starts nothing; online it is pressed '
      'once', () async {
    final sources = SyncAndStorageSources(offline: true);
    final page = await _open(sources);
    expect(
      page.controlOf(_syncId),
      const ActionControl(
        label: 'Sync now',
        lockedReason: 'Unavailable while offline',
      ),
    );
    page.commands.press(_syncId);
    expect(sources.library.userSyncs, isEmpty);

    sources.offline.set(false);
    page.commands
      ..press(_syncId)
      ..press(_syncId);
    expect(sources.library.userSyncs, hasLength(1));
    expect(
      page.controlOf(_syncId),
      const ActionControl(label: 'Sync now', isRunning: true),
    );
  });

  test('a locked action takes no press', () {
    var runs = 0;
    final page = SettingsHarness(
      rows: {
        SettingsSection.appearance: [
          ActionRow(
            id: 'locked',
            title: 'Locked',
            lockedReason: 'Not now',
            onPressed: () => runs++,
          ),
        ],
      },
    );
    page.commands.press('locked');
    expect(runs, 0);
  });
}

void _coverTests() {
  test('Cover cache shows its size once it is known, and Clear runs until the '
      'size is read again', () async {
    final sources = SyncAndStorageSources();
    final page = await _open(sources);
    final covers = sources.covers;
    expect(_row(page, _coversId).subtitle, 'Downloaded covers stay');
    expect(page.controlOf(_coversId), const ActionControl(label: 'Clear'));

    covers.sizes.single.complete(48300000);
    await covers.sizes.single.future;
    expect(
      page.controlOf(_coversId),
      const ActionControl(label: 'Clear', value: '48 MB'),
    );

    page.commands.press(_coversId);
    expect(
      page.controlOf(_coversId),
      const ActionControl(label: 'Clear', value: '48 MB', isRunning: true),
    );
    covers.clearings.single.completeError(StateError('no index yet'));
    await expectLater(covers.clearings.single.future, throwsStateError);
    covers.sizes.last.complete(1500000);
    await covers.sizes.last.future;
    expect(
      page.controlOf(_coversId),
      const ActionControl(
        label: 'Clear',
        value: '1.5 MB',
        failure: "Couldn't clear the cover cache.",
      ),
    );
  });

  test('without a disk cache there is no row for it', () async {
    final page = await _open(SyncAndStorageSources(hasCoverCache: false));
    expect(page.shownTitles, ['History sync', 'Library sync']);
  });
}

/// The ways to leave the Settings page open and to come back to it.
final _absences =
    <
      (
        String,
        void Function(NavigationCommands),
        void Function(NavigationCommands),
      )
    >[
      (
        'another tab',
        (navigation) => navigation.selectTab(ShellTab.library),
        (navigation) => navigation.selectTab(ShellTab.home),
      ),
      (
        'a page above it',
        (navigation) => navigation.open(const OpenDownloads()),
        (navigation) =>
            navigation.close(const OpenPage(ShellTab.home, 1, OpenDownloads())),
      ),
    ];

void _coversAgainTests() {
  for (final (name, leave, comeBack) in _absences) {
    test('after a Clear and new covers behind $name the page shows their size '
        'once it is back', () async {
      final covers = MemoryCoverCache();
      await covers.put('old', 4000000);
      final page = await _open(SyncAndStorageSources(diskCache: covers.cache));
      Future<void> shows(String size) => turnsUntil(
        () => (page.controlOf(_coversId) as ActionControl).value == size,
        reason: size,
      );
      final navigation = page.container.read(navigationCommandsProvider)
        ..open(const OpenSettings());
      await shows('4.0 MB');
      page.commands.press(_coversId);
      await shows('0 bytes');

      leave(navigation);
      // As the view does while the page is not in front.
      page.view.pause();
      await covers.put('new', 9000000);
      comeBack(navigation);
      page.view.resume();
      await shows('9.0 MB');
    });
  }

  test('a second Settings page on another tab shows the size of the covers '
      'that were stored since the first one read it', () async {
    final covers = MemoryCoverCache();
    await covers.put('old', 4000000);
    final page = await _open(SyncAndStorageSources(diskCache: covers.cache));
    String? size() => (page.controlOf(_coversId) as ActionControl).value;
    final navigation = page.container.read(navigationCommandsProvider)
      ..open(const OpenSettings());
    await turnsUntil(() => size() == '4.0 MB', reason: 'the first size');

    navigation.selectTab(ShellTab.library);
    // As the view does while the page is not in front.
    page.view.pause();
    await covers.put('new', 5000000);
    navigation.open(const OpenSettings());
    final shown = page.container.listen(settingsStateProvider, (_, _) {});
    await turnsUntil(() => size() == '9.0 MB', reason: 'the size by now');

    // A third one on the same tab as the second does too.
    navigation.open(const OpenDownloads());
    shown.pause();
    await covers.put('newer', 2000000);
    navigation.open(const OpenSettings());
    page.container.listen(settingsStateProvider, (_, _) {});
    await turnsUntil(() => size() == '11 MB', reason: 'the size at the third');
  });

  test('while the size is read again the row stays as it is, also with a '
      'failed Clear, and one that runs reads it itself', () async {
    final sources = SyncAndStorageSources();
    final page = await _open(sources);
    final covers = sources.covers;
    final navigation = page.container.read(navigationCommandsProvider)
      ..open(const OpenSettings());
    ActionControl row(String size, {bool isRunning = false}) => ActionControl(
      label: 'Clear',
      value: size,
      isRunning: isRunning,
      failure: isRunning ? null : "Couldn't clear the cover cache.",
    );
    Future<void> comeBack() async {
      navigation
        ..selectTab(ShellTab.library)
        ..selectTab(ShellTab.home);
      await page.container.pump();
    }

    page.commands.press(_coversId);
    covers.clearings.single.completeError(StateError('no index yet'));
    await expectLater(covers.clearings.single.future, throwsStateError);
    covers.sizes.last.complete(5000000);
    await covers.sizes.last.future;
    expect(page.controlOf(_coversId), row('5.0 MB'));

    await comeBack();
    expect(covers.sizes, hasLength(3));
    expect(page.controlOf(_coversId), row('5.0 MB'));
    covers.sizes.last.complete(6000000);
    await covers.sizes.last.future;
    expect(page.controlOf(_coversId), row('6.0 MB'));

    page.commands.press(_coversId);
    await comeBack();
    expect(covers.sizes, hasLength(3));
    expect(page.controlOf(_coversId), row('6.0 MB', isRunning: true));
  });
}

void _historyTests() {
  test('History sync has no line until its state is known, follows it, and '
      'Details opens its page', () async {
    final sources = SyncAndStorageSources();
    final page = await _open(sources);
    expect(
      _row(page, _historyId),
      const SettingsRowState(
        id: _historyId,
        title: 'History sync',
        control: LinkControl(label: 'Details'),
      ),
    );

    for (final (state, line) in const [
      (HistoryDiagnostics(), 'Up to date'),
      (HistoryDiagnostics(pending: 1), '1 event waiting to upload'),
    ]) {
      sources.history = state;
      await page.container.pump();
      expect(_row(page, _historyId).subtitle, line);
    }

    page.commands.press(_historyId);
    expect(
      page.container.read(effectsQueueProvider).single.effect,
      const DestinationEffect(OpenSyncDiagnostics()),
    );
  });
}

void _failedHistoryTests() {
  test('History sync says that a sync failed although events wait, but not '
      'while the device is offline', () async {
    for (final (offline, line) in const [
      (false, 'Last sync failed'),
      (true, '3 events waiting to upload'),
    ]) {
      final sources = SyncAndStorageSources(offline: offline);
      final page = await _open(sources);
      expect(_row(page, _historyId).subtitle, isNull);

      sources.history = const HistoryDiagnostics(pending: 3, lastError: 'boom');
      await page.container.pump();

      expect(_row(page, _historyId).subtitle, line);
    }
  });
}
