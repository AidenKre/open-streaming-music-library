import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/services/download/download_queue.dart';
import 'package:http/http.dart' as http;

import '../../helpers/fake_clock.dart';
import '../../helpers/held_timers.dart';
import '../../helpers/library_seed.dart';
import '../../helpers/pool_downloads.dart';
import '../../helpers/test_database.dart';

/// Answers each request with a body of four bytes that the test sends itself.
class _OpenBodies extends http.BaseClient {
  _OpenBodies(this._onRequest);

  final void Function() _onRequest;
  final bodies = <String, StreamController<List<int>>>{};
  final closed = <String>[];

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final uuid = request.url.pathSegments[1];
    bodies[uuid] = StreamController<List<int>>(
      onCancel: () => closed.add(uuid),
    );
    _onRequest();
    return http.StreamedResponse(
      bodies[uuid]!.stream,
      200,
      contentLength: 4,
      headers: const {'x-audio-extension': 'm4a'},
    );
  }
}

/// A disk that is full after the first part of a file.
class _FullDisk implements StreamConsumer<List<int>> {
  _FullDisk(this.file);

  final File file;

  @override
  Future<void> addStream(Stream<List<int>> stream) async {
    var isFull = false;
    await for (final part in stream) {
      if (isFull) {
        throw FileSystemException('No space left on device', file.path);
      }
      await file.writeAsBytes(part);
      isFull = true;
    }
  }

  @override
  Future<void> close() async {}
}

late AppDatabase _db;
late Directory _files;

void main() {
  setUp(() async {
    _db = testDatabase();
    _files = await Directory.systemTemp.createTemp('interrupted_body_test_');
    await seedLibrary(_db, [
      for (final uuid in ['a', 'b', 'c', 'd', 'e'])
        placedTrack(uuid, (1, 'Artist'), (1, 'Album')),
    ]);
  });
  tearDown(() => _files.delete(recursive: true));

  _silentConnectionTests();
  _fullDiskTests();
}

void _silentConnectionTests() {
  final timers = HeldTimers(FakeClock());

  test(
    'four downloads that go silent halfway give their places free after a '
    'minute of silence and are tried again',
    timers.during(() async {
      const four = ['a', 'b', 'c', 'd'];
      final downloads = PoolDownloads(_db, _files, _OpenBodies.new)
        ..start([...four, 'e']);
      final server = downloads.server;
      await downloads.until(() => server.bodies.length == 4);
      for (final uuid in four) {
        server.bodies[uuid]!.add([1]);
      }
      await downloads.until(() => four.every((u) => downloads.isAt(u, 0.25)));
      await timers.elapse(const Duration(seconds: 40));
      for (final uuid in four) {
        server.bodies[uuid]!.add([2]);
      }
      await downloads.until(() => four.every((u) => downloads.isAt(u, 0.5)));

      await timers.elapse(const Duration(seconds: 59));
      expect(server.closed, isEmpty);
      expect(downloads.queue.state.active, hasLength(4));

      await timers.elapse(const Duration(seconds: 1));
      await downloads.until(() => downloads.queue.state.queued.length == 5);
      expect(server.closed, unorderedEquals(four));
      expect(downloads.files, isEmpty);

      server.bodies.clear();
      downloads
        ..isOffline = false
        ..pool.pump();
      await downloads.until(() => server.bodies.length == 4);
      expect(server.bodies.keys, unorderedEquals(four));
    }),
  );
}

void _fullDiskTests() {
  test('a download whose second part cannot be written fails with that reason '
      'and the next one starts', () async {
    final downloads = PoolDownloads(
      _db,
      _files,
      _OpenBodies.new,
      open: (partial) async => partial.path.contains('a.m4a')
          ? IOSink(_FullDisk(partial))
          : partial.openWrite(),
    )..start(['a', 'b', 'c', 'd', 'e']);
    final server = downloads.server;
    await downloads.until(() => server.bodies.length == 4);

    server.bodies['a']!
      ..add([1])
      ..add([2]);
    await downloads.until(() => server.bodies.containsKey('e'));

    expect(
      downloads.statusOf('a'),
      isA<Failed>().having(
        (failed) => failed.message,
        'message',
        contains('No space left on device'),
      ),
    );
    expect(server.closed, ['a']);
    expect(downloads.files, isNot(contains(startsWith('a.'))));
    expect(downloads.isOffline, isFalse);
  });
}
