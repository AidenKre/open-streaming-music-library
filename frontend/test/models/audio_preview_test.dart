import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/audio_preview.dart';

void main() {
  _messageTests();
  _activeTests();
  _sourceTests();
}

void _messageTests() {
  test('a preview that cannot play says why, any other says nothing', () {
    expect(
      {
        for (final status in PreviewStatus.values)
          status: PreviewState(status: status).message,
      },
      {
        PreviewStatus.idle: null,
        PreviewStatus.loading: null,
        PreviewStatus.playing: null,
        PreviewStatus.paused: null,
        PreviewStatus.completed: null,
        PreviewStatus.needsConnection: 'Preview needs a connection',
        PreviewStatus.unavailable: 'Preview unavailable',
        PreviewStatus.failed: "Preview couldn't play",
      },
    );
  });
}

void _activeTests() {
  test('a preview can be stopped while it loads or plays', () {
    expect(PreviewStatus.values.where(previewIsActive), [
      PreviewStatus.loading,
      PreviewStatus.playing,
    ]);
  });
}

void _sourceTests() {
  test('an uploaded file is never the library track of the same id', () {
    expect(
      const StagedUploadPreview('a'),
      isNot(const LibraryTrackPreview('a')),
    );
    expect(
      const StagedUploadPreview('a'),
      isNot(const StagedUploadPreview('b')),
    );
  });
}
