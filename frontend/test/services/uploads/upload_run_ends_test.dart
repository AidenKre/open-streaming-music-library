// How an upload ends when the write that ends its preparation fails, and when
// the storage limit is reached after its preparation broke off.
import 'dart:async';

import 'package:drift/drift.dart'
    show QueryExecutor, QueryInterceptor, TransactionExecutor;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/feature_blocks.dart';
import 'package:frontend/services/feature_providers.dart';
import 'package:frontend/services/uploads/upload_item_rules.dart';
import 'package:frontend/services/uploads/upload_run_store.dart';
import 'package:frontend/services/uploads/upload_source.dart';

import '../../helpers/fake_uploads_api.dart';
import '../../helpers/upload_manager_harness.dart';

/// Fails the next write of [failNextState] to a run, once, and can hold the
/// answer of a commit whose rows are already stored.
class _RunWrites extends QueryInterceptor {
  String? failNextState;
  bool holdNextCommit = false;
  final committed = Completer<void>();
  final release = Completer<void>();

  @override
  Future<int> runUpdate(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) {
    if (failNextState case final state?
        when statement.contains('"upload_runs"') && args.contains(state)) {
      failNextState = null;
      throw StateError('the write failed');
    }
    return executor.runUpdate(statement, args);
  }

  @override
  Future<void> commitTransaction(TransactionExecutor inner) async {
    await inner.send();
    if (!holdNextCommit) return;
    holdNextCommit = false;
    committed.complete();
    await release.future;
  }
}

/// A file whose reading breaks in a way no preparation expects.
class _BrokenFile extends FileUploadSource {
  _BrokenFile() : super(path: '/broken', displayName: 'broken', length: 3);

  @override
  Stream<List<int>> openRead() => Stream.error(StateError('broken'));
}

Future<UploadHarness> _harness({
  QueryInterceptor? interceptor,
  int? maxFilesPerBatch,
}) async {
  final h = await UploadHarness.create(interceptor: interceptor);
  addTearDown(h.dispose);
  h.feature = AdvertisedFeature(
    UploadsFeature(
      version: 1,
      limits: UploadLimits(
        maxFilesPerBatch: maxFilesPerBatch,
        receivesPerDevice: 2,
      ),
    ),
    fromCache: false,
  );
  await h.verify();
  return h;
}

Future<List<FileUploadSource>> _files(
  UploadHarness h,
  String name,
  int count,
) async => [
  for (var i = 0; i < count; i++) await h.file('$name-$i.flac', '$name $i'),
];

Future<List<UploadRun>> _runs(UploadHarness h) => h.runs.forBinding(h.token);

void _failedEndTests() {
  test('an upload whose last write failed is ended by the next pass, which '
      'leaves alone one that is only just stored', () async {
    final writes = _RunWrites();
    final h = await _harness(interceptor: writes);
    writes.failNextState = UploadRunState.sending;
    await expectLater(
      h.manager.addFiles(await _files(h, 'first', 3)),
      throwsStateError,
    );

    final others = await _files(h, 'second', 2);
    writes.holdNextCommit = true;
    final second = h.manager.addFiles(others);
    await writes.committed.future;
    h.manager.request('next');
    await h.settlePass();
    expect(
      {for (final run in await _runs(h)) run.filesFound: run.state},
      {3: UploadRunState.sending, 2: UploadRunState.preparing},
    );

    writes.release.complete();
    await second;
    for (var sent = 1; sent <= 5; sent++) {
      (await h.api.putEntered(count: sent)).complete(state: 'imported');
    }
    await h.manager.idle(waitForPass: true);
    await h.runs
        .watchForBinding(h.token)
        .firstWhere(
          (runs) => runs.every((r) => r.state == UploadRunState.done),
        );
  });
}

void _limitTests() {
  test('a selection that broke off and is then refused at the storage limit '
      'counts all its stored files as not uploaded and keeps its '
      'state', () async {
    final h = await _harness(maxFilesPerBatch: 2);
    final answer = Completer<void>();
    h.api.onAllocate = (_) async {
      await answer.future;
      throw apiError(413, 'storage_limit_exceeded', retryable: false);
    };
    await expectLater(
      h.manager.addFiles([...await _files(h, 'a', 4), _BrokenFile()]),
      throwsStateError,
    );
    expect(await h.intents(), hasLength(4));

    answer.complete();
    await h.settlePass();

    final run = (await _runs(h)).single;
    expect((run.state, run.notSentLimit), (UploadRunState.cancelled, 4));
    expect(await h.intents(), isEmpty);
    expect(await h.submissions(), isEmpty);
    expect(h.api.allocations, hasLength(1));

    // One the person cancelled meanwhile says nothing of the limit.
    final asked = Completer<void>();
    final refusal = Completer<void>();
    h.api.onAllocate = (_) async {
      asked.complete();
      await refusal.future;
      throw apiError(413, 'storage_limit_exceeded', retryable: false);
    };
    await h.manager.addFiles(await _files(h, 'b', 3));
    await asked.future;
    final other = (await _runs(h)).singleWhere((r) => r.runId != run.runId);
    await h.manager.cancelRun(other.runId);
    refusal.complete();
    await h.settlePass();

    final ended = (await h.runs.find(h.token, other.runId))!;
    expect((ended.state, ended.notSentLimit), (UploadRunState.cancelled, null));
  });
}

void main() {
  _failedEndTests();
  _limitTests();
}
