import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart' show addTearDown;
import 'package:frontend/api/library_tools_api.dart';
import 'package:frontend/features/manage_library/deletions_viewmodel.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/app/navigation.dart';
import 'package:frontend/models/dto/library_tools_dtos.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/services/activity/activity_feed.dart';
import 'package:frontend/services/activity/activity_registration.dart';
import 'package:frontend/services/clock.dart';
import 'package:frontend/services/deletion/delete_jobs_wiring.dart';
import 'package:frontend/services/deletion/deletion_activity.dart';
import 'package:frontend/services/server_binding_gate.dart';
import 'package:frontend/services/session_service.dart';
import 'package:riverpod/misc.dart' show Override;
import 'package:riverpod/riverpod.dart' show ProviderContainer;

import '../../helpers/activity_fakes.dart' show testValue;
import '../../helpers/delete_jobs_harness.dart';
import '../../helpers/library_harness.dart';
import '../../helpers/run_async_until.dart';
import '../../helpers/shown_states.dart';
import '../../helpers/steered_reads.dart';
import '../../helpers/test_zones.dart';
import '../../repositories/catalog_seed.dart';

export 'package:frontend/features/manage_library/deletions_viewmodel.dart';

export '../../helpers/delete_jobs_harness.dart';

const needsConnectionText = 'Deletion history needs a connection.';

/// 2 December 2026, 5:12 PM in [pacificZone], in Unix seconds.
final decemberSecond = utcMs(2026, 12, 3, 1, 12) ~/ 1000;

/// The Deletions page over the real model of the deletions and one scripted
/// server, which pages its jobs as the product's does: by their time, the
/// newest first. The library has the tracks a 'Amber' of Ann and b 'Birch'.
class DeletionsHarness extends LibraryHarness {
  DeletionsHarness._() : super(offline: false);

  static Future<DeletionsHarness> create({bool isVerified = true}) async {
    final h = DeletionsHarness._();
    h.deletions = await DeleteJobsHarness.create(database: h.db);
    addTearDown(() async {
      await h.deletions.manager.quiesce();
      h.deletions.gate.dispose();
    });
    h.deletions.clock.jumpWallClock(
      Duration(
        milliseconds: decemberSecond * 1000 - h.deletions.clock.nowUtcMs(),
      ),
    );
    if (isVerified) await h.deletions.verify();
    h.api
      ..onCreateJob = h._accept
      ..onListJobs = h._listHistory
      ..onListUnfinished = (after, limit) async =>
          h._page(after, limit!, onlyUnfinished: true);
    await h.start();
    return h;
  }

  late final DeleteJobsHarness deletions;
  late final reads = SteeredReads(db);
  final _blocked = testValue(ServerBlockedReason.none);

  FakeLibraryToolsApi get api => deletions.api;

  /// How many jobs the server gives at a time.
  int pageSize = 25;

  /// The cursor of each page of the history that was asked for.
  final historyReads = <String?>[];

  /// What a page of the history waits for once the server has made it up.
  Future<void>? historyGate;

  /// What the server's history fails with.
  Exception? historyError;

  @override
  List<Override> get overrides => [
    deleteJobsManagerProvider.overrideWithValue(deletions.manager),
    libraryToolsApiProvider.overrideWithValue(api),
    serverBindingGateProvider.overrideWithValue(deletions.gate.gate),
    serverBlockedProvider.overrideWith((ref) => ref.watch(_blocked)),
    browseRepositoryProvider.overrideWithValue(reads),
    zoneOffsetProvider.overrideWithValue(pacificZone),
    activitySourcesProvider.overrideWithValue([deletionActivityProvider]),
  ];

  @override
  Future<void> seed(CatalogSeed seed) async {
    await seed.artist(4, 'Ann');
    await seed.album(9, artistId: 4, name: 'Air');
    await seed.track('a', artistId: 4, albumId: 9, title: 'Amber');
    await seed.track('b', artistId: 4, albumId: 9, title: 'Birch');
  }

  @override
  void goOffline() {
    deletions.offline = true;
    super.goOffline();
  }

  @override
  void goOnline() {
    deletions.offline = false;
    super.goOnline();
  }

  set blocked(ServerBlockedReason value) =>
      container.read(_blocked.notifier).set(value);

  // The server.

  /// A job on the server, of one track for each of [tracks]: its title and
  /// what became of it. The id of a track is that of the job and its place.
  void serverHas(
    String id,
    String status, {
    required int createdAt,
    Map<String, String> tracks = const {'Ember': 'deleted'},
  }) => api.serverJobs[id] =
      deletionJobJson(id, status: status, createdAt: createdAt, [
        for (final (index, MapEntry(key: title, value: outcome))
            in tracks.entries.indexed)
          deletionItemJson('$id-$index', status: outcome, title: title),
      ]);

  /// The server ends [id], each of its tracks as [itemStatus].
  void serverEnds(String id, String status, {required String itemStatus}) {
    final job = api.serverJobs[id]!;
    api.serverJobs[id] = {
      ...job,
      'status': status,
      'items': [
        for (final item in job['items'] as List)
          {...item as Map<String, dynamic>, 'status': itemStatus},
      ],
    };
  }

  int _accepted = 0;

