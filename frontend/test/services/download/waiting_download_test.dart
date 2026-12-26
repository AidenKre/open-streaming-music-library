import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/services/download/download_queue.dart';
import 'package:frontend/services/quality_presets.dart';
import 'package:http/http.dart' as http;

import '../../helpers/fake_clock.dart';
import '../../helpers/held_timers.dart';
import '../../helpers/library_seed.dart';
import '../../helpers/pool_downloads.dart';
import '../../helpers/query_probes.dart';
import '../../helpers/test_database.dart';

typedef _Request = ({
  String uuid,
  http.BaseRequest request,
  Completer<http.StreamedResponse> answer,
});

/// Says nothing until the test answers. An aborted request ends with the
/// abort, unless [honoursAbort] is false.
class _SilentServer extends http.BaseClient {
  _SilentServer(this._onRequest, {this.honoursAbort = true});

  final void Function() _onRequest;
  final bool honoursAbort;
  final asked = <_Request>[];
  final aborted = <String>[];

  List<String> get uuids => [for (final one in asked) one.uuid];

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    final uuid = request.url.pathSegments[1];
    final answer = Completer<http.StreamedResponse>();
    if (honoursAbort && request is http.Abortable) {
      unawaited(
        request.abortTrigger?.then((_) {
          aborted.add(uuid);
          if (answer.isCompleted) return;
          answer.completeError(http.RequestAbortedException(request.url));
        }),
      );
    }
    asked.add((uuid: uuid, request: request, answer: answer));
    _onRequest();
    return answer.future;
  }

  void answerWithTrack(int index, {Stream<List<int>>? body}) =>
      asked[index].answer.complete(
        http.StreamedResponse(
          body ?? Stream.value([1, 2, 3, 4]),
          200,
          contentLength: 4,
          headers: const {'x-audio-extension': 'm4a'},
        ),
      );
}

/// A cancel that waits for the server never ends here.
const _soon = Timeout(Duration(seconds: 10));

late AppDatabase _db;
late Directory _files;
late GatedSelects _trackReads;

PoolDownloads<_SilentServer> _downloads({bool honoursAbort = true}) =>
    PoolDownloads(
      _db,
      _files,
      (onRequest) => _SilentServer(onRequest, honoursAbort: honoursAbort),
    );

void main() {
  setUp(() async {
    _trackReads = GatedSelects(
      where: (sql) => sql.contains('t.revision AS revision'),
    );
    _db = testDatabase(interceptor: _trackReads);
    _files = await Directory.systemTemp.createTemp('waiting_download_test_');
    await seedLibrary(_db, [
      for (final uuid in ['a', 'b', 'c', 'd', 'e'])
        placedTrack(uuid, (1, 'Artist'), (1, 'Album')),
    ]);
  });
  tearDown(() => _files.delete(recursive: true));

  _longWaitTests();
  _cancelTests();
}

void _longWaitTests() {
  final timers = HeldTimers(FakeClock(), shortest: const Duration(seconds: 10));

  test(
    'a track prepared for 40 seconds is waited for, and the file is stored',
    timers.during(() async {
      final downloads = _downloads()..start(['a']);
      final server = downloads.server;
      await downloads.until(() => server.asked.length == 1);

      await timers.elapse(const Duration(seconds: 40));
      expect(server.uuids, ['a']);
      server.answerWithTrack(0);
      await downloads.until(() => downloads.statusOf('a') is Completed);

      expect(downloads.files, ['a.m4a']);
      expect(File('${_files.path}/tracks/a.m4a').lengthSync(), 4);
      expect(downloads.isOffline, isFalse);
    }),
  );

  test(
    'only a converted quality is waited for that long: the original is given '
    'up after three times ten seconds',
    timers.during(() async {
      final downloads = _downloads()
        ..start(['a'])
        ..start(['b'], quality: originalQuality);
      final server = downloads.server;
      await downloads.until(() => server.asked.length == 2);

      for (final count in [3, 4]) {
        await timers.elapse(const Duration(seconds: 10));
        await downloads.until(() => server.asked.length >= count);
      }
      await timers.elapse(const Duration(seconds: 10));
      await downloads.until(() => downloads.isOffline);

      expect(server.uuids, ['a', 'b', 'b', 'b']);
      expect(downloads.statusOf('a'), isA<Active>());
    }),
  );

  test(
    'an answer of 503 is asked again, and the second answer may take as long',
    timers.during(() async {
      final downloads = _downloads()..start(['a']);
      final server = downloads.server;
      await downloads.until(() => server.asked.length == 1);

      server.asked[0].answer.complete(
        http.StreamedResponse(const Stream.empty(), 503),
      );
      await downloads.until(() => server.asked.length == 2);
      await timers.elapse(const Duration(seconds: 40));
      server.answerWithTrack(1);
      await downloads.until(() => downloads.statusOf('a') is Completed);

      expect(server.uuids, ['a', 'a']);
      expect(downloads.isOffline, isFalse);
    }),
  );
}

void _cancelTests() {
  test('a download cancelled while its track is prepared ends its request at '
      'once, and the next one starts', () async {
    final downloads = _downloads()..start(['a', 'b', 'c', 'd', 'e']);
    final server = downloads.server;
    await downloads.until(() => server.asked.length == 4);

    await downloads.pool.cancelActive('a');
    await downloads.until(() => server.asked.length == 5);

    expect(server.aborted, ['a']);
    expect(downloads.statusOf('a'), isNull);
    expect(server.uuids.last, 'e');
    expect(downloads.queue.state.active, hasLength(4));
    expect(downloads.isOffline, isFalse);
  }, timeout: _soon);

  test('a cancel does not wait for a transport that cannot abort, and the '
      'late answer is closed', () async {
    final downloads = _downloads(honoursAbort: false)..start(['a']);
    final server = downloads.server;
    await downloads.until(() => server.asked.length == 1);

    await downloads.pool.cancelActive('a');
    final closed = Completer<void>();
    server.answerWithTrack(
      0,
      body: StreamController<List<int>>(onCancel: closed.complete).stream,
    );
    await closed.future;

    expect(downloads.files, isEmpty);
  }, timeout: _soon);

  test(
    'an answer that arrives as the download is cancelled is closed',
    () async {
      final downloads = _downloads(honoursAbort: false)..start(['a']);
      final server = downloads.server;
      await downloads.until(() => server.asked.length == 1);
      final closed = Completer<void>();

      server.answerWithTrack(
        0,
        body: StreamController<List<int>>(onCancel: closed.complete).stream,
      );
      await downloads.pool.cancelActive('a');
      await closed.future;

      expect(downloads.statusOf('a'), isNull);
    },
    timeout: _soon,
  );

  test(
    'a download cancelled before its request is sent asks for nothing',
    () async {
      _trackReads.armAt(1);
      final downloads = _downloads()..start(['a']);
      await _trackReads.reached;

      final cancelled = downloads.pool.cancelActive('a');
      _trackReads.release();
      await cancelled;

      expect(downloads.server.asked, isEmpty);
      expect(downloads.statusOf('a'), isNull);
    },
    timeout: _soon,
  );
}
