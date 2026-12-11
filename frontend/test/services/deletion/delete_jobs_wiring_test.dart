// The delete-jobs model in the app's shared lifecycles.
//  * A recovery member requests a pass on every trigger
//    (cold start, network recovery, app resume), gated on the binding; a
//    cold start resumes an unresolved submission without visiting any page.
//  * A quiesce participant after uploads and before the
//    shared submissions helper; it never builds the manager just to stop it.
//  * A loss reporter counts the deletions frozen on this binding but not
//    yet answered ("N deletions not yet confirmed": some may already have
//    been accepted).
//  * One manager per scope over the scope's DurableSubmission; quiesced
//    when the scope is disposed.
import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api/library_tools_api.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/models/app_info.dart';
import 'package:frontend/models/feature_blocks.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/repositories/server_binding_repository.dart';
import 'package:frontend/services/app_info_service.dart';
import 'package:frontend/services/deletion/delete_jobs_manager.dart';
import 'package:frontend/services/deletion/delete_jobs_wiring.dart';
import 'package:frontend/services/deletion/deletion_preview.dart';
import 'package:frontend/services/feature_providers.dart';
import 'package:frontend/services/local_reset_service.dart';
import 'package:frontend/services/local_resettable.dart';
import 'package:frontend/services/operations/durable_submission.dart';
import 'package:frontend/services/recovery/recoverable.dart';
import 'package:frontend/services/recovery/recovery_service.dart';

import '../../helpers/fake_clock.dart';
import '../../helpers/fake_library_tools_api.dart';
import '../../helpers/server_binding.dart';
import '../../helpers/stub_track_sync.dart';
import '../../helpers/test_container.dart';
import '../../helpers/test_database.dart';

String _frozen(String op, List<String> uuids) =>
    '{"operation_uuid":"$op","targets":['
    '${uuids.map((u) => '{"uuid_id":"$u","base_revision":1}').join(',')}'
    '],"confirmed_count":${uuids.length}}';