  /// Accepts a deletion, each a minute after the last.
  Future<DeletionJobDto> _accept(String body) async {
    final sent = jsonDecode(body) as Map<String, dynamic>;
    final id = sent['operation_uuid'] as String;
    api.serverJobs[id] ??=
        deletionJobJson(id, createdAt: decemberSecond + 60 * _accepted++, [
          for (final target in sent['targets'] as List)
            deletionItemJson((target as Map)['uuid_id'] as String),
        ]);
    return DeletionJobDto.fromJson(api.serverJobs[id]);
  }

  Future<DeletionJobPageDto> _listHistory(String? after, int? limit) async {
    historyReads.add(after);
    if (historyError case final error?) throw error;
    final page = _page(after, limit ?? pageSize, onlyUnfinished: false);
    await historyGate;
    return page;
  }

  DeletionJobPageDto _page(
    String? after,
    int limit, {
    required bool onlyUnfinished,
  }) {
    final jobs = [
      for (final json in api.serverJobs.values) DeletionJobDto.fromJson(json),
    ]..sort((a, b) => b.createdAt.compareTo(a.createdAt));
    final rest = [
      for (final job in jobs.skip(
        after == null
            ? 0
            : 1 + jobs.indexWhere((job) => job.operationUuid == after),
      ))
        if (!onlyUnfinished || {'pending', 'running'}.contains(job.status)) job,
    ];
    return DeletionJobPageDto(
      jobs: [
        for (final job in rest.take(limit))
          DeletionJobSummaryDto(
            operationUuid: job.operationUuid,
            createdAt: job.createdAt,
            status: job.status,
            itemCount: job.itemCount,
            stateCounts: const {},
          ),
      ],
      nextAfter: rest.length > limit ? rest[limit - 1].operationUuid : null,
    );
  }

  // The person and the app.

  DeletionsCommands get commands => container.read(deletionsCommandsProvider);
  DeletionsState get state => container.read(deletionsStateProvider);

  /// Every state of the page since it was opened.
  final states = <DeletionsState>[];

  void openPage() {
    container
        .read(navigationCommandsProvider)
        .open(const OpenDeletionJobs(), tab: ShellTab.home);
    final page = container.listen(
      deletionsStateProvider,
      (_, state) => states.add(state),
      fireImmediately: true,
      onError: Error.throwWithStackTrace,
    );
    _hidePage = page.close;
  }

  late void Function() _hidePage;

  /// Closes the page and waits until all it held has ended.
  Future<void> closePage() async {
    _hidePage();
    container.read(navigationCommandsProvider).popToRoot(ShellTab.home);
    await container.pump();
  }

  Future<DeletionsState> shows(bool Function(DeletionsState state) matches) =>
      container.shows(
        deletionsStateProvider,
        matches,
        describe: (state) =>
            '${state?.status}, ${state?.unfinished.map(lineOf)}, '
            '${state?.receipts.map(lineOf)}, ${state?.moreStatus}',
      );

  /// Opens the page and waits until its first receipts are read.
  Future<DeletionsState> showsPage() {
    openPage();
    return showsRead();
  }

  Future<DeletionsState> showsRead() => shows(
    (state) =>
        state.status is! LoadingStatus && state.moreStatus is! LoadingStatus,
  );

  /// Deletes [tracks] and waits for the server's first answer.
  Future<String> delete(List<String> tracks) async {
    final id = await deletions.submitAll([for (final t in tracks) (t, 1)]);
    await deletions.settlePass();
    return id;
  }

  /// The app asks the server again how the deletions under way stand.
  Future<void> poll() async {
    deletions.timers.fire();
    await deletions.settlePass();
  }

  /// Closes the app and starts it again; gives what it then tells of.
  Future<List<String>> toldAfterRestart() async {
    await deletions.manager.quiesce();
    deletions.manager = deletions.build();
    final started = ProviderContainer.test(
      overrides: [
        deleteJobsManagerProvider.overrideWithValue(deletions.manager),
        activitySourcesProvider.overrideWithValue([deletionActivityProvider]),
      ],
    )..listen(activityFeedProvider, (_, _) {});
    deletions.manager.request('coldStart');
    await deletions.settlePass();
    await started.pump();
    return _told(started);
  }

  List<String> get told => _told(container);

  static List<String> _told(ProviderContainer app) => [
    for (final item in app.read(activityFeedProvider))
      if (!item.cleared) item.title,
  ];

  /// Waits until [count] pages of the history were asked for in all.
  Future<void> historyAsked(int count) => turnsUntil(
    () => historyReads.length == count,
    reason: '$count reads, of $historyReads',
  );
}

String lineOf(DeletionRow row) => '${row.id}: ${row.statusText}';

List<String> idsOf(List<DeletionRow> rows) => [for (final row in rows) row.id];

extension RowsOfDeletions on DeletionsState {
  List<String> get first => idsOf(unfinished);
  List<String> get second => idsOf(receipts);

  DeletionRow row(String id) =>
      [...unfinished, ...receipts].singleWhere((row) => row.id == id);
}

/// What an open row says of each track: its title and what became of it.
List<(String?, String?)> outcomesOf(DeletionRow row) => [
  for (final track in row.details!.tracks) (track.title, track.outcomeText),
];
