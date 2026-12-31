import 'dart:async';

import 'package:drift/drift.dart' show Value;
import 'package:flutter_test/flutter_test.dart' show addTearDown;
import 'package:frontend/database/database.dart';
import 'package:frontend/features/deletion_review/deletion_review_viewmodel.dart';
import 'package:frontend/features/manage_library/manage_library_viewmodel.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/destination_payloads.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/app/navigation.dart';
import 'package:frontend/models/app_info.dart';
import 'package:frontend/models/feature_blocks.dart';
import 'package:frontend/playback/codec_support.dart';
import 'package:frontend/services/app_info_service.dart';
import 'package:frontend/services/deletion/delete_jobs_wiring.dart';
import 'package:frontend/services/library_sync_status.dart';
import 'package:frontend/services/session_service.dart';
import 'package:riverpod/misc.dart' show Override;

import '../../helpers/activity_fakes.dart' show testValue;
import '../../helpers/delete_jobs_harness.dart';
import '../../helpers/library_seed.dart';
import '../../helpers/steered_library_harness.dart';
import '../../helpers/test_database.dart';
import '../../repositories/catalog_seed.dart';

export 'package:frontend/features/manage_library/manage_library_viewmodel.dart';

export '../../helpers/delete_jobs_harness.dart'
    show deletionItemJson, deletionJobJson, previewReply, previewTargetJson;

/// What a server says of itself that lets people delete tracks, or not.
AppInfo serverInfo({bool serverDelete = true}) => AppInfo(
  features: FeatureBlocks(
    libraryTools: LibraryToolsFeature(
      version: 1,
      serverDelete: serverDelete,
      duplicateReview: false,
    ),
  ),
);

/// How many tracks [ManageLibraryHarness.create] adds with `hasMany`: more than
/// two pages of rows.
const manyCount = 120;

/// The Manage library page over the real model of the deletions, a scripted
/// server and a small library, whose ids sort the other way round than the
/// titles. The downloads of c and a have other sizes than their server files.
///
/// | id | title  | artist | added | length  | size on the server | revision |
/// | d  | Amber  | Zoe    | 100   | 61 s    | 4000               | 7        |
/// | c  | Birch  | Ann    | 400   | 120.5 s | unknown            | 5        |
/// | b  | Cedar  | Moe    | 200   | unknown | 2000               | 3        |
/// | a  | Zither | Bob    | 300   | 200 s   | 1000               | 9        |
class ManageLibraryHarness extends SteeredLibraryHarness {
  ManageLibraryHarness._({
    required bool isEmpty,
    required bool hasSynced,
    required bool hasMany,
    required this.info,
  }) : _isEmpty = isEmpty,
       _hasSynced = hasSynced,
       _hasMany = hasMany,
       super(offline: false, codecs: const CodecSupport.unknown());

  /// The page is not open yet. With [hasMany] there are [manyCount] more tracks
  /// between Cedar and Zither, 'Many 001' and so on. Without [hasSynced] no
  /// complete sync has ended on the device. [info] is what the server says of
  /// itself: by default that it lets people delete tracks.
  static Future<ManageLibraryHarness> create({
    bool isEmpty = false,
    bool hasSynced = true,
    bool hasMany = false,
    FutureOr<AppInfo>? info,
  }) async {
    final h = ManageLibraryHarness._(
      isEmpty: isEmpty,
      hasSynced: hasSynced,
      hasMany: hasMany,
      info: info ?? serverInfo(),
    );
    h.deletions = await DeleteJobsHarness.create(database: h.db);
    addTearDown(() async {
      await h.deletions.manager.quiesce();
      h.deletions.gate.dispose();
    });
    await h.deletions.verify();
    await h.start();
    return h;
  }

  final bool _isEmpty;
  final bool _hasSynced;
  final bool _hasMany;
  final _blocked = testValue(ServerBlockedReason.none);
  late final DeleteJobsHarness deletions;

  /// What the server says of itself the next time it is asked.
  FutureOr<AppInfo> info;

  /// How often the server was asked what it says of itself.
  int infoReads = 0;

  @override
  List<Override> get overrides => [
    ...super.overrides,
    deleteJobsManagerProvider.overrideWithValue(deletions.manager),
    serverBlockedProvider.overrideWith((ref) => ref.watch(_blocked)),
    libraryCatalogSyncedProvider.overrideWith((ref) => _hasSynced),
    appInfoProvider.overrideWith((ref) {
      infoReads++;
      return info;
    }),
  ];

