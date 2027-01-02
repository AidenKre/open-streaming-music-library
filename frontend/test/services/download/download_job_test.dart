import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/services/download/download_queue.dart';

import '../../helpers/download_job.dart';

/// A job of a track of 100 seconds, whose file on the server has 5 MB.
DownloadJob _job(String quality, {String? unsupportedCodec}) => trackJob(
  'a',
  quality: quality,
  seconds: 100,
  masterBytes: 5000000,
  unsupportedCodec: unsupportedCodec,
);

void main() {
  _qualityTests();
  _failureTests();
  _endTests();
}

void _qualityTests() {
  test('a job that fell back because of the codec was asked for as Original, '
      'and takes the room of the quality it comes in', () {
    final fellBack = _job('320', unsupportedCodec: 'ALAC');
    expect(fellBack.requestedQuality, 'original');
    expect(fellBack.expectedBytes, 4000000);

    expect(_job('320').requestedQuality, '320');
    expect(_job('original').requestedQuality, 'original');
    expect(_job('original').expectedBytes, 5000000);
  });
}

void _failureTests() {
  test('a failure can be tried again unless the server refused for good', () {
    expect(const Failed(message: 'HTTP 503').canRetry, isTrue);
    expect(
      const Failed(
        message: 'HTTP 403',
        serverSentence: 'Not for you.',
        isFinal: true,
      ).canRetry,
      isFalse,
    );
  });
}

void _endTests() {
  test('a job is either pending or finished in every state', () {
    for (final (status, isFinished) in const [
      (Queued(), false),
      (Active(progress: 1), false),
      (Completed(sizeBytes: 0), true),
      (Failed(message: 'HTTP 503'), true),
    ]) {
      final job = _job('320').withStatus(status);
      expect(job.isFinished, isFinished, reason: '$status');
      expect(job.isPending, !isFinished, reason: '$status');
    }
  });
}
