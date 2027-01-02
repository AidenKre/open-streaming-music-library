import 'dart:async';

import 'package:frontend/features/uploads/uploads_viewmodel.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/effects_queue.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/app/navigation.dart';
import 'package:frontend/models/dto/upload_dtos.dart';
import 'package:frontend/services/uploads/upload_zip_children.dart';
import 'package:frontend/services/uploads/uploads_overview.dart';
import 'package:frontend/services/uploads/uploads_overview_provider.dart';
import 'package:riverpod/riverpod.dart';

import '../../helpers/activity_fakes.dart';
import '../../helpers/fake_uploads_api.dart';
import '../../helpers/run_async_until.dart';
import '../../helpers/test_container.dart';
import '../../helpers/upload_intent_record.dart';
import '../../helpers/upload_manager_harness.dart' show ManualTimers;

import 'uploads_harness.dart' show ShownStates;

export 'package:frontend/features/uploads/uploads_viewmodel.dart';

const zipPage = OpenUploadChildren(batchUuid: 'batch', itemUuid: 'zip');
const otherZipPage = OpenUploadChildren(batchUuid: 'batch', itemUuid: 'other');

/// The error of a server that no longer keeps the batch.
final forgotten = apiError(404, 'upload_batch_not_found');
final broken = apiError(500, 'internal_error');

/// The pages of the files of archives, over the product's own reads of a
/// server that answers as [answer] says, with the timers held.
class UploadChildrenHarness {
  UploadChildrenHarness() {
    api.onListItems = (_, after) async {
      reads.add(after);
      final respond = answer;
      await _gate?.future;
      return respond(after);
    };
  }

  final api = FakeUploadsApi();
  final timers = ManualTimers();

  /// The place each page was read from; null is the start.
  final reads = <String?>[];

  /// The batch's page after a place: may throw.
  late UploadItemPage Function(String? after) answer;
  Completer<void>? _gate;
  final _drawn = <ProviderSubscription<Object?>>[];

  final _overview = testValue<UploadsOverview?>(uploadsOverview(const []));
  late final container = testContainer(
    overrides: [
      uploadsOverviewProvider.overrideWith((ref) => ref.watch(_overview)),
      findUploadProvider.overrideWithValue(
        (id) async =>
            id == 'zip' ? intentRecord(id, displayName: 'Jazz.zip') : null,
      ),
      newUploadZipChildrenProvider.overrideWithValue(
        ({required batchUuid, required parentItemUuid, required onRefreshed}) =>
            UploadZipChildren(
              api,
              batchUuid: batchUuid,
              parentItemUuid: parentItemUuid,
              onRefreshed: onRefreshed,
              timer: timers.call,
            ),
      ),
    ],
  );

  set isPaused(bool value) => container
      .read(_overview.notifier)
      .set(uploadsOverview(const [], transfersPaused: value));

  NavigationCommands get navigation =>
      container.read(navigationCommandsProvider);

  /// Opens [page] on the shown tab and draws it.
  void open([OpenUploadChildren page = zipPage]) {
    navigation.open(page);
    _drawn.add(container.listen(uploadChildrenStateProvider(page), (_, _) {}));
  }

  /// Closes every page, and waits until all that they held has ended.
  Future<void> closePages() async {
    navigation.popToRoot(.home);
    for (final drawn in _drawn) {
      drawn.close();
    }
    await container.pump();
  }

  UploadChildrenCommands get commands =>
      container.read(uploadChildrenCommandsProvider(zipPage));

  UploadChildrenState get state =>
      container.read(uploadChildrenStateProvider(zipPage));

  List<String> get ids => [for (final file in state.files) file.id];

  Future<UploadChildrenState> shows(
    bool Function(UploadChildrenState state) matches, {
    OpenUploadChildren page = zipPage,
  }) => container.shows(uploadChildrenStateProvider(page), matches);

  /// Waits until files are listed.
  Future<UploadChildrenState> showsFiles() =>
      shows((state) => state.status is ReadyStatus);

  Future<UploadChildrenState> showsError(String message) => shows(
    (state) => switch (state.status) {
      ErrorStatus(message: final shown) => shown == message,
      _ => false,
    },
  );

  Future<void> wasRead(int times) =>
      turnsUntil(() => reads.length == times, reason: '$times, of $reads');

  /// Holds the answers to the reads made from now on.
  void hold() => _gate = Completer();

  void release() {
    _gate!.complete();
    _gate = null;
  }

  /// Opens the review above the page and comes back.
  void review() {
    navigation.open(OpenUploadReview(batchUuid: 'batch'));
    final review = container.read(navigationProvider).openPagesOf(.home).last;
    navigation.close(review);
  }

  List<Destination> get destinations => [
    for (final queued in container.read(effectsQueueProvider))
      if (queued.effect case DestinationEffect(:final destination)) destination,
  ];
}

/// The archive itself, with how many other files the server ignored in it.
Map<String, dynamic> archive({int? ignored, String id = 'zip'}) => {
  ...itemJson(id, state: 'expanded'),
  'skipped_members': ignored,
};

Map<String, dynamic> file(
  String id, {
  String state = 'review_ready',
  String parent = 'zip',
  String? code,
}) => itemJson(
  id,
  state: state,
  filename: '$id.flac',
  parentItemUuid: parent,
  error: code == null ? null : {'code': code},
);

UploadItemPage page(List<Map<String, dynamic>> items, {String? next}) =>
    UploadItemPage.fromJson({'items': items, 'next_after': next});

/// Three pages: files c, then b, then a.
UploadItemPage threePages(String? after) => switch (after) {
  null => page([archive(ignored: 2), file('c')], next: 'k1'),
  'k1' => page([file('b', state: 'failed', code: 'probe_timeout')], next: 'k2'),
  _ => page([file('a', state: 'imported')]),
};
