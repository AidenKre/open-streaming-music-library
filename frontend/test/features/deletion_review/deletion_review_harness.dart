import 'dart:convert';

import 'package:drift/drift.dart' show Value;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart' show TracksCompanion;
import 'package:frontend/features/deletion_review/deletion_review_viewmodel.dart';
import 'package:frontend/models/app/destination_payloads.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/app/toast_message.dart';
import 'package:frontend/models/dto/library_tools_dtos.dart';
import 'package:frontend/models/track_selection.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/services/deletion/delete_jobs_wiring.dart';
import 'package:riverpod/misc.dart' show Override;
import 'package:riverpod/riverpod.dart' show ProviderSubscription;

import '../../helpers/delete_jobs_harness.dart';
import '../../helpers/library_harness.dart';
import '../../helpers/queued_toasts.dart';
import '../../helpers/steered_reads.dart';
import '../../helpers/sync_tombstone.dart';
import '../../repositories/catalog_seed.dart';

const _revisions = {'a': 5, 'b': 3, 'c': 7, 'k': 4};

/// The tracks [uuids] at the revisions the library has them at.
DeletionRequest requestOf(
  List<String> uuids, {
  Map<String, List<String>> details = const {},
  SelectedTrack? mustRemain,
}) => DeletionRequest(
  [
    for (final uuid in uuids)
      SelectedTrack(uuid: uuid, baseRevision: _revisions[uuid] ?? 1),
  ],
  details: details,
  mustRemain: mustRemain,
);

/// Reviews over the real model of the deletions, with a scripted server, and a
/// small library: the tracks c, a and b of 201, 163 and 269 seconds at the
/// revisions 7, 5 and 3, and the copy k at 4.
class DeletionReviewHarness extends LibraryHarness {
  DeletionReviewHarness._() : super(offline: false);

  static Future<DeletionReviewHarness> create() async {
    final h = DeletionReviewHarness._();
    h.deletions = await DeleteJobsHarness.create(database: h.db);
    addTearDown(() async {
      await h.deletions.manager.quiesce();
      h.deletions.gate.dispose();
    });
    await h.deletions.verify();
    await h.start();
    return h;
  }

  late final DeleteJobsHarness deletions;
  late final reads = SteeredReads(db);

  @override
  List<Override> get overrides => [
    deleteJobsManagerProvider.overrideWithValue(deletions.manager),
    browseRepositoryProvider.overrideWithValue(reads),
  ];

  @override
  Future<void> seed(CatalogSeed seed) async {
    await seed.artist(4, 'Ann');
    await seed.album(9, artistId: 4, name: 'Air');
    for (final (uuid, seconds) in const [
      ('c', 201.0),
      ('a', 163.0),
      ('b', 269.0),
      ('k', 163.0),
    ]) {
      await seed.track(uuid, artistId: 4, albumId: 9, duration: seconds);
      await setRevision(uuid, _revisions[uuid]!);
    }
  }

  Future<void> setRevision(String uuid, int revision) =>
      (db.update(db.tracks)..where((t) => t.uuidId.equals(uuid))).write(
        TracksCompanion(revision: Value(revision)),
      );

  /// Takes [uuids] out of the library, without the end of a sync.
  Future<void> takeOut(List<String> uuids) => applySyncTombstone(db, uuids);

  /// A sync ends that deleted [deleted] on this device.
  void endSync({Set<String> deleted = const {}}) => sync
    ..set(const TrackSyncState(isSyncing: true))
    ..set(TrackSyncState(deletedTrackUuids: deleted));

  /// What the server says of each track of a preview, from the revision that
  /// was sent; a live track at that revision where [byUuid] has none.
  void serverSays(Map<String, Map<String, dynamic> Function(int sent)> byUuid) {
    deletions.api.onPreview = (targets) async => previewOf(targets, byUuid);
  }

  static DeletionPreviewDto previewOf(
    List<DeletionTargetDto> targets, [
    Map<String, Map<String, dynamic> Function(int sent)> byUuid = const {},
  ]) => DeletionPreviewDto.fromJson({
    'targets': [
      for (final DeletionTargetDto(:uuidId, :baseRevision) in targets)
        byUuid[uuidId]?.call(baseRevision) ??
            previewTargetJson(uuidId, baseRevision),
    ],
  });

  /// Opens the review of [request], and keeps it open.
  Review open(DeletionRequest request) => Review._(this, request);

  /// Opens the review of [request] and waits for its preview.
  Future<Review> openReady(DeletionRequest request) async {
    final review = open(request);
    await review.shows((it) => it.status is ReadyStatus);
    return review;
  }

  List<String> get previews => deletions.api.callsOf('preview');

  /// The bodies of the deletions that were sent, once no pass runs.
  Future<List<Object?>> sent() async {
    await deletions.settlePass();
    return [
      for (final body in deletions.api.createBodies)
        (jsonDecode(body) as Map<String, dynamic>)..remove('operation_uuid'),
    ];
  }

  List<ToastMessage> get toasts => queuedToasts(container);
}

/// One review that is on screen.
class Review {
  Review._(this._h, this.request)
    : _screen = _h.container.listen(
        deletionReviewStateProvider(request),
        (_, _) {},
      );

  final DeletionReviewHarness _h;
  final ProviderSubscription<DeletionReviewState> _screen;
  final DeletionRequest request;

  DeletionReviewState get state =>
      _h.container.read(deletionReviewStateProvider(request));

  DeletionReviewCommands get commands =>
      _h.container.read(deletionReviewCommandsProvider(request));

  /// The first state that [matches]. Fails with the last one when none does.
  Future<DeletionReviewState> shows(
    bool Function(DeletionReviewState state) matches,
  ) => _h.firstState(
    deletionReviewStateProvider(request),
    matches,
    describe: (state) => state == null
        ? 'nothing'
        : 'open: ${state.isOpen}, ${state.status} ${state.error}, '
              '${state.problem}, can delete: ${state.canDelete}, '
              'sending: ${state.isSending}, typed: ${state.typedNumber}, '
              '${state.ids}',
  );

  /// Its panel is taken away without a dismissal.
  void leaveScreen() => _screen.close();

  /// Waits until the review is no longer being sent.
  Future<DeletionReviewState> sent() => shows((it) => !it.isSending);
}

extension ReviewReading on DeletionReviewState {
  List<String> get ids => [for (final track in tracks) track.id];

  /// Why there is no preview, null where there is one or it is on its way.
  String? get error => switch (status) {
    ErrorStatus(:final message) => message,
    _ => null,
  };

  bool get offersNewReview => switch (status) {
    ErrorStatus(:final canRetry) => canRetry,
    _ => false,
  };
}

/// A deletion as it is sent, without its own id.
Map<String, Object?> bodyOf(List<(String, int)> targets) => {
  'targets': [
    for (final (uuid, revision) in targets)
      {'uuid_id': uuid, 'base_revision': revision},
  ],
  'confirmed_count': targets.length,
};
