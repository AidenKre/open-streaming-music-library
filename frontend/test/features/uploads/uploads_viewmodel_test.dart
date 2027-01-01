import 'dart:async';
import 'dart:ui' show AppLifecycleState;

import 'package:drift/drift.dart' show Variable;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/app/navigation.dart';
import 'package:frontend/models/upload_filter.dart';
import 'package:frontend/models/upload_group.dart';
import 'package:frontend/providers/providers.dart'
    show serverBindingRepositoryProvider;
import 'package:frontend/services/app_lifecycle_service.dart';
import 'package:frontend/services/uploads/upload_intent_store.dart';
import 'package:frontend/services/uploads/upload_item_rules.dart';
import 'package:frontend/services/uploads/upload_manager.dart';
import 'package:frontend/services/uploads/uploads_overview.dart';
import 'package:frontend/services/uploads/uploads_overview_provider.dart';
import 'package:frontend/services/uploads/uploads_visibility.dart';
import 'package:riverpod/misc.dart' show ProviderListenable;

import '../../helpers/activity_fakes.dart';
import '../../helpers/devices.dart';
import '../../helpers/run_async_until.dart';
import '../../helpers/seed_intents.dart';
import '../../helpers/server_binding.dart';
import '../../helpers/short_timers.dart';
import 'uploads_harness.dart';

void main() {
  _chipTests();
  _listTests();
  _rowTests();
  _visibilityTests();
  _signInTests();
  _runTests();
}

List<(UploadFilter, int, bool)> _chips(UploadsState state) => [
  for (final chip in state.chips) (chip.filter, chip.count, chip.isChosen),
];

void _chipTests() {
  test(
    'a chip without files is hidden, but for All and the chosen one, which '
    'stays when its last file leaves it',
    withoutShortWaits(() async {
      final h = await UploadsHarness.create();
      h.openPage();
      final empty = await h.showsList((s) => s.status is EmptyStatus);
      expect(_chips(empty), [(UploadFilter.all, 0, true)]);
      expect(empty.status, const EmptyStatus(message: 'No uploads yet.'));

      await h.store('a', 'imported');
      await h.store('b', 'failed', index: 1);
      await h.store('c', 'cancelled', index: 2);
      final counted = await h.showsList((s) => s.rowCount == 3);
      expect(_chips(counted), [
        (UploadFilter.all, 3, true),
        (UploadFilter.failed, 1, false),
        (UploadFilter.done, 1, false),
      ]);

      h.commands.chooseFilter(UploadFilter.failed);
      await h.changeState('b', 'imported');
      final left = await h.showsList((s) => s.rowCount == 0);
      expect(_chips(left), [
        (UploadFilter.all, 3, false),
        (UploadFilter.failed, 0, true),
        (UploadFilter.done, 2, false),
      ]);
      expect(
        left.status,
        const EmptyStatus(message: 'No uploads in this list.'),
      );

      h.commands.chooseFilter(UploadFilter.all);
      expect(_chips(await h.showsList((s) => s.rowCount == 3)), [
        (UploadFilter.all, 3, true),
        (UploadFilter.done, 2, false),
      ]);
    }),
  );

  test(
    'when the last file leaves, the list is that of All again, which shows the '
    'file added next',
    withoutShortWaits(() async {
      final h = await UploadsHarness.create();
      await h.store('a', 'imported');
      h.openPage();
      await h.showsList((s) => s.rowCount == 1);
      h.commands.chooseFilter(UploadFilter.done);

      await h.remove('a');
      final empty = await h.showsList((s) => s.status is EmptyStatus);
      expect(empty.status, const EmptyStatus(message: 'No uploads yet.'));
      expect(empty.filter, UploadFilter.all);

      await h.store('b', 'failed');
      expect((await h.showsList((s) => s.rowCount != 0)).rowCount, 1);
    }),
  );

  test(
    'the list of another chip starts at the first of its own rows',
    withoutShortWaits(() async {
      final h = await UploadsHarness.create();
      await h.store('a', 'imported');
      await h.store('b', 'failed', index: 1);
      await h.store('c', 'imported', index: 2);
      await h.store('d', 'failed', index: 3);
      h.openPage();
      final before = await h.showsList((s) => s.rowCount == 4);
      expect(before.filter, UploadFilter.all);
      final all = [for (var i = 0; i < 4; i++) (await h.row(i)).id];

      h.commands.chooseFilter(UploadFilter.failed);
      final failed = await h.showsList((s) => s.rowCount == 2);
      expect(failed.filter, UploadFilter.failed);
      expect(
        [
          for (var i = 0; i < 2; i++)
            (await h.row(i, filter: failed.filter)).id,
        ],
        [...all.where((id) => id == 'b' || id == 'd')],
      );
    }),
  );
}

