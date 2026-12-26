// Cover requests that go silent, as after a change of the network that nobody
// told the connection of. The cache is the app's own over its scope token
// route; the server, the files and the index are in memory.
import 'dart:async';

import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api/authenticated_client.dart';
import 'package:frontend/api/scope_token_route.dart';
import 'package:frontend/services/cover_cache.dart';
import 'package:http/http.dart' as http;

import '../helpers/memory_cover_cache.dart';
import '../helpers/run_async_until.dart';
import '../helpers/server_binding.dart';
import '../helpers/test_credentials.dart';

/// Sends the parts of a picture as the test says, by the id of the cover; until
/// [answer] it gives no answer at all.
class _Server extends http.BaseClient {
  final requested = <int>[];
  final aborted = <int>[];
  final _answers = <int, Completer<http.StreamedResponse>>{};

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    final id = int.parse(request.url.pathSegments.last);
    requested.add(id);
    if (request case http.Abortable(:final abortTrigger?)) {
      abortTrigger.then((_) => aborted.add(id)).ignore();
    }
    return (_answers[id] = Completer()).future;
  }

  /// Answers the request for cover [id]; its picture comes through the result.
  StreamController<List<int>> answer(int id, {void Function()? onCancel}) {
    final picture = StreamController<List<int>>(onCancel: onCancel);
    _answers[id]!.complete(http.StreamedResponse(picture.stream, 200));
    return picture;
  }
}

/// The covers a page asks for, and how each load ended: with the bytes of its
/// picture or with a failure.
class _Loads {
  _Loads() {
    final route = ScopeTokenRoute()
      ..attach(
        AuthenticatedClient(
          server,
          testCredentials,
          permit: const FixedPermit(),
        ),
      );
    _cache = CoverDiskCache(
      repo: MemoryCoverIndex(),
      fileSystem: MemoryCoverFiles(),
      fileService: HttpFileService(httpClient: route.client),
    );
  }

  final server = _Server();
  late final CoverDiskCache _cache;
  final pictures = <int, List<int>>{};
  final failed = <int>[];

  Future<void> load(int id) async {
    try {
      final file = await _cache.getSingleFile('http://s/cover_art/$id');
      pictures[id] = await file.readAsBytes();
    } on Exception {
      failed.add(id);
    }
  }

  /// Waits until [count] loads have ended. The end of a stream that has a time
  /// limit needs real turns of the event loop.
  Future<void> untilEnded(WidgetTester tester, int count) => runAsyncUntil(
    tester,
    () => failed.length + pictures.length == count,
    reason: '$count loads to end',
  );
}

/// Lets the clean-up of the cache, which it does some seconds later, pass.
Future<void> _untilAtRest(WidgetTester tester) =>
    tester.pump(const Duration(seconds: 30));

/// Lets what the cache does in between, all in memory, happen.
Future<void> _forASecond(WidgetTester tester) =>
    tester.pump(const Duration(seconds: 1));

void main() {
  _silentTests();
  _slowTests();
  _lateTests();
}

void _silentTests() {
  final ten = [for (var id = 1; id <= 10; id++) id];
  for (final (silence, isAnswered) in [
    ('are never answered', false),
    ('go silent in the middle of the picture', true),
  ]) {
    testWidgets('ten requests that $silence are given up after a minute, and '
        'an eleventh cover then loads', (tester) async {
      final loads = _Loads();
      final server = loads.server;
      for (final id in [...ten, 11]) {
        unawaited(loads.load(id));
      }
      await _forASecond(tester);
      expect(server.requested, ten);
      if (isAnswered) {
        for (final id in ten) {
          server.answer(id).add([id]);
        }
        await _forASecond(tester);
      }

      await tester.pump(const Duration(seconds: 57));
      expect(loads.failed, isEmpty);
      await tester.pump(const Duration(seconds: 3));
      await loads.untilEnded(tester, 10);
      expect(loads.failed, unorderedEquals(ten));
      expect(server.aborted, unorderedEquals(ten));

      await runAsyncUntil(
        tester,
        () => server.requested.length == 11,
        reason: 'the eleventh request',
      );
      server.answer(11)
        ..add([7, 8])
        ..close().ignore();
      await loads.untilEnded(tester, 11);
      expect(loads.pictures, {
        11: [7, 8],
      });
      await _untilAtRest(tester);
    });
  }
}

void _slowTests() {
  testWidgets('a slow answer that keeps sending arrives whole, however long it '
      'takes, while a silent one is given up', (tester) async {
    final loads = _Loads();
    final server = loads.server;
    unawaited(loads.load(1));
    unawaited(loads.load(2));
    await _forASecond(tester);

    await tester.pump(const Duration(seconds: 50));
    final picture = server.answer(1);
    await _forASecond(tester);
    for (final part in [5, 3, 4]) {
      await tester.pump(const Duration(seconds: 50));
      picture.add([part]);
      await _forASecond(tester);
    }
    await loads.untilEnded(tester, 1);
    expect(loads.failed, [2]);
    picture.close().ignore();
    await loads.untilEnded(tester, 2);

    expect(loads.pictures, {
      1: [5, 3, 4],
    });
    expect(server.aborted, [2]);
    await _untilAtRest(tester);
  });
}

void _lateTests() {
  testWidgets('an answer that comes after its cover request was given up is '
      'closed', (tester) async {
    final server = _Server();
    final route = ScopeTokenRoute()
      ..attach(
        AuthenticatedClient(
          server,
          testCredentials,
          permit: const FixedPermit(),
        ),
      );
    Object? error;
    unawaited(
      route.client
          .send(http.Request('GET', Uri.parse('http://s/cover_art/1')))
          .then<void>((_) {}, onError: (Object e) => error = e),
    );
    await tester.pump(const Duration(seconds: 60));
    expect(error, isA<TimeoutException>());

    var isClosed = false;
    final picture = server.answer(1, onCancel: () => isClosed = true);
    addTearDown(() => picture.close().ignore());
    await tester.pump();

    expect(isClosed, isTrue);
  });
}
