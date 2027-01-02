// Step 5 of the preparation as the app wires it: the server is asked through
// `ApiServerKnownFiles` over the fake API. The statuses are counted and not
// queued, a file the server does not know is queued and sent (even when a
// local intent says it was imported), and a call that could not be answered,
// a 404 too, queues none of its files while the hashing of the following files
// goes on; they are asked again.
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api/api_client.dart';
import 'package:frontend/api/authenticated_client.dart';
import 'package:frontend/models/dto/known_files_dtos.dart';
import 'package:frontend/services/uploads/upload_digest_cache.dart';
import 'package:frontend/services/uploads/upload_preparation.dart';

import '../../helpers/run_async_until.dart';
import '../../helpers/upload_manager_harness.dart';

/// Step 1 over the local intents, recording every path it is asked about.
class _RecordingShortcut implements PreparationShortcut {
  _RecordingShortcut(this._inner);
  final PreparationShortcut _inner;
  final asked = <String>[];

  @override
  Future<({String sha256, int length})?> lookup(
    String path,
    int length,
    int? mtimeMs,
  ) {
    asked.add(path);
    return _inner.lookup(path, length, mtimeMs);
  }
}

void _routeNotFoundTests() {
  test('a 404 queues no file of the call, and the same files are asked again '
      'after the retry delay', () async {
    final h = await UploadHarness.create();
    addTearDown(h.dispose);
    h.known = ApiServerKnownFiles(api: h.api);
    await h.manager.quiesce();
    h.manager = h.build();
    await h.verify();
    var fails = true;
    var calls = 0;
    final asked = Completer<void>();
    h.api.onKnownFiles = (files) async {
      calls++;
      if (!asked.isCompleted) asked.complete();
      if (fails) throw ApiException(404, 'Not Found');
      return [];
    };

    final adding = h.manager.addFiles([
      await h.file('b.flac', 'abc'),
      await h.file('a.flac', 'abcd'),
    ]);
    await asked.future;
    await h.pump();
    expect(h.api.allocations, isEmpty);
    expect(await h.intents(), isEmpty);

    fails = false;
    h.clock.advance(knownFilesRetryDelay);
    h.timers.fire();
    await adding;
    await h.pump();

    expect(calls, 2);
    expect(
      [for (final i in await h.store.forBinding(h.token)) i.displayName],
      ['b.flac', 'a.flac'],
    );
  });
}