void _listTests() {
  test('the list says that it is loading, then that it could not be read, and '
      'reads it again at Try again', () async {
    final h = await UploadsHarness.create();
    final reads = <StreamController<Map<UploadGroup, int>?>>[];
    final container = h.newContainer(
      overrides: [
        uploadStateCountsProvider.overrideWith((ref) {
          final read = StreamController<Map<UploadGroup, int>?>();
          reads.add(read);
          ref.onDispose(read.close);
          return read.stream;
        }),
      ],
    );
    final page = container.listen(uploadsStateProvider, (_, _) {});
    expect(page.read().status, const LoadingStatus());
    expect(page.read().chips, isEmpty);
    expect(page.read().rowCount, isNull);

    reads.single.addError(StateError('disk I/O error'));
    await container.pump();
    expect(
      page.read().status,
      const ErrorStatus(
        message: "Couldn't read the list of uploads on this device.",
        canRetry: true,
      ),
    );

    container.read(uploadsCommandsProvider).pressTryAgain();
    await container.pump();
    expect(reads, hasLength(2));
    reads.last.add({const RefusedReviewUploads(): 2});
    await container.pump();
    expect(page.read().status, const ReadyStatus());
    expect(_chips(page.read()), [
      (UploadFilter.all, 2, true),
      (UploadFilter.failed, 2, false),
    ]);
  });

  test('when the files of each upload could not be counted the list says so, '
      'and Try again counts them once more', () async {
    final h = await UploadsHarness.create();
    var counts = 0;
    final container = h.newContainer(
      readsOverview: true,
      overrides: [
        uploadRunCountsProvider.overrideWith((ref) {
          counts++;
          return counts == 1
              ? Stream.error(StateError('disk I/O error'))
              : Stream.value(const {});
        }),
        uploadStateCountsProvider.overrideWith(
          (ref) => Stream.value({const RefusedReviewUploads(): 2}),
        ),
      ],
    );
    final page = container.listen(uploadsStateProvider, (_, _) {});
    await turnsUntil(
      () => page.read().status is ErrorStatus,
      reason: 'an error, not ${page.read().status}',
    );

    container.read(uploadsCommandsProvider).pressTryAgain();
    await turnsUntil(
      () => page.read().status == const ReadyStatus(),
      reason: 'the list, not ${page.read().status}',
    );
    expect(counts, 2);
  });

  test('what needs the server is off with the reason: no network is not a '
      'server that does not answer', () async {
    final h = await UploadsHarness.create();
    h.openPage();
    String? reason() => h.container.read(uploadsStateProvider).offReason;
    expect(reason(), isNull);
    h.overview = uploadsOverview([], transfersPaused: true);
    expect(reason(), "Can't reach your server right now.");
    h.overview = uploadsOverview([], availability: .offline);
    final offline = reason();
    expect(offline, isNotNull);
    expect(offline, isNot("Can't reach your server right now."));
  });
}

void _rowTests() {
  test(
    'a row far down is the one of its place, and a change of one row or of '
    'its bytes tells no other row',
    withoutShortWaits(() async {
      final h = await UploadsHarness.create();
      await seedIntentSequence(
        h.db,
        205,
        projection:
            "printf('i%03d', k), 'b', 0, printf('song %03d', k), "
            "'transferring', ?2, k, k, NULL, NULL, 'ab', 4000000",
        variables: [Variable<String>(h.token)],
      );
      h.openPage();
      await h.showsList((s) => s.rowCount == 205);
      expect(
        [
          for (final i in [0, 99, 100, 204]) (await h.row(i)).name,
        ],
        ['song 000', 'song 099', 'song 100', 'song 204'],
      );

      const place = (filter: UploadFilter.all, index: 101);
      const beside = (filter: UploadFilter.all, index: 102);
      final row = await h.row(101);
      final other = await h.row(102);
      final told = <String>[];
      void listen(ProviderListenable<Object?> provider, String name) =>
          h.container.listen(provider, (_, _) => told.add(name));
      listen(uploadRowProvider(beside), 'beside');
      listen(uploadSentProvider(place), 'sent');
      listen(uploadSentProvider(beside), 'sent beside');
      await h.shows(uploadRowProvider(beside), (slot) => slot == other);
      await h.shows(uploadSentProvider(place), (s) => s.sizeText != null);
      told.clear();

      (h.manager.itemProgress[row.id]!).value = 1000000;
      await h.shows(uploadSentProvider(place), (s) => s.fraction == 0.25);
      await h.changeState(row.id, 'validating');
      await h.shows(
        uploadRowProvider(place),
        (slot) => slot is UploadRowReady && !slot.isSending,
      );
      expect(told.toSet(), {'sent'});
    }),
  );

  test('a row that could not be read says so, and is read again at Try '
      'again', () async {
    final h = await UploadsHarness.create();
    await h.store('a', 'imported');
    final container = h.newContainer(
      overrides: [
        uploadsListReadsProvider.overrideWith(
          (ref) => _FailingOnce(
            ref.read(uploadIntentStoreProvider),
            ref.read(serverBindingRepositoryProvider),
          ),
        ),
      ],
    );
    container.listen(uploadsStateProvider, (_, _) {});
    final row = container.listen(
      uploadRowProvider((filter: UploadFilter.all, index: 0)),
      (_, _) {},
    );
    await turnsUntil(
      () => row.read() is UploadRowUnreadable,
      reason: 'a row that could not be read',
    );
    container.read(uploadsCommandsProvider).pressTryAgain();
    await turnsUntil(
      () => row.read() is UploadRowReady,
      reason: 'the row after Try again',
    );
  });

  test(
    'a place whose row is not read yet is loading, never another row',
    () async {
      final h = await UploadsHarness.create();
      await h.store('a', 'imported');
      h.openPage();
      const first = (filter: UploadFilter.all, index: 0);
      const beyond = (filter: UploadFilter.all, index: 1);
      expect(
        h.container.read(uploadRowProvider(first)),
        const UploadRowLoading(),
      );
      expect((await h.row(0)).name, 'a.flac');
      final slot = h.container.listen(uploadRowProvider(beyond), (_, _) {});
      await h.row(0);
      expect(slot.read(), const UploadRowLoading());
    },
  );
}