void main() {
  late AppDatabase db;
  late ProviderContainer c;
  late FakeLibraryToolsApi api;
  late String token;
  late RecordingTrackSync syncs;
  var freshResult = true;
  late void Function() disposeScope;
  final clock = FakeClock();

  setUp(() async {
    db = testDatabase();
    token = await seedTestBinding(db, reconciled: true);
    api = FakeLibraryToolsApi();
    freshResult = true;
    syncs = RecordingTrackSync(onFresh: () => freshResult);
    c = testContainer(
      db: db,
      clock: clock,
      disposeAtEnd: false,
      overrides: [
        trackSyncProvider.overrideWith(() => syncs),
        autoVerifiedGateOverride(),
        libraryToolsApiProvider.overrideWithValue(api),
        libraryToolsFeatureProvider.overrideWith(
          (ref) async => const AdvertisedFeature(
            LibraryToolsFeature(
              version: 1,
              serverDelete: true,
              duplicateReview: false,
            ),
            fromCache: false,
          ),
        ),
      ],
    );
    // One disposal, shared by the teardown and the case that disposes the
    // scope itself; registered after the database, so it runs before its
    // close.
    var disposed = false;
    disposeScope = () {
      if (disposed) return;
      disposed = true;
      c.dispose();
    };
    addTearDown(disposeScope);
  });

  DurableSubmission submissions() => DurableSubmission(
    db: db,
    binding: ServerBindingRepository(db),
    clock: clock,
  );

  Future<void> prepare(String op, List<String> uuids, {String? bindingToken}) =>
      submissions().prepare(
        kind: 'track_deletion',
        operationUuid: op,
        frozenBodyJson: _frozen(op, uuids),
        bindingToken: bindingToken ?? token,
      );

  Future<void> setState(String op, String state) => db.customStatement(
    "UPDATE durable_submissions SET state = '$state' "
    "WHERE operation_uuid = '$op'",
  );

  RecoverableService member() => c
      .read(recoverablesProvider)
      .singleWhere((m) => m.recoveryPriority == RecoveryPriority.deleteJobs);

  group('recovery member', () {
    test('requests a pass on every trigger, gated on the binding, after '
        'capabilities are fresh', () {
      final m = member();
      expect(m.requiresBinding, isTrue);
      expect(m.triggers, RecoveryTrigger.values.toSet());
      expect(RecoveryPriority.deleteJobs, lessThan(RecoveryPriority.appInfo));
    });

    test('a cold start resumes an unresolved submission', () async {
      await prepare('op-1', ['a']);

      await member().recover(RecoveryTrigger.coldStart);
      await c.read(deleteJobsManagerProvider).idle(waitForPass: true);

      expect(api.callsOf('createJob'), ['createJob op-1']);
      expect(api.createBodies.single, _frozen('op-1', ['a']));
    });

    // One failed /app/info read while online leaves the cached blob, and a
    // cached block never starts a request: the pass reads it again once.
    test(
      'a pass re-reads app info once when the block is cached and online',
      () async {
        var loads = 0;
        const tools = AppInfo(
          features: FeatureBlocks(
            libraryTools: LibraryToolsFeature(
              version: 1,
              serverDelete: true,
              duplicateReview: false,
            ),
          ),
        );
        final cached = testContainer(
          db: db,
          clock: clock,
          overrides: [
            trackSyncProvider.overrideWith(() => syncs),
            autoVerifiedGateOverride(),
            libraryToolsApiProvider.overrideWithValue(api),
            appInfoProvider.overrideWith((ref) async {
              loads++;
              return loads == 1 ? tools.asCached() : tools;
            }),
          ],
        );
        await prepare('op-1', ['a']);

        final sent = Completer<void>();
        final createJob = api.onCreateJob;
        api.onCreateJob = (body) {
          if (!sent.isCompleted) sent.complete();
          return createJob(body);
        };

        cached
            .read(deleteJobsManagerProvider)
            .request('test', bypassBackoff: true);
        // The pass sends the job once app info is read; then it ends.
        await sent.future;
        await cached.read(deleteJobsManagerProvider).idle(waitForPass: true);

        expect(api.callsOf('createJob'), ['createJob op-1']);
        expect(loads, 2, reason: 'read again once, not on every check');
      },
    );
  });

  // The post-deletion sync is a fresh pull (it waits out a sync already in
  // flight, whose pull may predate the tombstone) and its outcome reaches
  // the manager.
  group('post-deletion sync', () {
    for (final ran in [true, false]) {
      test(
        'is a fresh pull, never the plain sync (fresh pull ran: $ran)',
        () async {
          freshResult = ran;
          api.onCreateJob = (body) async {
            api.serverJobs['op-1'] = deletionJobJson('op-1', [
              deletionItemJson(
                'a',
                status: 'already_deleted',
                tombstoneRevision: 3,
              ),
            ], status: 'succeeded');
            return api.onGetJob('op-1');
          };
          await prepare('op-1', ['a']);

          c
              .read(deleteJobsManagerProvider)
              .request('test', bypassBackoff: true);
          await c.read(deleteJobsManagerProvider).idle(waitForPass: true);

          expect(
            syncs.syncs,
            0,
            reason: 'never the plain sync, a no-op while one runs',
          );
          expect(syncs.freshSyncs, 1);
        },
      );
    }
  });

  group('quiesce participant', () {
    test('runs after uploads and before the shared submissions helper', () {
      final names = [
        for (final q in c.read(localQuiescablesProvider)) q.quiesceName,
      ];
      final at = names.indexOf('delete-jobs');
      expect(at, greaterThan(names.indexOf('uploads')));
      expect(at, lessThan(names.indexOf('submissions')));
    });

    test(
      'never builds the manager just to stop it; stops a built one',
      () async {
        final q = c
            .read(localQuiescablesProvider)
            .singleWhere((q) => q.quiesceName == 'delete-jobs');
        await q.quiesce();
        expect(c.exists(deleteJobsManagerProvider), isFalse);

        final manager = c.read(deleteJobsManagerProvider);
        await q.quiesce();
        expect(manager.isClosed, isTrue);
      },
    );

    test('the scope dispose quiesces the manager', () {
      final manager = c.read(deleteJobsManagerProvider);
      disposeScope();
      expect(manager.isClosed, isTrue);
    });
  });

  group('loss reporter', () {
    LossReporter reporter() => c
        .read(lossReportersProvider)
        .whereType<DeleteJobsLossReporter>()
        .single;

    test('nothing pending: no line', () async {
      expect(await reporter().pendingLossSummary(), isNull);
    });

    test('counts the tracks of this binding\'s unanswered deletions', () async {
      await prepare('op-1', ['a', 'b']);
      await prepare('op-2', ['c']);
      await setState('op-2', 'ambiguous');
      await prepare('op-3', ['d']);
      await setState('op-3', 'sent');
      await prepare('op-4', ['e', 'f']);
      await setState('op-4', 'accepted');
      await prepare('op-5', ['g']);
      await setState('op-5', 'rejected');
      await submissions().prepare(
        kind: 'upload_allocation',
        operationUuid: 'up-1',
        frozenBodyJson: '{}',
        bindingToken: token,
      );

      expect(
        await reporter().pendingLossSummary(),
        '4 deletions not yet confirmed',
      );
    });

    test('one deletion is singular', () async {
      await prepare('op-1', ['a']);
      expect(
        await reporter().pendingLossSummary(),
        '1 deletion not yet confirmed',
      );
    });

    // Records kept from an ended sign-in (a same-user log-out rotated the
    // token) count, since a reset removes them; with no binding at all
    // there is nothing.
    test('an earlier sign-in\'s kept rows count; no binding at all reports '
        'nothing', () async {
      await prepare('op-1', ['a']);
      await ServerBindingRepository(db).rotate();
      expect(
        await reporter().pendingLossSummary(),
        '1 deletion not yet confirmed',
      );

      await ServerBindingRepository(db).fence();
      expect(await reporter().pendingLossSummary(), isNull);
    });
  });

  group('feature read', () {
    Future<void> expectUnavailable(
      Future<AdvertisedFeature<LibraryToolsFeature>?> Function(Ref) read,
      DeleteJobsUnavailableReason reason,
    ) async {
      final unknown = testContainer(
        db: db,
        clock: clock,
        overrides: [
          autoVerifiedGateOverride(),
          libraryToolsApiProvider.overrideWithValue(api),
          libraryToolsFeatureProvider.overrideWith(read),
        ],
      );
      await expectLater(
        unknown.read(deleteJobsManagerProvider).preview([
          DeletionCandidate('a', 1),
        ]),
        throwsA(
          isA<DeleteJobsUnavailable>().having(
            (e) => e.reason,
            'reason',
            reason,
          ),
        ),
      );
      expect(api.callsOf('preview'), isEmpty);
    }

    test('nothing known about the server reads as not confirmed', () async {
      await expectUnavailable(
        (ref) async => throw const FeatureInfoUnknown(),
        DeleteJobsUnavailableReason.notConfirmedLive,
      );
    });

    test(
      'an unread capability throws notConfirmedLive, not notAdvertised',
      () async {
        await expectUnavailable(
          (ref) async => throw StateError('app info failed'),
          DeleteJobsUnavailableReason.notConfirmedLive,
        );
      },
    );

    test(
      'a live answer without the block still reads as not advertised',
      () async {
        await expectUnavailable(
          (ref) async => null,
          DeleteJobsUnavailableReason.notAdvertised,
        );
      },
    );
  });
}
