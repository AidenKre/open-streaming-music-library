// The review controller (input → model, holds only presentation state;
// rules come from upload_review_rules.dart):
//  * the snapshot's X is stable while items arrive (Refresh adds them);
//  * Next / Previous restore each item's own values and nulls;
//  * Skip goes to the model's skip (empty edits, false);
//  * a stale version (409) keeps the item reviewable with the error, at
//    the server's new version;
//  * no auto-advance on a failure; advance only on a durable imported /
//    duplicate result.
// Plus: View track once the imported UUID resolves after a sync; preview
// stops when the item changes or the page closes; one submit at a time.
import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart' show StateProvider;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api/api_client.dart';
import 'package:frontend/api/authenticated_client.dart'
    show TokenWithheldException;
import 'package:frontend/api/gated_send.dart'
    show BindingNotVerified, BindingRefusal;
import 'package:frontend/database/database.dart' hide UploadRun;
import 'package:frontend/models/dto/upload_dtos.dart';
import 'package:frontend/models/library_permission_text.dart';
import 'package:frontend/models/metadata_edit.dart';
import 'package:frontend/models/server_blocked_reason.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/providers/providers.dart' show databaseProvider;
import 'package:frontend/services/app_info_service.dart';
import 'package:frontend/services/library_tools_pages.dart';
import 'package:frontend/services/operations/durable_submission.dart';
import 'package:frontend/services/uploads/upload_duplicate_decisions.dart';
import 'package:frontend/services/uploads/upload_intent_store.dart';
import 'package:frontend/services/uploads/upload_manager.dart';
import 'package:frontend/services/uploads/upload_review.dart';
import 'package:frontend/services/uploads/upload_review_rules.dart'
    show ReviewTryAgain;
import 'package:frontend/services/uploads/upload_run_store.dart' show UploadRun;
import 'package:frontend/services/uploads/uploads_overview.dart';
import 'package:frontend/services/uploads/uploads_overview_provider.dart';
import 'package:frontend/ui/preview_controller.dart';
import 'package:frontend/ui/uploads/upload_review_controller.dart';

import '../../helpers/duplicate_check_fixtures.dart';
import '../../helpers/fake_preview_engine.dart';
import '../../helpers/fake_uploads_api.dart' show itemJson;
import '../../helpers/query_probes.dart';
import '../../helpers/run_async_until.dart' show waitForEmission;
import '../../helpers/server_binding.dart';
import '../../helpers/sync_tombstone.dart';
import '../../helpers/test_database.dart';
import '../../helpers/upload_intent_record.dart';
import '../../repositories/catalog_seed.dart';
import '../fake_uploads_controls.dart';

UploadItem _item(
  String uuid, {
  int index = 0,
  String state = 'review_ready',
  int version = 1,
  String? title,
  String? result,
  String? holdReason,
  String batch = 'b-1',
}) => UploadItem.fromJson({
  ...itemJson(
    uuid,
    batchUuid: batch,
    filename: '$uuid.flac',
    selectionIndex: index,
    state: state,
    expectedBytes: 3,
    receivedBytes: 3,
    reviewVersion: version,
    holdReason: holdReason,
  ),
  'tag_write_supported': true,
  'result_track_uuid': result,
  'detected_metadata': {
    'v': 1,
    'tags': {'title': title ?? 'Title of $uuid', 'artist': null},
  },
});

UploadIntentRecord _intent(
  String uuid,
  String state, {
  String? code,
  String batch = 'b-1',
}) => intentRecord(
  uuid,
  batchUuid: batch,
  displayName: '$uuid.flac',
  state: state,
  lastErrorCode: code,
  localBindingId: 'bind',
);

UploadRun _run(String id) => UploadRun(
  runId: id,
  localBindingId: 'bind',
  kind: 'files',
  label: 'Run $id',
  rootPath: null,
  autoImport: false,
  state: 'sending',
  filesFound: null,
  bytesFound: null,
  filesPrepared: null,
  alreadyOnServer: null,
  leftOut: null,
  notSentLimit: null,
  createdAt: 1,
  updatedAt: 1,
);

TrackUI _track(String uuid) => TrackUI(
  uuidId: uuid,
  createdAt: 0,
  lastUpdated: 0,
  title: 'Imported $uuid',
  artist: 'Artist',
  duration: 120,
  bitrateKbps: 320,
  sampleRateHz: 44100,
  channels: 2,
  hasAlbumArt: false,
);

class _Review implements UploadReview {
  final calls = <String>[];
  List<UploadItem> snap = [];
  final snapByBatch = <String, List<UploadItem>>{};
  final snapshotErrorFor = <String, Object>{};
  Object? snapshotError;
  Set<String>? lastKeep;
  final server = <String, UploadItem>{};
  final drafts = <String, MetadataEdit>{};
  final saved = <(String, MetadataEdit)>[];
  final confirmed = <(String, int, MetadataEdit, bool)>[];
  Exception? submitError;
  Completer<void>? submitGate;

  @override
  Future<List<UploadItem>> snapshot(
    String batchUuid, {
    Set<String> keep = const {},
  }) async {
    calls.add('snapshot $batchUuid');
    lastKeep = keep;
    // The list as the server had it when the read started.
    final answer = [...(snapByBatch[batchUuid] ?? snap)];
    await snapshotGate?.future;
    if (snapshotError != null) {
      Error.throwWithStackTrace(snapshotError!, StackTrace.current);
    }
    final failed = snapshotErrorFor[batchUuid];
    if (failed != null) Error.throwWithStackTrace(failed, StackTrace.current);
    return answer;
  }

  /// When set, every snapshot() read waits for it.
  Completer<void>? snapshotGate;

  Object? itemError;
  Completer<void>? itemGate;
  Exception? draftError;
  Exception? saveError;

  /// When set, every item() read waits for its own completer here.
  bool holdEachRead = false;
  final heldReads = <(String, Completer<UploadItem>)>[];

  @override
  Future<UploadItem> item(String itemUuid) async {
    calls.add('item $itemUuid');
    if (holdEachRead) {
      final c = Completer<UploadItem>();
      heldReads.add((itemUuid, c));
      return c.future;
    }
    await itemGate?.future;
    if (itemError != null) {
      Error.throwWithStackTrace(itemError!, StackTrace.current);
    }
    return server[itemUuid] ?? snap.firstWhere((i) => i.itemUuid == itemUuid);
  }

  /// Holds one item's draft load until completed.
  final draftGates = <String, Completer<void>>{};

  @override
  Future<MetadataEdit> draftOf(String itemUuid) async {
    await draftGates[itemUuid]?.future;
    if (draftError != null) throw draftError!;
    return drafts[itemUuid] ?? const MetadataEdit.empty();
  }

  @override
  Future<void> saveDraft(String itemUuid, MetadataEdit edit) async {
    saved.add((itemUuid, edit));
    if (saveError != null) throw saveError!;
  }

  @override
  Future<void> confirm(
    UploadItem item,
    MetadataEdit edits, {
    required bool writeTags,
  }) async {
    calls.add('confirm ${item.itemUuid} v${item.reviewVersion}');
    confirmed.add((item.itemUuid, item.reviewVersion, edits, writeTags));
    await submitGate?.future;
    if (submitError != null) throw submitError!;
  }

  @override
  Future<void> skip(UploadItem item) async {
    calls.add('skip ${item.itemUuid} v${item.reviewVersion}');
    await submitGate?.future;
    if (submitError != null) throw submitError!;
  }

  @override
  Future<void> cancel(String itemUuid) async {
    calls.add('cancel $itemUuid');
    if (cancelError != null) throw cancelError!;
  }

  Exception? cancelError;

  @override
  Future<List<String>> suggestions(String key, String query) async {
    calls.add('suggestions $key $query');
    return ['$query-1'];
  }

  // No syncLibrary: the library sync after an import is the model's
  // (UploadImportSync); a call from the controller would hit
  // noSuchMethod and fail the test.

  final chosen = <String, Set<DuplicateGroup>>{};
  RetryOutcome retryOutcome = RetryOutcome.accepted;
  Exception? retryError;

  @override
  void chooseDuplicates(UploadItem item, DuplicateGroup group) {
    calls.add('choose ${item.itemUuid} v${item.reviewVersion} ${group.name}');
    (chosen[item.itemUuid] ??= {}).add(group);
  }

  @override
  Set<DuplicateGroup> chosenDuplicates(UploadItem item) =>
      chosen[item.itemUuid] ?? const {};

  @override
  Future<void> resolveDuplicate(UploadItem item, String trackUuid) async {
    calls.add('resolve ${item.itemUuid} v${item.reviewVersion} $trackUuid');
    await submitGate?.future;
    if (submitError != null) throw submitError!;
  }

