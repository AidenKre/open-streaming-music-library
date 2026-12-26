// Whether a failed download can be tried again, from the server's answer to
// the failed job. Only `retryable: false` ends it; a sentence does not.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api/api_client.dart';
import 'package:frontend/services/download/download_queue.dart';
import 'package:frontend/services/download/track_downloader.dart';
import 'package:frontend/services/download/worker_pool.dart';
import 'package:frontend/services/local_cover_art_store.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import '../../helpers/download_job.dart';
import '../../helpers/test_database.dart';

const _sentence = "The server's admin needs to fix this music folder.";

/// How a download ends that the server answers with 403 and [detail].
Future<Failed> _failureFor(Map<String, Object?> detail) async {
  final folder = await Directory.systemTemp.createTemp('final_refusal_');
  addTearDown(() => folder.delete(recursive: true));
  final api = testApiClient(
    'http://test',
    MockClient((_) async => http.Response(jsonEncode({'detail': detail}), 403)),
  );
  final queue = DownloadQueue()..addAll([trackJob('a')]);
  addTearDown(queue.dispose);
  final failed = Completer<Failed>();
  queue.addListener(() {
    if (queue.state.jobs.single.status case final Failed status) {
      failed.complete(status);
    }
  });
  WorkerPool(
    queue: queue,
    downloader: TrackDownloader(
      db: testDatabase(),
      coverArtStore: LocalCoverArtStore(folder, api),
      directoryProvider: () async => folder,
      apiClient: api,
    ),
    isOffline: () => false,
    onCompleted: () {},
  ).pump();
  return failed.future;
}

void main() {
  _refusalTests();
}

void _refusalTests() {
  for (final (name, detail, shown, canRetry) in [
    (
      'final, with a sentence',
      {'error': 'x', 'message': _sentence, 'retryable': false},
      _sentence,
      false,
    ),
    ('final, without one', {'error': 'x', 'retryable': false}, null, false),
    (
      'with a sentence, but not whether it is final',
      {'error': 'x', 'message': _sentence},
      null,
      true,
    ),
  ]) {
    test('a refusal that the server calls $name', () async {
      final failure = await _failureFor(detail);
      expect(failure.isFinal, !canRetry);
      expect(failure.canRetry, canRetry);
      expect(failure.serverSentence, shown);
    });
  }
}