/// The rows of the list, whose first read fails.
class _FailingOnce extends UploadsListReads {
  _FailingOnce(super.store, super.binding);

  int _reads = 0;

  @override
  Stream<List<UploadIntentRecord>> watchPage({
    required int offset,
    required int limit,
    UploadFilter filter = UploadFilter.all,
  }) => _reads++ == 0
      ? Stream.error(StateError('disk I/O error'))
      : super.watchPage(offset: offset, limit: limit, filter: filter);
}

void _visibilityTests() {
  test('the server is asked while Uploads is in front of the shown tab, and '
      'not behind another tab or page', () async {
    final h = await UploadsHarness.create();
    h.openPage();
    expect(h.isAskingServer, isFalse);
    h.navigation.open(const OpenUploads());
    expect(h.isAskingServer, isTrue);
    expect(h.usageReads, 1);

    h.navigation.selectTab(ShellTab.library);
    expect(h.isAskingServer, isFalse);
    h.navigation.selectTab(ShellTab.home);
    expect(h.isAskingServer, isTrue);
    expect(h.usageReads, 2);

    h.navigation.open(const OpenStats());
    expect(h.isAskingServer, isFalse);
    h.navigation.close(const OpenPage(ShellTab.home, 1, OpenStats()));
    expect(h.isAskingServer, isTrue);

    h.navigation.popToRoot(ShellTab.home);
    expect(h.isAskingServer, isFalse);
  });

  test('the server is not asked while the app is in the background, and back '
      'in front the storage use is read again', () async {
    final h = await UploadsHarness.create();
    h.openPage();
    expect(h.isAskingServer, isFalse);
    h.navigation.open(const OpenUploads());

    final app = h.container.read(appLifecycleServiceProvider)
      ..changed(AppLifecycleState.inactive);
    expect(h.isAskingServer, isTrue, reason: 'a window without focus');
    app.changed(AppLifecycleState.hidden);
    expect(h.isAskingServer, isFalse);
    h.navigation
      ..selectTab(ShellTab.library)
      ..selectTab(ShellTab.home);
    expect(h.isAskingServer, isFalse, reason: 'a tab shown in the background');
    expect(h.usageReads, 1);
    app.changed(AppLifecycleState.resumed);
    expect(h.isAskingServer, isTrue);
    expect(h.usageReads, 2);
  });

  test(
    'the page of a ZIP\'s files opened from Uploads counts as Uploads',
    () async {
      final h = await UploadsHarness.create();
      h.openPage();
      expect(h.isAskingServer, isFalse);
      h.navigation
        ..open(const OpenUploads())
        ..open(const OpenUploadChildren(batchUuid: 'b', itemUuid: 'zip'));
      expect(h.isAskingServer, isTrue);
      expect(h.usageReads, 1);

      h.navigation.selectTab(ShellTab.library);
      expect(h.isAskingServer, isFalse);
      h.navigation.selectTab(ShellTab.home);
      expect(h.isAskingServer, isTrue);
    },
  );

  test('the server is asked before anything draws Uploads, and a page drawn '
      'then reads the storage use at once', () async {
    final h = await UploadsHarness.create();
    expect(h.isAskingServer, isFalse);
    h.navigation.open(const OpenUploads());
    expect(h.isAskingServer, isTrue);

    h.openPage();
    expect(h.usageReads, 1);
  });

  test('on Android the server is still asked while another app on the screen '
      'is used', () async {
    final h = await UploadsHarness.create(device: androidDevice);
    h.openPage();
    h.navigation.open(const OpenUploads());
    h.container
        .read(appLifecycleServiceProvider)
        .changed(AppLifecycleState.inactive);
    expect(h.isAskingServer, isTrue);
  });

  test('while the list and the chip change the page stays visible, and the '
      'storage use is not read again', () async {
    final h = await UploadsHarness.create();
    h.openPage();
    h.navigation.open(const OpenUploads());
    final seen = <bool>[];
    final visible = h.container.read(uploadsVisibilityProvider).visible;
    void note() => seen.add(visible.value);
    visible.addListener(note);
    addTearDown(() => visible.removeListener(note));

    await h.store('a', 'failed');
    await h.showsList((s) => s.rowCount == 1);
    h.commands.chooseFilter(UploadFilter.failed);
    h.overview = uploadsOverview([], transfersPaused: true);
    await h.showsList((s) => s.offReason != null);
    expect(seen, isEmpty);
    expect(h.isAskingServer, isTrue);
    expect(h.usageReads, 1);
  });
}