void main() {
  _routeNotFoundTests();
  late UploadHarness h;
  late _RecordingShortcut shortcut;

  /// The three seams as the app wires them, over the harness's fake API.
  Future<void> wire() async {
    h.digestCache = UploadDigestCacheStore(
      db: h.db,
      binding: h.binding,
      clock: h.clock,
    );
    shortcut = _RecordingShortcut(
      IntentPreparationShortcut(
        intents: h.store,
        bindingToken: () async => h.token,
        digestCache: h.digestCache,
      ),
    );
    h.shortcut = shortcut;
    h.known = ApiServerKnownFiles(api: h.api);
    h.reattach = IntentReattachLookup(
      intents: h.store,
      bindingToken: () async => h.token,
    );
    await h.manager.quiesce();
    h.manager = h.build();
  }

  setUp(() async {
    h = await UploadHarness.create();
    await wire();
  });
  tearDown(() => h.dispose());

  List<String> knownCalls() => [
    for (final c in h.api.calls)
      if (c.startsWith('knownFiles')) c,
  ];

  List<String> allocatedNames() => [
    for (final body in h.api.allocations)
      for (final name in RegExp(r'"filename":"([^"]*)"').allMatches(body))
        name.group(1)!,
  ];

  Future<Map<String, Object?>> onlyRun() async =>
      (await h.db
              .customSelect(
                'SELECT already_on_server, left_out, files_prepared '
                'FROM upload_runs',
              )
              .getSingle())
          .data;

  test('a picked in_library file is not counted already_on_server, waiting and '
      'failed_before count left_out, and none is queued', () async {
    await h.verify();
    final sources = [
      await h.file('in-library.flac', 'abc'),
      await h.file('waiting.flac', 'abcd'),
      await h.file('failed.flac', 'abcde'),
      await h.file('new.flac', 'abcdef'),
    ];
    h.api.onKnownFiles = (files) async => [
      KnownFile(
        sha256: files[0].sha256,
        byteLength: files[0].byteLength,
        status: KnownFileStatus.inLibrary,
      ),
      KnownFile(
        sha256: files[1].sha256,
        byteLength: files[1].byteLength,
        status: KnownFileStatus.waiting,
      ),
      KnownFile(
        sha256: files[2].sha256,
        byteLength: files[2].byteLength,
        status: KnownFileStatus.failedBefore,
      ),
    ];

    await h.manager.addFiles(sources);
    await h.pump();

    expect(knownCalls(), ['knownFiles 4']);
    expect(allocatedNames(), ['new.flac']);
    final run = await onlyRun();
    expect(run['already_on_server'], isNull);
    expect(run['left_out'], 2);
    expect(run['files_prepared'], 4);
  });

  test('the manager remembers what its preparations hashed', () async {
    await h.verify();
    h.api.onKnownFiles = (files) async => [
      for (final f in files)
        KnownFile(
          sha256: f.sha256,
          byteLength: f.byteLength,
          status: KnownFileStatus.inLibrary,
        ),
    ];

    await h.manager.addFiles([
      await h.file('a.flac', 'abc'),
      await h.file('b.flac', 'abcd'),
      await h.file('c.flac', 'abcde'),
    ]);
    await h.pump();

    final rows = await h.db
        .customSelect('SELECT COUNT(*) AS n FROM upload_digest_cache')
        .getSingle();
    expect(rows.read<int>('n'), 3);
  });

  test('a file the server does not know is queued and sent', () async {
    await h.verify();

    await h.manager.addFiles([
      await h.file('a.flac', 'abc'),
      await h.file('b.flac', 'abcd'),
    ]);
    await h.pump();

    expect(knownCalls(), ['knownFiles 2']);
    expect(allocatedNames(), ['a.flac', 'b.flac']);
  });

  test('a deleted track\'s file is sent again: the local intent says '
      'imported, the server does not know the file', () async {
    await h.verify();
    final source = await h.file('a.flac', 'abc');
    await h.manager.addFiles([source]);
    await h.pump();
    expect(allocatedNames(), ['a.flac']);
    await h.db.customStatement(
      "UPDATE upload_intents SET last_state = 'imported'",
    );
    shortcut.asked.clear();

    await h.manager.addFiles([await h.reopen(source)]);
    await h.pump();

    expect(shortcut.asked, [source.path]);
    expect(knownCalls(), ['knownFiles 1', 'knownFiles 1']);
    expect(allocatedNames(), ['a.flac', 'a.flac']);
  });

  test('a withheld token queues no file of the call; the next files are '
      'still hashed; the same files are asked again at the next pass '
      'without the retry delay', () async {
    await h.verify();
    var fails = true;
    h.api.onKnownFiles = (files) async {
      if (fails) throw const TokenWithheldException();
      return [];
    };
    final sources = [
      await h.file('a.flac', 'abc'),
      await h.file('b.flac', 'abcd'),
      await h.file('c.flac', 'abcde'),
    ];

    final adding = h.manager.addFiles(sources);
    await turnsUntil(
      () => knownCalls().isNotEmpty && shortcut.asked.length == 3,
      reason: 'the call failed and every file was still looked at',
    );
    await h.pump();

    expect(knownCalls(), ['knownFiles 3']);
    expect(h.api.allocations, isEmpty);
    expect(await h.intents(), isEmpty);

    fails = false;
    h.timers.fire();
    await adding;
    await h.pump();

    expect(knownCalls(), ['knownFiles 3', 'knownFiles 3']);
    expect(allocatedNames(), ['a.flac', 'b.flac', 'c.flac']);
  });

  test('a server that is not verified yet queues no file of the call; the '
      'files are asked at the next pass that reaches the server, without '
      'the retry delay', () async {
    final sources = [
      await h.file('a.flac', 'abc'),
      await h.file('b.flac', 'abcd'),
      await h.file('c.flac', 'abcde'),
    ];

    final adding = h.manager.addFiles(sources);
    await turnsUntil(
      () => shortcut.asked.length == 3,
      reason: 'every file was still looked at',
    );
    await h.pump();

    expect(knownCalls(), isEmpty, reason: 'nothing was sent');
    expect(h.api.allocations, isEmpty);
    expect(await h.intents(), isEmpty);

    await h.verify();
    h.timers.fire();
    await adding;
    await h.pump();

    expect(knownCalls(), ['knownFiles 3']);
    expect(allocatedNames(), ['a.flac', 'b.flac', 'c.flac']);
  });

  test('after a server error the same files are asked again, but not before '
      'the retry delay has passed', () async {
    await h.verify();
    var fails = true;
    h.api.onKnownFiles = (files) async {
      if (fails) throw ApiException(500, 'Internal Server Error');
      return [];
    };

    final adding = h.manager.addFiles([await h.file('a.flac', 'abc')]);
    await turnsUntil(
      () => knownCalls().isNotEmpty,
      reason: 'the first call is made',
    );
    await h.pump();
    fails = false;

    h.clock.advance(knownFilesRetryDelay - const Duration(seconds: 1));
    h.timers.fire();
    await h.pump();
    expect(knownCalls(), ['knownFiles 1'], reason: 'too early');
    expect(h.api.allocations, isEmpty);

    h.clock.advance(const Duration(seconds: 1));
    h.timers.fire();
    await adding;
    await h.pump();

    expect(knownCalls(), ['knownFiles 1', 'knownFiles 1']);
    expect(allocatedNames(), ['a.flac']);
  });

  test('a known-files call that keeps failing marks its run as waiting for '
      'the server, until a call is answered', () async {
    await h.verify();
    var fails = true;
    h.api.onKnownFiles = (files) async {
      if (fails) throw ApiException(500, 'Internal Server Error');
      return [];
    };

    final adding = h.manager.addFiles([await h.file('a.flac', 'abc')]);
    await turnsUntil(
      () => knownCalls().isNotEmpty,
      reason: 'the first call is made',
    );
    await h.pump();

    final runId = (await h.runs.forBinding(h.token)).single.runId;
    expect(h.manager.preparationsWaitingForServer.value, {runId});

    fails = false;
    h.clock.advance(knownFilesRetryDelay);
    h.timers.fire();
    await adding;
    await h.pump();

    expect(h.manager.preparationsWaitingForServer.value, isEmpty);
  });

  test('the mark is gone as soon as a call is answered, while the rest of the '
      'files are still being asked about', () async {
    await h.verify();
    var fails = true;
    final lastCall = Completer<List<KnownFile>>();
    Set<String>? markWhileLastCall;
    h.api.onKnownFiles = (files) async {
      if (fails) throw ApiException(500, 'Internal Server Error');
      if (files.length == 1) {
        markWhileLastCall = h.manager.preparationsWaitingForServer.value;
        return lastCall.future;
      }
      return [];
    };

    // One more file than a call holds: the second call carries the last.
    final adding = h.manager.addFiles([
      for (var i = 0; i <= knownFilesBatchSize; i++)
        await h.file('f$i.flac', 'content $i'),
    ]);
    await turnsUntil(
      () => knownCalls().isNotEmpty,
      reason: 'the first call is made',
    );
    await h.pump();
    expect(h.manager.preparationsWaitingForServer.value, hasLength(1));

    fails = false;
    h.clock.advance(knownFilesRetryDelay);
    h.timers.fire();
    await turnsUntil(
      () => markWhileLastCall != null,
      reason: 'the last file is asked about',
    );
    expect(markWhileLastCall, isEmpty);

    lastCall.complete([]);
    await adding;
    await h.pump();
  });
}