  @override
  Future<RetryOutcome> backToReview(String itemUuid) async {
    calls.add('backToReview $itemUuid');
    if (retryError != null) throw retryError!;
    return retryOutcome;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late _Review review;
  late RecordingPreviewControls preview;
  late StreamController<List<UploadIntentRecord>> intents;
  late List<List<String>> watched;
  late StateProvider<UploadsOverview?> overview;
  late Map<String, StreamController<TrackUI?>> tracks;
  late StateProvider<ServerBlockedReason> blocked;
  late ProviderContainer container;

  setUp(() {
    review = _Review()
      ..snap = [
        _item('a', index: 0),
        _item('b', index: 1),
        _item('c', index: 2),
      ];
    preview = RecordingPreviewControls();
    intents = StreamController<List<UploadIntentRecord>>.broadcast();
    watched = [];
    overview = StateProvider<UploadsOverview?>(
      (ref) => fakeUploadsOverview(const []),
    );
    tracks = {};
    blocked = StateProvider<ServerBlockedReason>(
      (ref) => ServerBlockedReason.none,
    );
    container = ProviderContainer(
      overrides: [
        libraryToolsServerBlockedProvider.overrideWith(
          (ref) => ref.watch(blocked),
        ),
        uploadReviewProvider.overrideWithValue(review),
        appInfoProvider.overrideWith((ref) async => defaultAppInfo()),
        previewControlsProvider.overrideWithValue(preview),
        uploadReviewIntentsProvider.overrideWithValue((batches) {
          watched.add([...batches]);
          return intents.stream;
        }),
        uploadsOverviewProvider.overrideWith((ref) => ref.watch(overview)),
        uploadedTrackProvider.overrideWith(
          (ref, uuid) =>
              (tracks[uuid] ??= StreamController<TrackUI?>.broadcast()).stream,
        ),
      ],
    );
  });
  tearDown(() async {
    container.dispose();
    await intents.close();
    for (final t in tracks.values) {
      await t.close();
    }
  });

  Future<void> settle() => pumpEventQueue();

  /// The controller's notifications for [waitForEmission]: the listener is
  /// added first, then the controller's current state is handed over.
  void Function() Function(void Function(UploadReviewControls c) onValue)
  changesOf(UploadReviewControls c) => (onValue) {
    void listener() => onValue(c);
    c.addListener(listener);
    onValue(c);
    return () => c.removeListener(listener);
  };

  /// Confirm for the item and review version on screen (what the confirm
  /// sheet captures when it opens).
  Future<void> confirmShown(
    UploadReviewControls c, {
    required bool writeTags,
  }) => c.confirm(
    itemUuid: c.current!.itemUuid,
    reviewVersion: c.current!.reviewVersion,
    writeTags: writeTags,
  );

  Future<UploadReviewControls> started({
    String? at,
    List<UploadIntentRecord>? local,
  }) async {
    final c = container.read(uploadReviewControllerFactoryProvider)();
    await c.start('b-1', startAt: at);
    intents.add(
      local ??
          [
            _intent('a', 'review_ready'),
            _intent('b', 'review_ready'),
            _intent('c', 'review_ready'),
          ],
    );
    await settle();
    return c;
  }

  void local(Map<String, (String, String?)> states) {
    intents.add([
      for (final MapEntry(:key, :value) in states.entries)
        _intent(key, value.$1, code: value.$2),
    ]);
  }

  group('snapshot and position', () {
    test('1/X from the snapshot, at the item asked for', () async {
      final c = await started(at: 'b');
      expect(c.load, ReviewLoad.ready);
      expect(c.total, 3);
      expect(c.positionText, '2/3');
      expect(c.current!.itemUuid, 'b');
      expect(c.canPrevious, isTrue);
      expect(c.canNext, isTrue);
      c.dispose();
    });

    test('X stays put while new items get ready; Refresh adds them and '
        'keeps the current item', () async {
      final c = await started(at: 'b');
      local({
        'a': ('review_ready', null),
        'b': ('review_ready', null),
        'c': ('review_ready', null),
        'd': ('review_ready', null),
      });
      await settle();
      expect(c.total, 3);
      expect(c.moreItemsReady, isTrue);

      review.snap = [..._abc(), _item('d', index: 3)];
      await c.refresh();
      await settle();

      expect(review.lastKeep, {'a', 'b', 'c'});
      expect(c.total, 4);
      expect(c.current!.itemUuid, 'b');
      expect(c.positionText, '2/4');
      expect(c.moreItemsReady, isFalse);
      c.dispose();
    });

    test(
      'a snapshot that fails to load says so; starting again works',
      () async {
        review.snapshotError = Exception('down');
        final c = container.read(uploadReviewControllerFactoryProvider)();
        await c.start('b-1');
        expect(c.load, ReviewLoad.failed);
        review.snapshotError = null;
        await c.start('b-1');
        expect(c.load, ReviewLoad.ready);
        c.dispose();
      },
    );

    test('nothing ready: no current item, no position', () async {
      review.snap = [];
      final c = await started();
      expect(c.total, 0);
      expect(c.current, isNull);
      expect(c.positionText, '');
      c.dispose();
    });
  });

  // A failed load says why, and offers Try again only where it
  // can help (a different server or a sign-out is cleared by the banner).
  group('a failed load names its reason', () {
    Future<UploadReviewControls> failedWith(
      Object error, {
      ServerBlockedReason block = ServerBlockedReason.none,
      String? at,
    }) async {
      container.read(blocked.notifier).state = block;
      review.snapshotError = error;
      final c = container.read(uploadReviewControllerFactoryProvider)();
      await c.start('b-1', startAt: at);
      expect(c.load, ReviewLoad.failed);
      return c;
    }

    test('a different server: that reason, Try again does not help', () async {
      final c = await failedWith(
        const BindingNotVerified(BindingRefusal.differentServer),
        block: ServerBlockedReason.differentServer,
      );
      expect(c.loadUnreachable, LibraryToolsUnreachable.differentServer);
      expect(c.loadRetryHelps, isFalse);
      c.dispose();
    });

    test('signed out: that reason, Try again does not help', () async {
      final c = await failedWith(
        const BindingNotVerified(BindingRefusal.noSession),
        block: ServerBlockedReason.signedOut,
      );
      expect(c.loadUnreachable, LibraryToolsUnreachable.signedOut);
      expect(c.loadRetryHelps, isFalse);
      c.dispose();
    });

    test('not verified yet, a withheld token or a network error: needs a '
        'connection, Try again helps', () async {
      for (final error in <Object>[
        const BindingNotVerified(),
        const TokenWithheldException(),
        NetworkException('down', attemptsMade: 1),
      ]) {
        final c = await failedWith(error);
        expect(
          c.loadUnreachable,
          LibraryToolsUnreachable.needsConnection,
          reason: '$error',
        );
        expect(c.loadRetryHelps, isTrue, reason: '$error');
        c.dispose();
      }
    });

    test('any other failure: no reason, Try again helps', () async {
      final c = await failedWith(StateError('broken'));
      expect(c.loadUnreachable, isNull);
      expect(c.loadRetryHelps, isTrue);
      c.dispose();
    });

    // The server's own sentence for a refusal it calls final is the page's
    // sentence; a retryable answer or any other failure has none.
    ApiException refusedWith({required bool retryable}) => ApiException(
      503,
      jsonEncode({
        'detail': {
          'error': 'library_folder_unusable',
          'message': libraryPermissionText,
          'retryable': retryable,
        },
      }),
    );

    test('a final refusal from the server: its sentence, no reason, and a '
        'later load that succeeds clears it', () async {
      final c = await failedWith(refusedWith(retryable: false));
      expect(c.loadRefusal, libraryPermissionText);
      expect(c.loadUnreachable, isNull);
      review.snapshotError = null;
      await c.start('b-1');
      expect(c.load, ReviewLoad.ready);
      expect(c.loadRefusal, isNull);
      c.dispose();
    });

    test(
      'a retryable answer or any other failure has no server sentence',
      () async {
        final retryable = await failedWith(refusedWith(retryable: true));
        expect(retryable.loadRefusal, isNull);
        retryable.dispose();
        final other = await failedWith(StateError('broken'));
        expect(other.loadRefusal, isNull);
        other.dispose();
      },
    );

    // While the session is blocked, the banner's reason is the page's
    // reason, whatever made the load fail: Try again cannot clear a block.
    test('any other failure while the session is blocked: the block\'s '
        'reason, Try again does not help', () async {
      final c = await failedWith(
        StateError('broken'),
        block: ServerBlockedReason.signedOut,
      );
      expect(c.loadUnreachable, LibraryToolsUnreachable.signedOut);
      expect(c.loadRetryHelps, isFalse);
      c.dispose();
    });

    test('any other failure, then the session signs out: the block\'s '
        'reason, Try again does not help', () async {
      final c = await failedWith(StateError('broken'));
      var notified = 0;
      c.addListener(() => notified++);
      container.read(blocked.notifier).state = ServerBlockedReason.signedOut;
      await settle();
      expect(notified, greaterThan(0));
      expect(c.loadUnreachable, LibraryToolsUnreachable.signedOut);
      expect(c.loadRetryHelps, isFalse);
      c.dispose();
    });

    test(
      'the session blocking after the failure changes the reason and '
      'takes Try again away; a load that then succeeds has no reason',
      () async {
        final c = await failedWith(const BindingNotVerified());
        var notified = 0;
        c.addListener(() => notified++);
        container.read(blocked.notifier).state = ServerBlockedReason.signedOut;
        await settle();
        expect(notified, greaterThan(0));
        expect(c.loadUnreachable, LibraryToolsUnreachable.signedOut);
        expect(c.loadRetryHelps, isFalse);

        container.read(blocked.notifier).state = ServerBlockedReason.none;
        review.snapshotError = null;
        await c.start('b-1');
        expect(c.load, ReviewLoad.ready);
        expect(c.loadUnreachable, isNull);
        c.dispose();
      },
    );
  });

  // The review: a load refused while the session shows a different
  // server does not keep the different-server sentence once the bound
  // server answers again (the block clears): the page then shows the
  // generic failure with Try again. It does not reload by itself.
  group('the review forgets a different-server reason when the '
      'server block clears', () {
    int snapshots() =>
        review.calls.where((c) => c.startsWith('snapshot')).length;

    Future<UploadReviewControls> refusedAsDifferentServer({
      Object error = const BindingNotVerified(BindingRefusal.differentServer),
    }) async {
      container.read(blocked.notifier).state =
          ServerBlockedReason.differentServer;
      review.snapshotError = error;
      final c = container.read(uploadReviewControllerFactoryProvider)();
      await c.start('b-1', startAt: 'b');
      expect(c.loadUnreachable, LibraryToolsUnreachable.differentServer);
      expect(c.loadRetryHelps, isFalse);
      return c;
    }

    /// The bound server answers again: the session's block clears.
    Future<void> blockClears() async {
      container.read(blocked.notifier).state = ServerBlockedReason.none;
      await settle();
    }

    test(
      'the block clears: the generic failure with Try again, nothing read',
      () async {
        final c = await refusedAsDifferentServer();
        var notified = 0;
        c.addListener(() => notified++);
        await blockClears();
        expect(notified, greaterThan(0));
        expect(c.load, ReviewLoad.failed);
        expect(c.loadUnreachable, isNull);
        expect(c.loadRetryHelps, isTrue);
        expect(snapshots(), 1);
        c.dispose();
      },
    );

    test('also when the load had failed for want of a connection while the '
        'block showed', () async {
      final c = await refusedAsDifferentServer(
        error: NetworkException('down', attemptsMade: 1),
      );
      await blockClears();
      expect(c.loadUnreachable, isNull);
      expect(c.loadRetryHelps, isTrue);
      c.dispose();
    });

    test('then Try again shows the files, at the item asked for', () async {
      final c = await refusedAsDifferentServer();
      await blockClears();
      review.snapshotError = null;
      await c.start('b-1', startAt: 'b');
      expect(c.load, ReviewLoad.ready);
      expect(c.current!.itemUuid, 'b');
      c.dispose();
    });

    test('while the server is still different, the reason stays', () async {
      final c = await refusedAsDifferentServer();
      await settle();
      expect(c.loadUnreachable, LibraryToolsUnreachable.differentServer);
      expect(c.loadRetryHelps, isFalse);
      c.dispose();
    });

    test('a closed page hears nothing when the block clears', () async {
      final c = await refusedAsDifferentServer();
      var notified = 0;
      c.addListener(() => notified++);
      c.dispose();
      await blockClears();
      expect(notified, 0);
      expect(snapshots(), 1);
    });

    test(
      'a block that returns after clearing takes Try again away again',
      () async {
        final c = await refusedAsDifferentServer();
        await blockClears();
        expect(c.loadRetryHelps, isTrue);
        container.read(blocked.notifier).state = ServerBlockedReason.signedOut;
        await settle();
        expect(c.loadUnreachable, LibraryToolsUnreachable.signedOut);
        expect(c.loadRetryHelps, isFalse);
        expect(snapshots(), 1);
        c.dispose();
      },
    );

    test('a failure that needed a connection while signed out: once the '
        'sign-out clears, the generic failure with Try again, and nothing '
        'reloads by itself', () async {
      container.read(blocked.notifier).state = ServerBlockedReason.signedOut;
      review.snapshotError = const BindingNotVerified();
      final c = container.read(uploadReviewControllerFactoryProvider)();
      await c.start('b-1');
      expect(c.loadUnreachable, LibraryToolsUnreachable.signedOut);
      expect(c.loadRetryHelps, isFalse);
      await blockClears();
      expect(snapshots(), 1);
      expect(c.load, ReviewLoad.failed);
      expect(c.loadUnreachable, isNull);
      expect(c.loadRetryHelps, isTrue);
      c.dispose();
    });
  });

  group('drafts and navigation', () {
    test(
      "Next and Previous restore each item's own values and nulls",
      () async {
        review.drafts['b'] = const MetadataEdit.empty().set('title', 'Bee');
        final c = await started();
        expect(c.detectedValue('title'), 'Title of a');

        final aEdit = const MetadataEdit.empty().set('title', null);
        c.editChanged(aEdit);
        await settle();
        expect(review.saved.last, ('a', aEdit));

        await c.next();
        expect(c.current!.itemUuid, 'b');
        expect(c.edit, const MetadataEdit.empty().set('title', 'Bee'));
        expect(c.detectedValue('title'), 'Title of b');

        await c.next();
        expect(c.edit, const MetadataEdit.empty());
        expect(c.canNext, isFalse);

        await c.previous();
        await c.previous();
        expect(c.current!.itemUuid, 'a');
        expect(c.edit.isTouched('title'), isTrue);
        expect(c.edit.values['title'], isNull);
        expect(c.canPrevious, isFalse);
        c.dispose();
      },
    );

    test('moving to an item reads it again (current version)', () async {
      final c = await started();
      review.server['b'] = _item('b', index: 1, version: 5);
      await c.next();
      expect(review.calls, contains('item b'));
      expect(c.current!.reviewVersion, 5);
      c.dispose();
    });

    test('a failed re-read on Next still moves, showing the item as last '
        'read, and is never thrown', () async {
      review.drafts['b'] = const MetadataEdit.empty().set('title', 'Bee');
      final c = await started();
      review.itemError = Exception('offline');
      await c.next();
      expect(c.current!.itemUuid, 'b');
      expect(c.positionText, '2/3');
      expect(c.edit, const MetadataEdit.empty().set('title', 'Bee'));
      c.dispose();
    });

    test(
      'the preview stops when the item changes and when the page closes',
      () async {
        final c = await started();
        await c.next();
        expect(preview.calls, contains('close'));
        preview.calls.clear();
        c.dispose();
        expect(preview.calls, contains('close'));
      },
    );

    // The preview stops when the person asks to move on, before the next
    // item's draft is read: a preview that starts to sound during that read
    // would leave the music paused once it is closed.
    for (final (name, from, to) in [
      ('Next', 'a', 'b'),
      ('Previous', 'b', 'a'),
    ]) {
      test(
        '$name stops the preview before the item\'s draft is read',
        () async {
          final c = await started(at: from);
          final gate = review.draftGates[to] = Completer<void>();
          final moving = name == 'Next' ? c.next() : c.previous();
          await settle();
          expect(
            c.current!.itemUuid,
            from,
            reason: 'precondition: the draft is still being read',
          );
          expect(preview.calls, ['close']);
          gate.complete();
          await moving;
          expect(c.current!.itemUuid, to);
          c.dispose();
        },
      );
    }

    for (final name in ['Import', 'Skip']) {
      test('the move after $name stops the preview before the next item\'s '
          'draft is read', () async {
        final c = await started();
        if (name == 'Import') {
          await confirmShown(c, writeTags: false);
        } else {
          await c.skip();
        }
        local({'a': ('review_submitted', null), 'b': ('review_ready', null)});
        await settle();
        preview.calls.clear();
        final gate = review.draftGates['b'] = Completer<void>();
        review.server['a'] = _item('a', state: 'imported', result: 't-1');
        local({'a': ('imported', null), 'b': ('review_ready', null)});
        await settle();
        expect(
          c.current!.itemUuid,
          'a',
          reason: 'precondition: the next draft is still being read',
        );
        expect(preview.calls, ['close']);
        gate.complete();
        await settle();
        expect(c.current!.itemUuid, 'b');
        c.dispose();
      });
    }

    test('a preview started while the next item\'s draft is read is stopped '
        'when the item changes', () async {
      final c = await started();
      final gate = review.draftGates['b'] = Completer<void>();
      final moving = c.next();
      await settle();
      // The item on screen is still a: its Play preview can be tapped.
      await preview.playStaged('a');
      gate.complete();
      await moving;
      expect(c.current!.itemUuid, 'b');
      expect(
        preview.calls.last,
        'close',
        reason: 'a\'s preview does not play on over b',
      );
      c.dispose();
    });

    test('the form fields are the server\'s editable track fields, else '
        'the built-in list', () async {
      final c = await started();
      expect([for (final f in c.fields) f.key], contains('title'));
      expect(c.fields, isNotEmpty);
      c.dispose();
    });

    test('suggestions come from the model', () async {
      final c = await started();
      expect(await c.suggestions('artist', 'Ra'), ['Ra-1']);
      c.dispose();
    });
  });

  group('submit', () {
    test('Confirm sends the current draft and the write-tags choice at the '
        "item's version", () async {
      final c = await started();
      final edit = const MetadataEdit.empty().set('album', 'X');
      c.editChanged(edit);
      await confirmShown(c, writeTags: true);
      expect(review.confirmed.single, ('a', 1, edit, true));
      c.dispose();
    });

    test('Skip goes to the model skip (empty edits, no tag writing)', () async {
      final c = await started();
      c.editChanged(const MetadataEdit.empty().set('title', 'ignored'));
      await c.skip();
      expect(review.calls, contains('skip a v1'));
      expect(review.confirmed, isEmpty);
      c.dispose();
    });

    test(
      'one submit at a time: a second tap while sending sends nothing',
      () async {
        review.submitGate = Completer<void>();
        final c = await started();
        final first = confirmShown(c, writeTags: false);
        await settle();
        expect(c.busy, isTrue);
        await confirmShown(c, writeTags: false);
        await c.skip();
        review.submitGate!.complete();
        await first;
        expect(
          review.calls.where(
            (x) => x.startsWith('confirm') || x.startsWith('skip'),
          ),
          hasLength(1),
        );
        expect(c.busy, isFalse);
        c.dispose();
      },
    );

    // Cancel and the duplicate choice wait for a review submit, like Confirm
    // and Skip.
    test('while a submit is being sent, Cancel and the duplicate choice do '
        'nothing; Cancel works again once the submit ended', () async {
      review.submitGate = Completer<void>();
      final c = await started();
      final first = confirmShown(c, writeTags: false);
      await settle();
      expect(c.busy, isTrue);
      expect(c.current!.canCancel, isTrue);
      expect(c.current!.canDecideDuplicates, isTrue);

      await c.cancelItem();
      c.chooseDuplicates(DuplicateGroup.library);
      expect(
        review.calls.where(
          (x) => x.startsWith('cancel') || x.startsWith('choose'),
        ),
        isEmpty,
      );
      expect(review.chosen, isEmpty);

      review.submitGate!.complete();
      await first;
      expect(c.busy, isFalse);
      await c.cancelItem();
      expect(review.calls, contains('cancel a'));
      c.dispose();
    });

    test(
      'offline: Confirm and Skip send nothing, Cancel is still sent',
      () async {
        final c = await started();
        container.read(overview.notifier).state = fakeUploadsOverview(
          const [],
          availability: UploadsAvailability.offline,
        );
        await settle();
        expect(c.current!.canConfirm, isFalse);
        await confirmShown(c, writeTags: false);
        await c.skip();
        await c.cancelItem();
        expect(review.confirmed, isEmpty);
        expect(review.calls.where((x) => x.startsWith('skip')), isEmpty);
        expect(review.calls.where((x) => x.startsWith('cancel')).length, 1);
        c.dispose();
      },
    );

    test('an Import tapped for the file on screen while offline says nothing '
        'was imported', () async {
      final c = await started();
      final opened = (c.current!.itemUuid, c.current!.reviewVersion);
      container.read(overview.notifier).state = fakeUploadsOverview(
        const [],
        availability: UploadsAvailability.offline,
      );
      await settle();
      await c.confirm(
        itemUuid: opened.$1,
        reviewVersion: opened.$2,
        writeTags: false,
      );
      expect(review.confirmed, isEmpty);
      expect(c.notice, 'Unavailable while offline. Nothing was imported.');
      c.dispose();
    });

    test('an Import tapped while transfers are paused says the server cannot '
        'be reached', () async {
      final c = await started();
      final opened = (c.current!.itemUuid, c.current!.reviewVersion);
      container.read(overview.notifier).state = fakeUploadsOverview(
        const [],
        transfersPaused: true,
      );
      await settle();
      await c.confirm(
        itemUuid: opened.$1,
        reviewVersion: opened.$2,
        writeTags: false,
      );
      expect(review.confirmed, isEmpty);
      expect(
        c.notice,
        "Can't reach your server right now. Nothing was imported.",
      );
      c.dispose();
    });

    test('an Import tapped while network features are paused says nothing '
        'was imported', () async {
      final c = await started();
      final opened = (c.current!.itemUuid, c.current!.reviewVersion);
      container.read(overview.notifier).state = fakeUploadsOverview(
        const [],
        availability: UploadsAvailability.serverBlocked,
      );
      await settle();
      await c.confirm(
        itemUuid: opened.$1,
        reviewVersion: opened.$2,
        writeTags: false,
      );
      expect(review.confirmed, isEmpty);
      expect(
        c.notice,
        'Unavailable while network features are paused. Nothing was '
        'imported.',
      );
      c.dispose();
    });

    test('a changed request under the same version is explained', () async {
      review.submitError = SubmissionConflict('op');
      final c = await started();
      await confirmShown(c, writeTags: false);
      expect(c.notice, 'This file is already being imported.');
      c.dispose();
    });

    test('an unexpected failure is explained, never thrown', () async {
      review.submitError = Exception('boom');
      final c = await started();
      await c.skip();
      expect(c.notice, 'Something went wrong. Try again.');
      c.dispose();
    });

    // The item has no upload record on this device: nothing was sent, so
    // nothing is reported as done; the list is read again from the server
    // (which records a file of a local archive again; a top-level item gets
    // its record when Uploads is entered again) and the review says why
    // nothing happened, without a Try again.
    for (final action in ['confirm', 'skip']) {
      test('$action for an item this device has no record of: nothing is '
          'reported done, the list reloads, and the reason is shown', () async {
        review.submitError = const UploadIntentMissing();
        final c = await started();
        final snapshots = review.calls
            .where((x) => x.startsWith('snapshot'))
            .length;
        action == 'confirm'
            ? await confirmShown(c, writeTags: false)
            : await c.skip();
        await settle();
        expect(
          c.notice,
          "This file isn't in this device's list of uploads, so nothing "
          'was sent.',
        );
        expect(
          review.calls.where((x) => x.startsWith('snapshot')).length,
          snapshots + 1,
        );
        expect(c.lastImported, isNull);
        expect(c.busy, isFalse);
        expect(c.current!.itemUuid, 'a');
        c.dispose();
      });
    }

    test('each failing action names its cause', () async {
      final down = NetworkException('down', attemptsMade: 1);
      final busy = ApiException(503, '{"detail": {"error": "database_busy"}}');
      final conflict = ApiException(
        409,
        '{"detail": {"error": "upload_review_version_conflict"}}',
      );
      const reach = "Can't reach your server right now.";
      const busyText = 'The server is busy. Try again in a moment.';
      const conflictText =
          'This file changed on the server since you opened it. Check it and '
          'confirm again.';

      review.submitError = down;
      var c = await started();
      await c.skip();
      expect(c.notice, reach);
      c.dispose();

      review.submitError = null;
      review.cancelError = busy;
      c = await started();
      await c.cancelItem();
      expect(c.notice, busyText);
      c.dispose();

      review.cancelError = null;
      review.retryError = conflict;
      review.snap = [
        reviewItem(
          'a',
          state: 'duplicate_conflict',
          version: 3,
          check: duplicateCheckJson(),
          conflicts: [libraryMatchJson('t-new')],
        ),
      ];
      c = await started(local: [_intent('a', 'duplicate_conflict')]);
      await c.backToReview();
      expect(c.notice, conflictText);
      c.dispose();

      review.retryError = null;
      c = await started();
      review.snapshotError = const TokenWithheldException();
      await c.refresh();
      expect(c.notice, reach);
      c.dispose();
    });

    test('Cancel this item cancels the current item', () async {
      final c = await started(at: 'c');
      await c.cancelItem();
      expect(review.calls, contains('cancel c'));
      c.dispose();
    });

    test('Cancel for an item this device has no record of: the list '
        'reloads and the reason is shown', () async {
      review.cancelError = const UploadIntentMissing();
      final c = await started();
      final snapshots = review.calls
          .where((x) => x.startsWith('snapshot'))
          .length;
      await c.cancelItem();
      await settle();
      expect(
        c.notice,
        "This file isn't in this device's list of uploads, so nothing "
        'was sent.',
      );
      expect(
        review.calls.where((x) => x.startsWith('snapshot')).length,
        snapshots + 1,
      );
      c.dispose();
    });
  });

  // The review page reads the same other-device check as the Uploads page.
  group('another device is sending the upload', () {
    test('a waiting row reads as being sent while the upload is seen '
        'arriving, and as not found here once it is not', () async {
      final c = await started(
        local: [
          _intent('a', 'on_other_device'),
          _intent('b', 'review_ready'),
          _intent('c', 'review_ready'),
        ],
      );
      container.read(overview.notifier).state = fakeUploadsOverview(
        const [],
        otherDeviceSending: {'b-1'},
      );
      await settle();
      expect(c.current!.statusText, 'Waiting for the file');
      expect(c.current!.errorText, 'Another device is sending this upload.');

      container.read(overview.notifier).state = fakeUploadsOverview(const []);
      await settle();
      expect(
        c.current!.errorText,
        "This device cannot find this file, so it can't send it. Cancel it "
        'and add it again.',
      );
      c.dispose();
    });

    test('a row being received from another device reads as such; paused '
        'transfers read Paused, as on the Uploads page', () async {
      final c = await started(
        local: [
          _intent('a', 'receiving'),
          _intent('b', 'review_ready'),
          _intent('c', 'review_ready'),
        ],
      );
      expect(c.current!.statusText, 'Uploading from another device');
      container.read(overview.notifier).state = fakeUploadsOverview(
        const [],
        transfersPaused: true,
      );
      await settle();
      expect(c.current!.statusText, 'Paused');
      c.dispose();
    });

    test('while transfers are paused Cancel this item still works, and '
        'everything that needs the server is off', () async {
      final c = await started();
      container.read(overview.notifier).state = fakeUploadsOverview(
        const [],
        transfersPaused: true,
      );
      await settle();
      expect(c.current!.canCancel, isTrue);
      expect(c.current!.canConfirm, isFalse);
      expect(c.current!.canSkip, isFalse);
      expect(c.current!.canPreview, isFalse);
      c.dispose();
    });

    test('while offline Cancel this item still works, and everything that '
        'needs the server is off', () async {
      final c = await started();
      container.read(overview.notifier).state = fakeUploadsOverview(
        const [],
        availability: UploadsAvailability.offline,
      );
      await settle();
      expect(c.current!.canCancel, isTrue);
      expect(c.current!.canConfirm, isFalse);
      await c.cancelItem();
      expect(review.calls.where((x) => x.startsWith('cancel')).length, 1);
      c.dispose();
    });
  });

  group('outcomes', () {
    test('a durable import advances, asks for a library sync and remembers '
        'what was imported', () async {
      final c = await started();
      await confirmShown(c, writeTags: false);
      local({'a': ('review_submitted', null), 'b': ('review_ready', null)});
      await settle();
      expect(c.current!.inFlight, isTrue);
      expect(c.current!.itemUuid, 'a');

      review.server['a'] = _item('a', state: 'imported', result: 't-1');
      local({'a': ('imported', null), 'b': ('review_ready', null)});
      await settle();

      expect(c.current!.itemUuid, 'b');
      expect(c.positionText, '2/3');
      expect(c.lastImported!.displayName, 'a.flac');
      c.dispose();
    });

    test('closed as a duplicate also advances', () async {
      final c = await started();
      local({'a': ('committing', null)});
      await settle();
      review.server['a'] = _item('a', state: 'duplicate', result: 't-9');
      local({'a': ('duplicate', null)});
      await settle();
      expect(c.current!.itemUuid, 'b');
      c.dispose();
    });

    test('r1 (7B.2d) #1 closed as a duplicate is reported as already in the '
        'library; an import is not', () async {
      final c = await started();
      local({'a': ('committing', null)});
      await settle();
      review.server['a'] = _item('a', state: 'duplicate', result: 't-9');
      local({'a': ('duplicate', null)});
      await settle();
      expect(c.lastImported!.alreadyInLibrary, isTrue);

      local({'a': ('duplicate', null), 'b': ('committing', null)});
      await settle();
      review.server['b'] = _item('b', state: 'imported', result: 't-2');
      local({'a': ('duplicate', null), 'b': ('imported', null)});
      await settle();
      expect(c.lastImported!.displayName, 'b.flac');
      expect(c.lastImported!.alreadyInLibrary, isFalse);
      c.dispose();
    });

    test('a failed import does not advance; the item stays reviewable at '
        'its new version with the reason', () async {
      final c = await started();
      local({'a': ('review_submitted', null)});
      await settle();
      review.server['a'] = _item('a', version: 2);
      local({'a': ('review_ready', 'upload_commit_failed')});
      await settle();

      expect(c.current!.itemUuid, 'a');
      expect(c.current!.reviewable, isTrue);
      expect(c.current!.reviewVersion, 2);
      expect(c.current!.errorText, isNotNull);

      await confirmShown(c, writeTags: false);
      expect(review.confirmed.single.$2, 2);
      c.dispose();
    });

    test('a stale version (409) keeps the item reviewable with the error '
        'and the next Confirm uses the server version', () async {
      final c = await started();
      local({'a': ('review_submitted', null)});
      await settle();
      review.server['a'] = _item('a', version: 3);
      local({'a': ('review_ready', 'upload_review_version_conflict')});
      await settle();

      expect(c.current!.itemUuid, 'a');
      expect(
        c.current!.errorText,
        'This file changed on the server since you opened it. Check it '
        'and confirm again.',
      );
      await confirmShown(c, writeTags: false);
      expect(review.confirmed.single.$2, 3);
      c.dispose();
    });

    test('a conflict or an expiry never advances', () async {
      final c = await started();
      for (final s in ['duplicate_conflict', 'expired']) {
        local({'a': ('committing', null)});
        await settle();
        local({'a': (s, null)});
        await settle();
        expect(c.current!.itemUuid, 'a', reason: s);
      }
      expect(c.current!.canConfirm, isFalse);
      c.dispose();
    });

    test('an item imported elsewhere while the user is on another item does '
        'not move the user', () async {
      final c = await started(at: 'b');
      local({'a': ('committing', null), 'b': ('review_ready', null)});
      await settle();
      review.server['a'] = _item('a', state: 'imported', result: 't-1');
      local({'a': ('imported', null), 'b': ('review_ready', null)});
      await settle();
      expect(c.current!.itemUuid, 'b');
      c.dispose();
    });

    test('the last item imported: the review stays on it, done', () async {
      final c = await started(at: 'c');
      local({'c': ('committing', null)});
      await settle();
      review.server['c'] = _item('c', state: 'imported', result: 't-3');
      local({'c': ('imported', null)});
      await settle();
      expect(c.current!.itemUuid, 'c');
      expect(c.current!.done, isTrue);
      c.dispose();
    });
  });

  // Over real Drift: the imported track resolves through the local mirror,
  // and a sync tombstone deleting it takes View track away; the outcome
  // stays.
  group('View track after a tombstone (real Drift)', () {
    late AppDatabase db;

    setUp(() async {
      db = testDatabase(closeAtEnd: false);
      // The live scope first: its reads end before the database closes.
      addTearDown(() async {
        container.dispose();
        await db.close();
      });
      final seed = CatalogSeed(db);
      await seed.artist(1, 'Aria');
      await seed.album(1, artistId: 1, name: 'One');
      await seed.track('t-3', artistId: 1, albumId: 1);
      container.dispose();
      container = ProviderContainer(
        overrides: [
          databaseProvider.overrideWithValue(db),
          uploadReviewProvider.overrideWithValue(review),
          appInfoProvider.overrideWith((ref) async => defaultAppInfo()),
          previewControlsProvider.overrideWithValue(preview),
          uploadReviewIntentsProvider.overrideWithValue((_) => intents.stream),
          uploadsOverviewProvider.overrideWith((ref) => ref.watch(overview)),
        ],
      );
    });

    test('resolves while the track exists; a tombstone removes it and the '
        'imported outcome stays', () async {
      final c = await started(at: 'c');
      local({'c': ('committing', null)});
      await settle();
      review.server['c'] = _item('c', state: 'imported', result: 't-3');
      await waitForEmission<UploadReviewControls>(
        subscribe: changesOf(c),
        matches: (c) => c.currentTrack?.uuidId == 't-3',
        trigger: () => local({'c': ('imported', null)}),
      );
      expect(c.currentTrack?.uuidId, 't-3');
      expect(c.lastImported?.track?.uuidId, 't-3');
      final status = c.current!.statusText;

      await waitForEmission<UploadReviewControls>(
        subscribe: changesOf(c),
        matches: (c) => c.currentTrack == null,
        trigger: () => applySyncTombstone(db, ['t-3']),
      );

      expect(c.currentTrack, isNull, reason: 'no View track on the item');
      expect(
        c.lastImported!.track,
        isNull,
        reason: 'no View track on the imported line',
      );
      expect(c.lastImported!.displayName, 'c.flac');
      expect(c.current!.itemUuid, 'c');
      expect(c.current!.done, isTrue);
      expect(c.current!.statusText, status, reason: 'the outcome is kept');
      c.dispose();
    });
  });

  // The import already succeeded on the server (the intent turned imported /
  // duplicate); a failed follow-up read of the item must not lose the
  // advance or the note (the advance follows the durable result); the read
  // is tried again, so View track still appears. The library sync itself is
  // the model's (upload_import_sync_test.dart).
  group('U32-FE-UPL-REVIEW-B-01 a failed read at the import', () {
    test('still advances and notes the import', () async {
      final c = await started();
      local({'a': ('committing', null), 'b': ('review_ready', null)});
      await settle();
      review.itemError = Exception('offline');
      local({'a': ('imported', null), 'b': ('review_ready', null)});
      await settle();

      expect(c.current!.itemUuid, 'b');
      expect(c.positionText, '2/3');
      expect(c.lastImported!.displayName, 'a.flac');
      expect(c.lastImported!.alreadyInLibrary, isFalse);
      expect(c.lastImported!.track, isNull);
      c.dispose();
    });

    test(
      'closed as a duplicate: advances and says already in the library',
      () async {
        final c = await started();
        local({'a': ('committing', null)});
        await settle();
        review.itemError = Exception('offline');
        local({'a': ('duplicate', null)});
        await settle();

        expect(c.current!.itemUuid, 'b');
        expect(c.lastImported!.displayName, 'a.flac');
        expect(c.lastImported!.alreadyInLibrary, isTrue);
        c.dispose();
      },
    );

    test(
      'the read is tried again on the next intent change; View track '
      'appears once it lands and the track resolves; then no more reads',
      () async {
        final c = await started(at: 'c');
        local({'c': ('committing', null)});
        await settle();
        review.itemError = Exception('offline');
        local({'c': ('imported', null)});
        await settle();
        expect(c.current!.itemUuid, 'c');
        expect(c.current!.done, isTrue);
        expect(c.lastImported!.displayName, 'c.flac');
        expect(c.currentTrack, isNull);

        // Still failing: tried again, nothing thrown, nothing lost.
        review.calls.clear();
        local({'c': ('imported', null), 'b': ('review_ready', null)});
        await settle();
        expect(review.calls, contains('item c'));
        expect(c.lastImported!.displayName, 'c.flac');

        review.itemError = null;
        review.server['c'] = _item('c', state: 'imported', result: 't-3');
        review.calls.clear();
        local({'c': ('imported', null), 'b': ('committing', null)});
        await settle();
        expect(review.calls, contains('item c'));

        tracks['t-3']!.add(_track('t-3'));
        await settle();
        expect(c.currentTrack!.uuidId, 't-3');
        expect(c.lastImported!.track!.uuidId, 't-3');

        review.calls.clear();
        local({'c': ('imported', null), 'b': ('review_ready', null)});
        await settle();
        expect(review.calls, isNot(contains('item c')));
        c.dispose();
      },
    );
  });

  group('U32-FE-UPL-REVIEW-B-01 review r1', () {
    Future<UploadReviewControls> importedWithFailedRead() async {
      final c = await started(at: 'c');
      local({'c': ('committing', null)});
      await settle();
      review.itemError = Exception('offline');
      local({'c': ('imported', null)});
      await settle();
      review.itemError = null;
      return c;
    }

    test('#2 a retry read still under way is not started again', () async {
      final c = await importedWithFailedRead();
      review.holdEachRead = true;
      review.calls.clear();
      for (var i = 0; i < 3; i++) {
        local({'c': ('imported', null), 'b': ('review_ready', null)});
        await settle();
      }
      expect(review.calls.where((x) => x == 'item c'), hasLength(1));

      final (uuid, read) = review.heldReads.single;
      expect(uuid, 'c');
      read.complete(_item('c', index: 2, state: 'imported', result: 't-3'));
      await settle();
      tracks['t-3']!.add(_track('t-3'));
      await settle();
      expect(c.lastImported!.track!.uuidId, 't-3');
      c.dispose();
    });

    test('#3 a Refresh after the failed read fills View track; no more '
        'retry reads', () async {
      final c = await importedWithFailedRead();
      review.snap = [
        _item('a', index: 0),
        _item('b', index: 1),
        _item('c', index: 2, state: 'imported', result: 't-3'),
      ];
      await c.refresh();
      await settle();
      tracks['t-3']!.add(_track('t-3'));
      await settle();
      expect(c.currentTrack!.uuidId, 't-3');
      expect(c.lastImported!.track!.uuidId, 't-3');

      review.calls.clear();
      local({'c': ('imported', null), 'b': ('review_ready', null)});
      await settle();
      expect(review.calls, isNot(contains('item c')));
      c.dispose();
    });

    // An intent write (each draft save on the next item) must not re-ask a
    // read the server refuses for good (a pruned item answers 404). A
    // definitive refusal ends the retries; anything else is retried.
    Future<UploadReviewControls> importedWithRefusedRead(Object error) async {
      final c = await started(at: 'c');
      local({'c': ('committing', null)});
      await settle();
      review.itemError = error;
      local({'c': ('imported', null)});
      await settle();
      expect(c.lastImported!.displayName, 'c.flac');
      review.calls.clear();
      return c;
    }

    test(
      'B-07 a read refused for good is not asked again on later changes',
      () async {
        final c = await importedWithRefusedRead(
          ApiException(404, '{"detail": {"error": "upload_item_not_found"}}'),
        );
        for (var i = 0; i < 2; i++) {
          local({'c': ('imported', null), 'b': ('review_ready', null)});
          await settle();
          local({'c': ('imported', null), 'b': ('committing', null)});
          await settle();
        }
        expect(review.calls, isNot(contains('item c')));
        c.dispose();
      },
    );

    for (final (name, error) in [
      ('429', ApiException(429, '{"detail": {"error": "rate_limited"}}')),
      (
        'retryable 409',
        ApiException(409, '{"detail": {"error": "busy", "retryable": true}}'),
      ),
    ]) {
      test(
        'B-07 a refusal that may change ($name) is still asked again',
        () async {
          final c = await importedWithRefusedRead(error);
          local({'c': ('imported', null), 'b': ('review_ready', null)});
          await settle();
          expect(review.calls, contains('item c'));
          c.dispose();
        },
      );
    }
  });

  group('View track', () {
    test(
      'offered only once the imported track resolves after the sync',
      () async {
        final c = await started(at: 'c');
        local({'c': ('committing', null)});
        await settle();
        review.server['c'] = _item('c', state: 'imported', result: 't-3');
        local({'c': ('imported', null)});
        await settle();
        expect(c.currentTrack, isNull);
        expect(c.lastImported!.track, isNull);

        tracks['t-3']!.add(_track('t-3'));
        await settle();

        expect(c.currentTrack!.uuidId, 't-3');
        expect(c.lastImported!.track!.uuidId, 't-3');
        c.dispose();
      },
    );

    test('a ready item has no track to view', () async {
      final c = await started();
      expect(c.currentTrack, isNull);
      expect(c.lastImported, isNull);
      c.dispose();
    });
  });

  group('review r1', () {
    // The move does not wait for the re-read, so the screen, the draft and
    // the submit are on the new item at once and stay together while the
    // re-read is out.
    test('#4 while Next re-reads the next item, the screen, the draft and '
        'the submit stay on the item shown', () async {
      final c = await started();
      review.itemGate = Completer<void>();
      final moving = c.next();
      await settle();

      expect(c.current!.itemUuid, 'b');
      final typed = const MetadataEdit.empty().set('title', 'for b');
      c.editChanged(typed);
      expect(review.saved.last, ('b', typed));
      await confirmShown(c, writeTags: false);
      expect(review.confirmed.single.$1, 'b');

      review.itemGate!.complete();
      await moving;
      expect(c.current!.itemUuid, 'b');
      expect(c.edit, typed);
      c.dispose();
    });

    // Navigation never waits on a gated network read.
    test('7-R1-20 a held re-read never blocks Next or Previous', () async {
      final c = await started();
      review.itemGate = Completer<void>();
      var moved = false;
      unawaited(c.next().then((_) => moved = true));
      await settle();
      expect(moved, isTrue);
      expect(c.current!.itemUuid, 'b');
      expect(c.positionText, '2/3');

      var back = false;
      unawaited(c.previous().then((_) => back = true));
      await settle();
      expect(back, isTrue);
      expect(c.current!.itemUuid, 'a');
      review.itemGate!.complete();
      await settle();
      expect(c.current!.itemUuid, 'a');
      c.dispose();
    });

    test(
      '7-R1-20 the re-read lands later and updates the item it read',
      () async {
        final c = await started();
        review.itemGate = Completer<void>();
        review.server['b'] = _item('b', index: 1, version: 5);
        unawaited(c.next());
        await settle();
        expect(c.current!.itemUuid, 'b');
        expect(c.current!.reviewVersion, 1);

        review.itemGate!.complete();
        await settle();
        expect(c.current!.itemUuid, 'b');
        expect(c.current!.reviewVersion, 5);
        c.dispose();
      },
    );

    test('7-R1-20 a re-read that lands after the user moved on does not move '
        'the review back', () async {
      final c = await started();
      review.itemGate = Completer<void>();
      review.server['b'] = _item('b', index: 1, version: 5);
      unawaited(c.next());
      await settle();
      unawaited(c.next());
      await settle();
      expect(c.current!.itemUuid, 'c');

      review.itemGate!.complete();
      await settle();
      expect(c.current!.itemUuid, 'c');
      expect(c.positionText, '3/3');
      c.dispose();
    });

    test('7-R1-20 leaving the page while a re-read is held is quiet', () async {
      final c = await started();
      review.itemGate = Completer<void>();
      unawaited(c.next());
      await settle();
      c.dispose();
      review.itemGate!.complete();
      await settle();
    });

    // The confirm sheet acts on the item and review version it was opened
    // for.
    test('7-R1-01 a confirm for an item the review has moved away from '
        'sends nothing', () async {
      final c = await started();
      final target = (c.current!.itemUuid, c.current!.reviewVersion);
      c.editChanged(const MetadataEdit.empty().set('title', 'for a'));
      await c.next();
      expect(c.current!.itemUuid, 'b');

      await c.confirm(
        itemUuid: target.$1,
        reviewVersion: target.$2,
        writeTags: true,
      );
      await settle();
      expect(review.confirmed, isEmpty);
      c.dispose();
    });

    test('7-R1-01 a confirm for an older review version of the item sends '
        'nothing; the current version still can', () async {
      final c = await started();
      final opened = c.current!.reviewVersion;
      review.server['a'] = _item('a', version: 2);
      local({
        'a': ('validating', null),
        'b': ('review_ready', null),
        'c': ('review_ready', null),
      });
      await settle();
      local({
        'a': ('review_ready', null),
        'b': ('review_ready', null),
        'c': ('review_ready', null),
      });
      await settle();
      expect(c.current!.itemUuid, 'a');
      expect(c.current!.reviewVersion, 2);

      await c.confirm(itemUuid: 'a', reviewVersion: opened, writeTags: true);
      await settle();
      expect(review.confirmed, isEmpty);

      await c.confirm(itemUuid: 'a', reviewVersion: 2, writeTags: false);
      await settle();
      expect(review.confirmed.single.$1, 'a');
      expect(review.confirmed.single.$2, 2);
      expect(review.confirmed.single.$4, isFalse);
      c.dispose();
    });

    test('7-R1-01 a confirm after the item was imported and the review '
        'advanced never imports the next item', () async {
      final c = await started();
      review.server['a'] = _item('a', state: 'imported', result: 't-1');
      local({
        'a': ('committing', null),
        'b': ('review_ready', null),
        'c': ('review_ready', null),
      });
      await settle();
      local({
        'a': ('imported', null),
        'b': ('review_ready', null),
        'c': ('review_ready', null),
      });
      await settle();
      expect(c.current!.itemUuid, 'b');

      await c.confirm(itemUuid: 'a', reviewVersion: 1, writeTags: false);
      await settle();
      expect(review.confirmed, isEmpty);
      c.dispose();
    });

    // A move whose draft load lands after a newer move is dropped; the newer
    // move's item stays.
    test('7-R1-29 at b, Next to c held, then Previous to a: the review '
        'stays at a when c finally loads', () async {
      final c = await started(at: 'b');
      review.draftGates['c'] = Completer<void>();
      unawaited(c.next());
      await settle();
      expect(c.current!.itemUuid, 'b');

      await c.previous();
      expect(c.current!.itemUuid, 'a');

      review.draftGates['c']!.complete();
      await settle();
      expect(c.current!.itemUuid, 'a');
      expect(c.positionText, '1/3');
      c.dispose();
    });

    // Background re-reads of one item can land out of order; the newest read
    // wins.
    test('R-3 an older re-read of an item landing last does not undo a newer '
        'one', () async {
      final c = await started();
      review.holdEachRead = true;
      await c.next(); // read #1 of b
      await c.previous(); // read of a
      await c.next(); // read #2 of b
      final reads = [
        for (final (uuid, done) in review.heldReads)
          if (uuid == 'b') done,
      ];
      expect(reads, hasLength(2));
      reads[1].complete(_item('b', index: 1, version: 2));
      await settle();
      reads[0].complete(_item('b', index: 1, version: 1));
      await settle();
      expect(c.current!.itemUuid, 'b');
      expect(c.current!.reviewVersion, 2);
      for (final (uuid, done) in review.heldReads) {
        if (uuid == 'a') done.complete(_item('a'));
      }
      await settle();
      c.dispose();
    });

    // A snapshot load (Refresh) replaces the items too: it goes through the
    // same order as the per-item re-reads, so the newest read of an item wins
    // whichever kind it is.
    test('7-R2-04 a Refresh started before a newer re-read and landing '
        'after it does not undo it', () async {
      final c = await started();
      review.snapshotGate = Completer<void>();
      final refreshing = c.refresh(); // reads b at v1
      review.server['b'] = _item('b', index: 1, version: 2);
      await c.next(); // re-read of b: v2
      await settle();
      expect(c.current!.reviewVersion, 2);

      review.snapshotGate!.complete();
      await refreshing;
      await settle();
      expect(c.current!.itemUuid, 'b');
      expect(c.current!.reviewVersion, 2);
      c.dispose();
    });

    test('7-R2-04 an older re-read landing after a newer Refresh does not '
        'undo it', () async {
      final c = await started();
      review.holdEachRead = true;
      await c.next(); // re-read of b held (it will answer v1)
      review.snap = [
        ..._abc().take(1),
        _item('b', index: 1, version: 2),
        ..._abc().skip(2),
      ];
      await c.refresh(); // newer: b at v2
      await settle();
      expect(c.current!.reviewVersion, 2);

      review.heldReads.single.$2.complete(_item('b', index: 1, version: 1));
      await settle();
      expect(c.current!.itemUuid, 'b');
      expect(c.current!.reviewVersion, 2);
      c.dispose();
    });

    // Which items the review holds comes from a snapshot too: an older
    // Refresh landing after a newer one changes nothing.
    test('7-R2-04 an older Refresh landing after a newer one does not undo '
        'its list', () async {
      final c = await started();
      final first = Completer<void>();
      review.snapshotGate = first;
      final older = c.refresh(); // sees a, b, c
      review.snapshotGate = null;
      review.snap = [..._abc(), _item('d', index: 3)];
      await c.refresh(); // newer: a, b, c, d
      await settle();
      expect(c.total, 4);

      first.complete();
      await older;
      await settle();
      expect(c.total, 4);
      c.dispose();
    });

    test('#4 a second tap while moving: the latest move wins', () async {
      final c = await started();
      review.itemGate = Completer<void>();
      final first = c.next();
      await settle();
      final second = c.next();
      await settle();
      review.itemGate!.complete();
      await Future.wait([first, second]);
      expect(c.current!.itemUuid, isIn(['b', 'c']));
      expect(c.positionText, c.current!.itemUuid == 'b' ? '2/3' : '3/3');
      c.dispose();
    });

    // The sync is not the controller's (no gate here); the advance and a
    // later move still hold.
    test('#5 moving after the import advance: the review stays where the '
        'user went', () async {
      final c = await started();
      local({'a': ('committing', null)});
      await settle();
      review.server['a'] = _item('a', state: 'imported', result: 't-1');
      local({'a': ('imported', null)});
      await settle();
      // The advance must not wait for the sync.
      expect(c.current!.itemUuid, 'b');
      await c.next();
      expect(c.current!.itemUuid, 'c');
      await settle();
      expect(c.current!.itemUuid, 'c');
      c.dispose();
    });

    test('#6 a draft that cannot be saved is not an uncaught error', () async {
      review.saveError = Exception('fenced');
      final c = await started();
      c.editChanged(const MetadataEdit.empty().set('title', 'x'));
      await settle();
      expect(c.edit, const MetadataEdit.empty().set('title', 'x'));
      c.dispose();
    });

    test('#7 a draft that cannot be read still moves, with no edits', () async {
      final c = await started();
      review.draftError = Exception('reset');
      await c.next();
      expect(c.current!.itemUuid, 'b');
      expect(c.edit, const MetadataEdit.empty());
      c.dispose();
    });

    test(
      '#9 a Refresh that changes the current item stops the preview',
      () async {
        final c = await started(at: 'b');
        preview.calls.clear();
        review.snap = [_item('a', index: 0), _item('c', index: 2)];
        await c.refresh();
        expect(c.current!.itemUuid, isNot('b'));
        expect(preview.calls, contains('close'));
        c.dispose();
      },
    );
  });

  group('Try again', () {
    UploadIntentRecord lostFile({
      String code = 'upload_source_missing',
      String? sha256 = 'abc',
    }) => intentRecord(
      'a',
      batchUuid: 'b-1',
      displayName: 'a.flac',
      state: 'failed',
      lastErrorCode: code,
      localBindingId: 'bind',
      expectedSha256: sha256,
    );

    test('an import that failed is offered Try again, which imports it as '
        'it is', () async {
      review.snap = [_item('a', holdReason: 'import_failed')];
      final c = await started(local: [_intent('a', 'review_ready')]);
      expect(c.current!.tryAgain, ReviewTryAgain.importAsIs);
      await c.tryAgain();
      expect(review.calls, contains('skip a v1'));
      c.dispose();
    });

    test(
      'an edit in the form takes Try again away; undoing it brings it back',
      () async {
        review.snap = [_item('a', holdReason: 'import_failed')];
        final c = await started(local: [_intent('a', 'review_ready')]);
        c.editChanged(const MetadataEdit.empty().set('artist', 'X'));
        expect(c.current!.tryAgain, isNull);
        await c.tryAgain();
        expect(review.calls.where((x) => x.startsWith('skip')), isEmpty);
        c.editChanged(c.edit.clearTouched('artist'));
        expect(c.current!.tryAgain, ReviewTryAgain.importAsIs);
        c.dispose();
      },
    );

    test('after Refresh moves to another file, Try again waits for its saved '
        'draft', () async {
      for (final saved in [true, false]) {
        review.calls.clear();
        review.drafts.clear();
        review.snap = [
          _item('a'),
          _item('b', index: 1, holdReason: 'import_failed'),
        ];
        final c = await started(
          local: [_intent('a', 'review_ready'), _intent('b', 'review_ready')],
        );
        review.snap = [_item('b', index: 1, holdReason: 'import_failed')];
        if (saved) {
          review.drafts['b'] = const MetadataEdit.empty().set('artist', 'X');
        }
        final gate = review.draftGates['b'] = Completer<void>();
        final r = c.refresh();
        await settle();
        local({'b': ('review_ready', null)});
        await settle();
        expect(c.current!.itemUuid, 'b');
        expect(
          c.current!.tryAgain,
          isNull,
          reason: 'its saved draft is not read yet',
        );
        await c.tryAgain();
        expect(review.calls.where((x) => x.startsWith('skip')), isEmpty);
        gate.complete();
        await r;
        expect(c.current!.tryAgain, saved ? isNull : ReviewTryAgain.importAsIs);
        c.dispose();
        review.draftGates.remove('b');
      }
    });

    test(
      'a file the server lost, with its bytes here, is sent again',
      () async {
        review.snap = [_item('a', state: 'failed')];
        final c = await started(local: [lostFile()]);
        expect(c.current!.tryAgain, ReviewTryAgain.sendAgain);
        review.calls.clear();
        await c.tryAgain();
        expect(review.calls, contains('backToReview a'));
        expect(c.notice, isNull);
        c.dispose();
      },
    );

    test(
      'nothing else is offered Try again, and calling it sends nothing',
      () async {
        for (final (item, local) in <(UploadItem, UploadIntentRecord)>[
          (_item('a', holdReason: 'needs_tags'), _intent('a', 'review_ready')),
          (_item('a'), _intent('a', 'review_ready')),
          (_item('a', state: 'failed'), lostFile(sha256: null)),
          (_item('a', state: 'failed'), lostFile(code: 'probe_timeout')),
        ]) {
          review.snap = [item];
          review.calls.clear();
          final c = await started(local: [local]);
          expect(c.current!.tryAgain, isNull);
          await c.tryAgain();
          expect(
            review.calls.where(
              (x) => x.startsWith('skip') || x.startsWith('backToReview'),
            ),
            isEmpty,
          );
          c.dispose();
        }
      },
    );

    test('a failure of Try again names its cause', () async {
      review.snap = [_item('a', state: 'failed')];
      final c = await started(local: [lostFile()]);
      review.retryError = ApiException(503, '{}');
      await c.tryAgain();
      expect(c.notice, 'The server is busy. Try again in a moment.');
      review.retryError = const UploadIntentMissing();
      await c.tryAgain();
      expect(
        c.notice,
        "This file isn't in this device's list of uploads, so nothing "
        'was sent.',
      );
      c.dispose();
    });
  });

  group('a page that does not hold its buttons or keep old words', () {
    test('back to review frees the buttons before the follow-up read '
        'answers', () async {
      review.snap = [
        reviewItem(
          'a',
          state: 'duplicate_conflict',
          version: 3,
          check: duplicateCheckJson(),
          conflicts: [libraryMatchJson('t-new')],
        ),
      ];
      final c = await started(local: [_intent('a', 'duplicate_conflict')]);
      review.itemGate = Completer<void>();
      await c.backToReview();
      expect(c.busy, isFalse);
      expect(review.calls, contains('backToReview a'));
      // The read still happens and updates the item when it lands.
      review.server['a'] = reviewItem('a', state: 'validating', version: 4);
      await waitForEmission<UploadReviewControls>(
        subscribe: changesOf(c),
        matches: (c) => c.current!.reviewVersion == 4,
        trigger: review.itemGate!.complete,
      );
      expect(c.current!.reviewVersion, 4);
      c.dispose();
    });

    test('a notice of a failed action is gone after the next attempt '
        'succeeds', () async {
      review.submitError = Exception('boom');
      final c = await started();
      await c.skip();
      expect(c.notice, 'Something went wrong. Try again.');
      review.submitError = null;
      await c.skip();
      expect(c.notice, isNull);
      c.dispose();
    });

    test(
      'an Import for a file that moved on says so and sends nothing',
      () async {
        final c = await started();
        final opened = (c.current!.itemUuid, c.current!.reviewVersion);
        await c.next();
        expect(c.current!.itemUuid, 'b');
        await c.confirm(
          itemUuid: opened.$1,
          reviewVersion: opened.$2,
          writeTags: false,
        );
        expect(review.confirmed, isEmpty);
        expect(
          c.notice,
          'This file changed while you were choosing. Check it and import '
          'again.',
        );
        c.dispose();
      },
    );

    test('an Import for the file on screen that can no longer be confirmed '
        'says so and sends nothing', () async {
      final c = await started(at: 'c');
      review.server['c'] = _item('c', state: 'imported', result: 't-3');
      await waitForEmission<UploadReviewControls>(
        subscribe: changesOf(c),
        matches: (c) => c.current!.done,
        trigger: () => local({'c': ('imported', null)}),
      );
      expect(c.current!.itemUuid, 'c');
      expect(c.current!.canConfirm, isFalse);
      expect(c.notice, isNull);

      await c.confirm(
        itemUuid: 'c',
        reviewVersion: c.current!.reviewVersion,
        writeTags: false,
      );
      expect(review.confirmed, isEmpty);
      expect(
        c.notice,
        'This file changed while you were choosing. Check it and import '
        'again.',
      );
      c.dispose();
    });

    test('a review opened at a file no longer waiting says so and shows the '
        'first', () async {
      final c = await started(at: 'gone');
      expect(c.positionText, '1/3');
      expect(c.current!.itemUuid, 'a');
      expect(c.notice, 'That file is no longer waiting for review.');
      c.dispose();
    });

    test('an item that became imported between the read and the first '
        'emission is read again', () async {
      final c = container.read(uploadReviewControllerFactoryProvider)();
      await c.start('b-1');
      review.server['a'] = _item('a', state: 'imported', result: 't-1');
      review.calls.clear();
      await waitForEmission<UploadReviewControls>(
        subscribe: changesOf(c),
        matches: (c) => c.lastImported != null,
        trigger: () => intents.add([
          _intent('a', 'imported'),
          _intent('b', 'review_ready'),
          _intent('c', 'review_ready'),
        ]),
      );
      expect(review.calls, contains('item a'));
      expect(c.current!.itemUuid, 'b');
      expect(c.lastImported!.displayName, 'a.flac');
      c.dispose();
    });
  });

  group('duplicates', () {
    final exact = duplicateCheckJson(matches: [libraryMatchJson('t-1')]);
    final fingerprint = duplicateCheckJson(
      matches: [
        libraryMatchJson('fp-low', kind: 'fingerprint', score: 0.6),
        libraryMatchJson(
          'fp-best',
          kind: 'fingerprint',
          band: 'strong',
          score: 0.9,
        ),
      ],
    );

    test('the batch summary is computed over the snapshot', () async {
      review.snap = [
        reviewItem('a', index: 0, check: exact),
        reviewItem('b', index: 1, check: duplicateCheckJson()),
        reviewItem('c', index: 2),
      ];
      final c = await started();
      expect(
        c.duplicateSummary?.line,
        '1 of 3 files may already be in your library · '
        '1 file not checked for duplicates yet',
      );
      c.dispose();
    });

    test('an exact match: Confirm is off until Import as separate track; '
        'then Confirm sends', () async {
      review.snap = [reviewItem('a', check: exact)];
      final c = await started(local: [_intent('a', 'review_ready')]);
      expect(c.current!.canConfirm, isFalse);
      await confirmShown(c, writeTags: false);
      expect(review.confirmed, isEmpty);

      c.chooseDuplicates(DuplicateGroup.library);
      expect(review.calls, contains('choose a v1 library'));
      expect(c.current!.canConfirm, isTrue);
      expect(c.current!.duplicates.needsChoice, isFalse);
      await confirmShown(c, writeTags: false);
      expect(review.confirmed.single.$1, 'a');
      c.dispose();
    });

    test('a choice is not taken while the item is not reviewable', () async {
      review.snap = [reviewItem('a', check: exact)];
      final c = await started(local: [_intent('a', 'review_submitted')]);
      c.chooseDuplicates(DuplicateGroup.library);
      expect(review.calls.where((x) => x.startsWith('choose')), isEmpty);
      c.dispose();
    });

    test('Use existing resolves to the exact match', () async {
      review.snap = [reviewItem('a', version: 2, check: exact)];
      final c = await started(local: [_intent('a', 'review_ready')]);
      await c.useExisting();
      expect(review.calls, contains('resolve a v2 t-1'));
      c.dispose();
    });

    test("Don't import resolves to the best fingerprint match", () async {
      review.snap = [reviewItem('a', check: fingerprint)];
      final c = await started(local: [_intent('a', 'review_ready')]);
      expect(c.current!.canConfirm, isTrue);
      await c.dontImport();
      expect(review.calls, contains('resolve a v1 fp-best'));
      c.dispose();
    });

    test('nothing to resolve to, or offline: nothing is sent', () async {
      review.snap = [reviewItem('a', check: duplicateCheckJson())];
      final c = await started(local: [_intent('a', 'review_ready')]);
      await c.useExisting();
      await c.dontImport();
      review.snap = [reviewItem('a', check: exact)];
      await c.refresh();
      container.read(overview.notifier).state = fakeUploadsOverview(
        const [],
        availability: UploadsAvailability.offline,
      );
      await settle();
      await c.useExisting();
      expect(review.calls.where((x) => x.startsWith('resolve')), isEmpty);
      c.dispose();
    });

    test('one resolve at a time', () async {
      review.snap = [reviewItem('a', check: exact)];
      final c = await started(local: [_intent('a', 'review_ready')]);
      review.submitGate = Completer<void>();
      final first = c.useExisting();
      await settle();
      expect(c.busy, isTrue);
      await c.useExisting();
      review.submitGate!.complete();
      await first;
      expect(review.calls.where((x) => x.startsWith('resolve')), hasLength(1));
      expect(c.busy, isFalse);
      c.dispose();
    });

    test('a failed resolve keeps the item, with plain words', () async {
      review.snap = [reviewItem('a', check: exact)];
      final c = await started(local: [_intent('a', 'review_ready')]);
      review.submitError = Exception('down');
      await c.useExisting();
      expect(c.notice, 'Something went wrong. Try again.');
      expect(c.current!.itemUuid, 'a');
      c.dispose();
    });

    test('a resolved item (duplicate) advances like an import', () async {
      review.snap = [
        reviewItem('a', index: 0, check: exact),
        reviewItem('b', index: 1),
      ];
      final c = await started(
        local: [_intent('a', 'review_ready'), _intent('b', 'review_ready')],
      );
      local({'a': ('review_submitted', null), 'b': ('review_ready', null)});
      await settle();
      review.server['a'] = reviewItem('a', state: 'duplicate', check: exact);
      local({'a': ('duplicate', null), 'b': ('review_ready', null)});
      await settle();
      expect(c.current!.itemUuid, 'b');
      c.dispose();
    });

    group('duplicate_conflict', () {
      UploadItem conflicted() => reviewItem(
        'a',
        state: 'duplicate_conflict',
        version: 3,
        check: duplicateCheckJson(),
        conflicts: [libraryMatchJson('t-new')],
      );

      test(
        'Use existing resolves to the new match at the item version',
        () async {
          review.snap = [conflicted()];
          final c = await started(local: [_intent('a', 'duplicate_conflict')]);
          expect(c.current!.conflict, isNotNull);
          await c.useExisting();
          expect(review.calls, contains('resolve a v3 t-new'));
          c.dispose();
        },
      );

      test('Back to review retries and reads the item again', () async {
        review.snap = [conflicted()];
        final c = await started(local: [_intent('a', 'duplicate_conflict')]);
        review.calls.clear();
        review.server['a'] = reviewItem('a', state: 'validating', version: 4);
        await waitForEmission<UploadReviewControls>(
          subscribe: changesOf(c),
          matches: (c) => c.current!.reviewVersion == 4,
          trigger: c.backToReview,
        );
        expect(review.calls, ['backToReview a', 'item a']);
        expect(c.current!.reviewVersion, 4);
        expect(c.notice, isNull);
        c.dispose();
      });

      test('Back to review for an item this device has no record of: the '
          'list reloads and the reason is shown, no Try again', () async {
        review.snap = [conflicted()];
        final c = await started(local: [_intent('a', 'duplicate_conflict')]);
        final snapshots = review.calls
            .where((x) => x.startsWith('snapshot'))
            .length;
        review.retryError = const UploadIntentMissing();
        await c.backToReview();
        await settle();
        expect(
          c.notice,
          "This file isn't in this device's list of uploads, so nothing "
          'was sent.',
        );
        expect(
          review.calls.where((x) => x.startsWith('snapshot')).length,
          snapshots + 1,
        );
        expect(c.busy, isFalse);
        c.dispose();
      });

      test(
        'Back to review refused or failed: plain words, item kept',
        () async {
          review.snap = [conflicted()];
          final c = await started(local: [_intent('a', 'duplicate_conflict')]);
          review.retryOutcome = RetryOutcome.notRetryable;
          await c.backToReview();
          expect(c.notice, "This file can't be retried.");
          review.retryOutcome = RetryOutcome.changed;
          await c.backToReview();
          expect(
            c.notice,
            'This file changed on the server. Check its status and try '
            'again.',
          );
          review.retryError = Exception('down');
          await c.backToReview();
          expect(c.notice, 'Something went wrong. Try again.');
          expect(c.current!.itemUuid, 'a');
          c.dispose();
        },
      );

      test('offline: Back to review sends nothing', () async {
        review.snap = [conflicted()];
        final c = await started(local: [_intent('a', 'duplicate_conflict')]);
        container.read(overview.notifier).state = fakeUploadsOverview(
          const [],
          availability: UploadsAvailability.offline,
        );
        await settle();
        await c.backToReview();
        expect(
          review.calls.where((x) => x.startsWith('backToReview')),
          isEmpty,
        );
        c.dispose();
      });
    });
  });

  // The review reads the intents of the batch it shows, and a write to any
  // other intent reads none.
  group('reads only its own batch (real Drift)', () {
    test('with 600 intents of other batches, only the three of the review '
        'are read, and a write elsewhere reads none', () async {
      // Marks the reads of the probe below, which are not the review's.
      const probeTag = '/* foreign row probe */';
      final counter = RowCounter(
        where: (sql) =>
            sql.contains('upload_intents') && !sql.contains(probeTag),
      );
      final db = testDatabase(interceptor: counter, closeAtEnd: false);
      // The scope first: its live reads end before the database closes.
      addTearDown(() async {
        container.dispose();
        await db.close();
      });
      final token = await seedTestBinding(db, reconciled: true);
      Future<void> insert(String uuid, String batch, int index) => db
          .into(db.uploadIntents)
          .insert(
            UploadIntentsCompanion.insert(
              itemUuid: uuid,
              batchUuid: batch,
              selectionIndex: index,
              displayName: '$uuid.flac',
              lastState: 'review_ready',
              localBindingId: token,
              createdAt: 1,
              updatedAt: 1,
            ),
          );
      await db.batch((b) {
        for (var n = 0; n < 600; n++) {
          b.insert(
            db.uploadIntents,
            UploadIntentsCompanion.insert(
              itemUuid: 'x-$n',
              batchUuid: 'other-${n % 500}',
              selectionIndex: n,
              displayName: 'x$n.flac',
              lastState: 'allocated',
              localBindingId: token,
              createdAt: 1,
              updatedAt: 1,
            ),
          );
        }
      });
      await insert('a', 'b-1', 0);
      await insert('b', 'b-1', 1);
      await insert('c', 'b-1', 2);
      // c is ready in the database and not in the snapshot: the review's
      // first rows announce it.
      review.snap = [_item('a', index: 0), _item('b', index: 1)];
      container.dispose();
      container = ProviderContainer(
        overrides: [
          databaseProvider.overrideWithValue(db),
          uploadReviewProvider.overrideWithValue(review),
          appInfoProvider.overrideWith((ref) async => defaultAppInfo()),
          previewControlsProvider.overrideWithValue(preview),
          uploadsOverviewProvider.overrideWith((ref) => ref.watch(overview)),
        ],
      );
      counter
        ..rows = 0
        ..counting = true;
      final c = container.read(uploadReviewControllerFactoryProvider)();
      // The controller, armed before the start; the wait ends at the
      // review's first rows, which announce c.
      await waitForEmission<bool>(
        subscribe: (onValue) {
          void listener() => onValue(c.moreItemsReady);
          c.addListener(listener);
          return () => c.removeListener(listener);
        },
        matches: (ready) => ready,
        trigger: () => c.start('b-1'),
      );
      expect(c.load, ReviewLoad.ready);
      expect(counter.rows, 3);

      // A live read of the foreign row: it is read again after the write
      // like the batch's, and its new state marks that the write was seen.
      String? foreignState;
      final foreignListeners = <void Function(String)>{};
      final probe = db
          .customSelect(
            'SELECT last_state FROM upload_intents $probeTag '
            "WHERE item_uuid = 'x-1'",
            readsFrom: {db.uploadIntents},
          )
          .watch()
          .listen((rows) {
            final state = rows.single.read<String>('last_state');
            foreignState = state;
            for (final l in [...foreignListeners]) {
              l(state);
            }
          });
      // Before the database closes.
      addTearDown(probe.cancel);
      void Function() foreignOf(void Function(String state) onValue) {
        foreignListeners.add(onValue);
        if (foreignState case final state?) onValue(state);
        return () => foreignListeners.remove(onValue);
      }

      await waitForEmission<String>(
        subscribe: foreignOf,
        matches: (state) => state == 'allocated',
      );
      counter.rows = 0;
      await waitForEmission<String>(
        subscribe: foreignOf,
        matches: (state) => state == 'imported',
        trigger: () => db.customUpdate(
          "UPDATE upload_intents SET last_state = 'imported' "
          "WHERE item_uuid = 'x-1'",
          updates: {db.uploadIntents},
        ),
      );
      await container.pump();
      counter.counting = false;
      expect(counter.rows, lessThanOrEqualTo(3));
      c.dispose();
    });
  });

  group('one review across an upload\'s batches', () {
    void twoBatches() {
      review.snapByBatch
        ..['b-1'] = [_item('a', index: 0), _item('b', index: 1)]
        ..['b-2'] = [
          _item('c', index: 0, batch: 'b-2'),
          _item('d', index: 1, batch: 'b-2'),
          _item('e', index: 2, batch: 'b-2'),
        ];
    }

    test('two batches are read in order and counted as one', () async {
      twoBatches();
      final c = container.read(uploadReviewControllerFactoryProvider)();
      await c.start('b-1', moreBatches: ['b-2']);
      await settle();
      final reads = review.calls.where((x) => x.startsWith('snapshot'));
      expect(reads, ['snapshot b-1', 'snapshot b-2']);
      expect(c.total, 5);
      expect(c.positionText, '1/5');
      expect(c.current!.itemUuid, 'a');
      c.dispose();
    });

    test(
      'an import at the last file of a batch goes on to the next batch',
      () async {
        twoBatches();
        final c = container.read(uploadReviewControllerFactoryProvider)();
        await c.start('b-1', startAt: 'b', moreBatches: ['b-2']);
        await settle();
        expect(c.positionText, '2/5');
        local({'a': ('review_ready', null), 'b': ('review_ready', null)});
        await settle();
        review.server['b'] = _item('b', state: 'imported');
        local({'a': ('review_ready', null), 'b': ('imported', null)});
        await settle();
        expect(c.current!.itemUuid, 'c');
        expect(c.positionText, '3/5');
        c.dispose();
      },
    );

    test('nothing to review only when no batch has a file', () async {
      review.snapByBatch
        ..['b-1'] = []
        ..['b-2'] = [_item('c', batch: 'b-2')];
      final c = container.read(uploadReviewControllerFactoryProvider)();
      await c.start('b-1', moreBatches: ['b-2']);
      await settle();
      expect(c.current!.itemUuid, 'c');
      expect(c.positionText, '1/1');

      review.snapByBatch['b-2'] = [];
      await c.start('b-1', moreBatches: ['b-2']);
      await settle();
      expect(c.current, isNull);
      expect(c.positionText, '');
      c.dispose();
    });

    test('a newly ready file of a later batch is announced, and Refresh '
        'reads every batch', () async {
      twoBatches();
      final c = container.read(uploadReviewControllerFactoryProvider)();
      await c.start('b-1', moreBatches: ['b-2']);
      await settle();
      expect(c.moreItemsReady, isFalse);
      intents.add([_intent('f', 'review_ready', batch: 'b-2')]);
      await settle();
      expect(c.moreItemsReady, isTrue);

      review.calls.clear();
      await c.refresh();
      await settle();
      final reads = review.calls.where((x) => x.startsWith('snapshot'));
      expect(reads, ['snapshot b-1', 'snapshot b-2']);
      expect(review.lastKeep, {'a', 'b', 'c', 'd', 'e'});
      c.dispose();
    });

    test(
      'a duplicate in the other batch of the review reads as this upload',
      () async {
        review.snapByBatch
          ..['b-1'] = [
            reviewItem(
              'a',
              check: duplicateCheckJson(
                matches: [
                  stagedMatchJson('c', filename: 'c.flac', batchUuid: 'b-2'),
                ],
              ),
            ),
          ]
          ..['b-2'] = [reviewItem('c', batchUuid: 'b-2')];
        final c = container.read(uploadReviewControllerFactoryProvider)();
        await c.start('b-1', moreBatches: ['b-2']);
        await settle();
        expect(c.duplicateSummary!.line, contains('within this upload'));
        expect(c.duplicateSummary!.line, isNot(contains('another upload')));
        expect(
          c.current!.duplicates.banners.single.rows.single.details,
          'in this upload',
        );
        c.dispose();
      },
    );

    test('one watch serves every batch of the review', () async {
      twoBatches();
      final c = container.read(uploadReviewControllerFactoryProvider)();
      await c.start('b-1', moreBatches: ['b-2']);
      await settle();
      expect(watched, [
        ['b-1', 'b-2'],
      ]);
      c.dispose();
    });

    test('closing the review releases its watch', () async {
      twoBatches();
      final c = container.read(uploadReviewControllerFactoryProvider)();
      await c.start('b-1', moreBatches: ['b-2']);
      await settle();
      expect(intents.hasListener, isTrue);
      c.dispose();
      await settle();
      expect(intents.hasListener, isFalse);
    });

    test('an action on a file of the second batch follows that batch\'s '
        'intent', () async {
      twoBatches();
      review.server['c'] = _item('c', batch: 'b-2');
      final c = container.read(uploadReviewControllerFactoryProvider)();
      await c.start('b-1', moreBatches: ['b-2']);
      await settle();
      await c.next();
      await c.next();
      expect(c.current!.itemUuid, 'c');

      intents.add([
        _intent('a', 'review_ready'),
        _intent('b', 'review_ready'),
        _intent('c', 'review_submitted', batch: 'b-2'),
      ]);
      await settle();
      expect(c.current!.canConfirm, isFalse);
      await c.confirm(itemUuid: 'c', reviewVersion: 1, writeTags: false);
      await settle();
      expect(review.calls, isNot(contains('confirm c v1')));

      intents.add([
        _intent('a', 'review_ready'),
        _intent('b', 'review_ready'),
        _intent('c', 'review_ready', batch: 'b-2'),
      ]);
      await settle();
      expect(c.current!.canConfirm, isTrue);
      await c.confirm(itemUuid: 'c', reviewVersion: 1, writeTags: false);
      await settle();
      expect(review.calls, contains('confirm c v1'));
      c.dispose();
    });

    /// The overview's line for the upload 'r1', listing [batches] to review.
    Future<void> runReviews(List<String> batches) async {
      container.read(overview.notifier).state = fakeUploadsOverview(
        const [],
        runs: [
          UploadRunSummary(_run('r1'), const {}, reviewBatchUuids: batches),
        ],
      );
      await settle();
    }

    void laterBatch() => review.snapByBatch['b-3'] = [
      _item('f', batch: 'b-3'),
      _item('g', index: 1, batch: 'b-3'),
    ];

    test('a batch of the same upload that gets files to review later is '
        'announced, and Refresh reads it', () async {
      twoBatches();
      laterBatch();
      await runReviews(['b-1', 'b-2']);
      final c = container.read(uploadReviewControllerFactoryProvider)();
      await c.start('b-1', moreBatches: ['b-2'], runId: 'r1');
      await settle();
      expect(c.total, 5);
      expect(c.moreItemsReady, isFalse);

      await runReviews(['b-1', 'b-2', 'b-3']);
      expect(c.moreItemsReady, isTrue);

      await c.refresh();
      await settle();
      final reads = review.calls.where((x) => x.startsWith('snapshot'));
      expect(reads.skip(reads.length - 3), [
        'snapshot b-1',
        'snapshot b-2',
        'snapshot b-3',
      ]);
      expect(c.total, 7);
      expect(c.positionText, '1/7');
      expect(c.current!.itemUuid, 'a');
      expect(c.moreItemsReady, isFalse);
      expect(watched.last, ['b-1', 'b-2', 'b-3']);
      expect(watched, hasLength(2));
      c.dispose();
    });

    test('a file of a batch added by Refresh whose state changed before the '
        'first intent rows is read again', () async {
      twoBatches();
      laterBatch();
      await runReviews(['b-1', 'b-2']);
      final c = container.read(uploadReviewControllerFactoryProvider)();
      await c.start('b-1', moreBatches: ['b-2'], runId: 'r1');
      await settle();

      await runReviews(['b-1', 'b-2', 'b-3']);
      await c.refresh();
      await settle();
      expect(c.total, 7);
      review.calls.clear();

      review.server['f'] = _item('f', state: 'imported', batch: 'b-3');
      intents.add([
        _intent('a', 'review_ready'),
        _intent('b', 'review_ready'),
        _intent('f', 'imported', batch: 'b-3'),
      ]);
      await settle();
      expect(review.calls, contains('item f'));
      c.dispose();
    });

    test('without a run id the review keeps its batches', () async {
      twoBatches();
      laterBatch();
      await runReviews(['b-1', 'b-2']);
      final c = container.read(uploadReviewControllerFactoryProvider)();
      await c.start('b-1', moreBatches: ['b-2']);
      await settle();

      await runReviews(['b-1', 'b-2', 'b-3']);
      expect(c.moreItemsReady, isFalse);

      review.calls.clear();
      await c.refresh();
      await settle();
      final reads = review.calls.where((x) => x.startsWith('snapshot'));
      expect(reads, ['snapshot b-1', 'snapshot b-2']);
      expect(c.total, 5);
      c.dispose();
    });

    test('a failed Refresh keeps the later batch announced', () async {
      twoBatches();
      laterBatch();
      review.snapshotErrorFor['b-3'] = Exception('down');
      await runReviews(['b-1', 'b-2']);
      final c = container.read(uploadReviewControllerFactoryProvider)();
      await c.start('b-1', moreBatches: ['b-2'], runId: 'r1');
      await settle();

      await runReviews(['b-1', 'b-2', 'b-3']);
      await c.refresh();
      await settle();
      expect(c.notice, isNotNull);
      expect(c.total, 5);
      expect(c.moreItemsReady, isTrue);
      expect(watched, hasLength(1));
      c.dispose();
    });

    test('a failed read of any batch fails the load', () async {
      twoBatches();
      review.snapshotErrorFor['b-2'] = Exception('down');
      final c = container.read(uploadReviewControllerFactoryProvider)();
      await c.start('b-1', moreBatches: ['b-2']);
      await settle();
      expect(c.load, ReviewLoad.failed);
      c.dispose();
    });

    test('the counter writes separators from 1,000', () async {
      review.snap = [for (var i = 0; i < 1200; i++) _item('i$i', index: i)];
      final c = container.read(uploadReviewControllerFactoryProvider)();
      await c.start('b-1', startAt: 'i1000');
      await settle();
      expect(c.positionText, '1,001/1,200');
      c.dispose();
    });
  });
}

List<UploadItem> _abc() => [
  _item('a', index: 0),
  _item('b', index: 1),
  _item('c', index: 2),
];