  @override
  Future<void> seed(CatalogSeed seed) async {
    if (_isEmpty) return;
    for (final (artistId, name, uuid, title, added, length, size, download)
        in const [
          (2, 'Zoe', 'd', 'Amber', 100, 61.0, 4000, null),
          (4, 'Ann', 'c', 'Birch', 400, 120.5, null, 999),
          (3, 'Moe', 'b', 'Cedar', 200, null, 2000, null),
          (5, 'Bob', 'a', 'Zither', 300, 200.0, 1000, 555),
        ]) {
      await seed.artist(artistId, name);
      await seed.album(artistId, artistId: artistId, name: 'Of $name');
      await seed.track(
        uuid,
        title: title,
        artistId: artistId,
        artistName: name,
        albumId: artistId,
        albumName: 'Of $name',
        createdAt: added,
        duration: length,
        masterSize: size,
        downloaded: download != null,
        fileSize: download,
      );
    }
    for (final (uuid, revision) in const [
      ('d', 7),
      ('c', 5),
      ('b', 3),
      ('a', 9),
    ]) {
      await db.setRevision(uuid, revision);
    }
    if (_hasMany) {
      await seedLibrary(db, [
        for (var n = 1; n <= manyCount; n++)
          SeedTrack(
            uuid: 'many-$n',
            title: 'Many ${'$n'.padLeft(3, '0')}',
            artistId: 100,
            artist: 'Gil',
            albumId: 100,
            album: 'Hive',
          ),
      ]);
    }
    await db.rebuildFtsIndexes();
  }

  set blocked(ServerBlockedReason value) =>
      container.read(_blocked.notifier).set(value);

  /// A sync brings another file of [uuid].
  Future<void> syncFile(
    String uuid, {
    required int revision,
    required int size,
  }) => (db.update(db.tracks)..where((t) => t.uuidId.equals(uuid))).write(
    TracksCompanion(revision: Value(revision), masterSizeBytes: Value(size)),
  );

  // The person.

  ManageLibraryCommands get commands =>
      container.read(manageLibraryCommandsProvider);
  ManageLibraryState get state => container.read(manageLibraryStateProvider);

  void Function()? _hidePage;

  /// Opens the page, or draws it again after [hidePage].
  void showPage() {
    container
        .read(navigationCommandsProvider)
        .open(const OpenManageLibrary(), tab: ShellTab.home);
    _hidePage = container
        .listen(
          manageLibraryStateProvider,
          (_, _) {},
          fireImmediately: true,
          onError: Error.throwWithStackTrace,
        )
        .close;
  }

  /// Another page covers this one, which stays open.
  void hidePage() => _hidePage!();

  /// Opens the page and waits for its first rows.
  Future<ManageLibraryState> open() {
    showPage();
    return shows((state) => state.status is ReadyStatus);
  }

  Future<ManageLibraryState> shows(
    bool Function(ManageLibraryState state) matches,
  ) => firstState(
    manageLibraryStateProvider,
    matches,
    describe: (state) =>
        '${state?.sort.name}, "${state?.searchText}", ${state?.status}, '
        '${state?.rows.length} rows from ${state?.titles.take(5)}, then '
        '${state?.moreStatus}, picked ${state?.pickedIds} of '
        '${state?.pickedLength} and ${state?.pickedBytes} bytes, '
        '${state?.deletionText}, check again: ${state?.canCheckAgain}, '
        'review: ${state?.canReviewDeletion}',
  );

  /// Searches for [text] and waits for a list of [titles].
  Future<ManageLibraryState> search(String text, List<String> titles) {
    commands.submitSearchText(text);
    return shows((state) => state.titles.join(',') == titles.join(','));
  }

  /// Picks the shown tracks [uuids].
  void pick(List<String> uuids) => uuids.forEach(commands.tapRow);

  /// The request that Review deletion opened last.
  DeletionRequest get request =>
      destinations.whereType<OpenDeletionReview>().last.request;

  /// What the request has of each track.
  List<(String, int?)> get requested => [
    for (final track in request.tracks) (track.uuid, track.baseRevision),
  ];

  DeletionReviewState get reviewState =>
      container.read(deletionReviewStateProvider(request));
  DeletionReviewCommands get review =>
      container.read(deletionReviewCommandsProvider(request));

  /// Presses Review deletion and waits for the sheet to be read.
  Future<DeletionReviewCommands> openReview() async {
    commands.pressReviewDeletion();
    final sheet = deletionReviewStateProvider(request);
    await firstState(
      sheet,
      (state) => state.status is ReadyStatus,
      describe: (state) => '${state?.status}',
    );
    container.listen(sheet, (_, _) {});
    return review;
  }

  /// Waits until the sheet of [request] has closed, or says why it sent
  /// nothing.
  Future<DeletionReviewState> reviewEnds() => firstState(
    deletionReviewStateProvider(request),
    (state) => !state.isOpen || state.status is ErrorStatus,
    describe: (state) => 'open: ${state?.isOpen}, ${state?.status}',
  );
}

extension ManagedTitles on ManageLibraryState {
  List<String> get titles => [for (final row in rows) row.row.title];
}
