import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/audio_preview.dart';
import 'package:frontend/playback/preview_player.dart';

import '../../helpers/preview_harness.dart' show SettablePreviewPlayer;
import 'duplicates_test_support.dart';

void main() {
  test('the page is told of a new status, not of a new position', () async {
    final h = DupHarness();
    addTearDown(h.dispose);
    late SettablePreviewPlayer model;
    await h.open(
      extra: [
        previewPlayerProvider.overrideWith(
          () => model = SettablePreviewPlayer(),
        ),
      ],
    );
    h.container.listen(previewPlayerProvider, (_, _) {});
    var told = 0;
    h.dup.addListener(() => told++);
    const source = LibraryTrackPreview('a1');

    model.show(source, PreviewStatus.playing, position: Duration.zero);
    await pumpEventQueue();
    expect(told, 1);

    model.show(
      source,
      PreviewStatus.playing,
      position: const Duration(seconds: 1),
    );
    await pumpEventQueue();
    expect(told, 1);

    model.show(source, PreviewStatus.paused);
    await pumpEventQueue();
    expect(told, 2);
  });
}