void _signInTests() {
  test(
    'after another sign-in nothing of the last one is shown, and what was '
    'under way sends nothing',
    withoutShortWaits(() async {
      final h = await UploadsHarness.create();
      await h.store('a', 'needs_reselect');
      h.openPage();
      h.navigation.open(const OpenUploads());
      h.commands.chooseFilter(UploadFilter.failed);
      await h.showsList((s) => s.rowCount == 1);
      h.picker
        ..enqueueSelection([pickedFile('a.flac')])
        ..gate = Completer();
      h.commands.pressRowAction('a', UploadRowAction.reselectFile);
      await h.panelOpened();

      h.container.dispose();
      await h.db.delete(h.db.serverBinding).go();
      await seedTestBinding(h.db, userId: 2);
      final next = h.newContainer();
      h.picker.gate!.complete();
      final state = await waitForEmission<UploadsState>(
        subscribe: (onValue) => next
            .listen(
              uploadsStateProvider,
              (_, state) => onValue(state),
              fireImmediately: true,
            )
            .close,
        matches: (state) => state.status is! LoadingStatus,
      );
      expect(state.filter, UploadFilter.all);
      expect(state.rowCount, 0);
      expect(next.read(uploadsVisibilityProvider).visible.value, isFalse);
      expect(h.manager.calls.where((c) => c.startsWith('reselect')), isEmpty);
    }),
  );
}

void _runTests() {
  test('No uploads yet is not said while an upload, or one of another device, '
      'has no rows', () async {
    final h = await UploadsHarness.create();
    const other = UploadBatchSummary(
      batchUuid: 'b',
      title: 'Other upload',
      tallyLine: '2 files',
      importFailed: null,
    );
    const counts = UploadCounts(
      total: 0,
      inProgress: 0,
      readyForReview: 0,
      needsAttention: 0,
      done: 0,
      cancelled: 0,
      expired: 0,
    );
    h.openPage();
    await h.showsList((s) => s.status is EmptyStatus);

    for (final overview in [
      uploadsOverview([uploadRun('r', state: UploadRunState.preparing)]),
      const UploadsOverview(
        availability: UploadsAvailability.available,
        counts: counts,
        otherBatches: [other],
      ),
    ]) {
      h.overview = overview;
      final listed = await h.showsList((s) => s.status is ReadyStatus);
      expect(listed.rowCount, 0);
      h.overview = uploadsOverview(const []);
      await h.showsList((s) => s.status is EmptyStatus);
    }
  });

  test('expired files are counted and listed under Failed', () async {
    final h = await UploadsHarness.create();
    for (var i = 0; i < 12; i++) {
      await h.store('x$i', 'expired', index: i);
    }
    await h.store('done', 'imported', index: 12);
    h.openPage();
    await h.showsList((s) => s.rowCount == 13);

    h.commands.chooseFilter(UploadFilter.failed);

    final failed = await h.showsList((s) => s.rowCount == 12);
    expect(_chips(failed), [
      (UploadFilter.all, 13, false),
      (UploadFilter.failed, 12, true),
      (UploadFilter.done, 1, false),
    ]);
    final last = await h.row(11, filter: UploadFilter.failed);
    expect(last.name, 'x11.flac');
  });
}
