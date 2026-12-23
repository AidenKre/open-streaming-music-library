import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/services/download/download_queue.dart';

/// A job of a track of 100 seconds, whose file on the server has 5 MB.
DownloadJob _job(String quality, {String? unsupportedCodec}) => DownloadJob(
  uuidId: 'a',
  title: 'Song',
  artist: 'Artist',
  quality: quality,
  status: const Queued(),
  duration: 100,
  masterSizeBytes: 5000000,
  unsupportedCodec: unsupportedCodec,
);

void main() {
  _qualityTests();
  _failureTests();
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
      ).canRetry,
      isFalse,
    );
  });
}
