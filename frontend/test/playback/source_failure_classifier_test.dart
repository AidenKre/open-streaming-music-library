import 'dart:async';

import 'package:flutter_test/flutter_test.dart';

import 'package:frontend/api/api_client.dart';
import 'package:frontend/api/tracks_api.dart';
import 'package:frontend/models/dto/client_track_dto.dart';

import 'package:frontend/playback/playback_issue_bus.dart';
import 'package:frontend/playback/source_failure_classifier.dart';
import '../helpers/no_server_api.dart';

void main() {
  _versionTests();
  final files = <String>{};
  final known = <String>{};
  final statuses = <String, int?>{};
  var offline = false;
  var probes = 0;
  late SourceFailureClassifier classifier;

  setUp(() {
    files.clear();
    known
      ..clear()
      ..add('t');
    statuses.clear();
    offline = false;
    probes = 0;
    classifier = SourceFailureClassifier(
      fileExists: (path) async => files.contains(path),
      trackKnownLocally: (uuid) async => known.contains(uuid),
      askTrack: (uuid) async {
        probes++;
        return (status: statuses[uuid], fileVersion: null, codec: null);
      },
      isOffline: () => offline,
    );
  });

  Future<SourceFailureKind> classify({String? path, bool uncertain = false}) =>
      _kind(classifier, path: path, uncertain: uncertain);

  test('a recorded file that is not on disk is missingLocalFile', () async {
    expect(await classify(path: '/gone'), SourceFailureKind.missingLocalFile);
  });

  // A file that is on disk but fails to play is a damaged download, not
  // unknown (it was never skipped as gone).
  test('a present file that fails is a damaged download, never gone', () async {
    files.add('/here');
    expect(await classify(path: '/here'), SourceFailureKind.damagedLocalFile);
    expect(probes, 0);
  });

  test('an uncertain failure of a present file stays unknown', () async {
    files.add('/here');
    expect(
      await classify(path: '/here', uncertain: true),
      SourceFailureKind.unknown,
    );
  });

  test("a track the local catalog no longer has (tombstone) is gone", () async {
    known.clear();
    expect(await classify(), SourceFailureKind.gone);
    expect(probes, 0, reason: 'the tombstone is authoritative');
  });

  test('a 404 or 410 from the bounded track check is gone', () async {
    statuses['t'] = 404;
    expect(await classify(), SourceFailureKind.gone);
    statuses['t'] = 410;
    expect(await classify(), SourceFailureKind.gone);
  });

  test('no answer, a server error or offline is transient', () async {
    statuses['t'] = null;
    expect(await classify(), SourceFailureKind.transient);
    statuses['t'] = 503;
    expect(await classify(), SourceFailureKind.transient);
    offline = true;
    final before = probes;
    expect(await classify(), SourceFailureKind.transient);
    expect(probes, before, reason: 'no network check while offline');
  });

  test(
    'a track the server still has, or an uncertain failure, is unknown',
    () async {
      statuses['t'] = 200;
      expect(await classify(), SourceFailureKind.unknown);
      known.clear();
      expect(
        await classify(uncertain: true),
        SourceFailureKind.unknown,
        reason: 'identity was not settled: nothing is confirmed',
      );
    },
  );

  // A 401 keeps the failure non-skipping; the session is already signed out.
  test('a 401 from the bounded track check is unknown: never gone or '
      'skipped', () async {
    statuses['t'] = 401;
    expect(await classify(), SourceFailureKind.unknown);
  });

  group('the bounded track check (production mapping)', () {
    test('an answer maps to 200, an HTTP rejection to its status', () async {
      expect(await _status(_Api(() async => _dto())), 200);
      expect(
        await _status(_Api(() async => throw ApiException(404, 'gone'))),
        404,
      );
      expect(
        await _status(_Api(() async => throw ApiException(410, 'gone'))),
        410,
      );
    });

    test('no answer (network failure, timeout) is null, never gone', () async {
      expect(
        await _status(
          _Api(() async => throw NetworkException('down', attemptsMade: 1)),
        ),
        isNull,
      );
      expect(
        await _status(
          _Api(() => Completer<ClientTrackDto>().future),
          timeout: const Duration(milliseconds: 1),
        ),
        isNull,
      );
    });
  });
}

Future<SourceFailureKind> _kind(
  SourceFailureClassifier classifier, {
  required String? path,
  required bool uncertain,
}) async {
  final verdict = await classifier.classify(
    trackUuid: 't',
    filePath: path,
    streamedVersion: null,
    uncertain: uncertain,
  );
  return verdict.kind;
}

Future<int?> _status(
  TracksApi api, {
  Duration timeout = const Duration(seconds: 5),
}) async => (await askTrackVia(api, 't', timeout: timeout)).status;

/// What a failed stream of the file [streamed] means when the server answers
/// with [now].
Future<SourceFailureVerdict> _verdictOn(int? streamed, {required int? now}) =>
    SourceFailureClassifier(
      fileExists: (_) async => false,
      trackKnownLocally: (_) async => true,
      askTrack: (uuid) => askTrackVia(_Api(() async => _dto(now)), uuid),
      isOffline: () => false,
    ).classify(
      trackUuid: 't',
      filePath: null,
      streamedVersion: streamed,
      uncertain: false,
    );

void _versionTests() {
  test('a stream of a file the server has replaced is told with the version '
      'and the codec of the new one', () async {
    expect(await _verdictOn(3, now: 5), (
      kind: SourceFailureKind.replacedOnServer,
      newVersion: 5,
      newCodec: 'alac',
    ));
    // The file is the same, or nothing is known of one of the two.
    for (final (streamed, now) in [(5, 5), (5, 4), (null, 5), (5, null)]) {
      expect(await _verdictOn(streamed, now: now), (
        kind: SourceFailureKind.unknown,
        newVersion: null,
        newCodec: null,
      ), reason: '$streamed, $now');
    }
  });
}

ClientTrackDto _dto([int? fileVersion]) => ClientTrackDto.fromJson({
  'uuid_id': 't',
  'file_version': fileVersion,
  'created_at': 1,
  'last_updated': 1,
  'revision': 1,
  'metadata': {'title': 'T', 'codec': 'alac'},
});

class _Api extends TracksApi {
  _Api(this._get) : super(api: noServerApi());
  final Future<ClientTrackDto> Function() _get;
  @override
  Future<ClientTrackDto> getTrack(String uuidId) => _get();
}
