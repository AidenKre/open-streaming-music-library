// Listening to one copy of the pair on screen.
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/sync_line.dart';
import 'package:frontend/models/audio_preview.dart';

import '../../helpers/run_async_until.dart';
import 'duplicates_harness.dart';

void main() {
  _playTests();
  _closeTests();
}

void _playTests() {
  test('one press plays the copy, the next pauses it and the next goes on; the '
      'other copy takes its place', () async {
    final h = await DuplicatesHarness.opened();
    for (final id in ['m2', 'm2', 'm2', 'm1', 'f1']) {
      h.copyCommands.pressPreview(id);
      await h.container.pump();
    }
    // f1 is a copy of another pair.
    expect(h.player.asked, [
      'play track m2',
      'pause',
      'resume',
      'play track m1',
    ]);
  });

  test('its place and why it cannot play are told of that copy alone, and only '
      'there can one seek', () async {
    final h = await DuplicatesHarness.opened();
    h.player.show(
      const LibraryTrackPreview('m2'),
      PreviewStatus.playing,
      position: const Duration(seconds: 7),
    );
    await h.container.pump();
    expect(h.copies.copies.keys, ['m1', 'm2']);
    expect(h.copies.copies['m2']!.preview.position, const Duration(seconds: 7));
    expect(h.copies.copies['m1']!.preview, const PreviewState());
    h.copyCommands
      ..seekPreview('m1', const Duration(seconds: 20))
      ..seekPreview('m2', const Duration(seconds: 40));
    expect(h.player.asked, ['seek 40']);

    h.player.show(const LibraryTrackPreview('m1'), PreviewStatus.failed);
    await h.container.pump();
    expect(h.copies.copies['m1']!.preview.message, "Preview couldn't play");
    expect(h.copies.copies['m2']!.preview.message, isNull);
  });

  test('offline a copy that plays can be paused and none can be '
      'started', () async {
    final h = await DuplicatesHarness.opened();
    h.copyCommands.pressPreview('m1');
    h.goOffline();
    await h.container.pump();
    bool canPreview(String id) => h.copies.copies[id]!.canPreview;
    expect((canPreview('m1'), canPreview('m2')), (true, false));
    h.copyCommands
      ..pressPreview('m2')
      ..pressPreview('m1');
    await h.container.pump();
    expect(h.player.asked, ['play track m1', 'pause']);
    expect(canPreview('m1'), isFalse);
  });
}

void _closeTests() {
  for (final (name, leave) in <(String, void Function(DuplicatesHarness))>[
    ('another pair', (h) => h.commands.pressNext()),
    ('another filter', (h) => h.commands.setFilter(.dismissed)),
    ('a page over this one', (h) => h.coverWith(const OpenStats())),
    ('leaving the page', (h) => h.goBack()),
  ]) {
    test('$name closes the preview, which a list read again does '
        'not', () async {
      final h = await DuplicatesHarness.opened();
      h.copyCommands.pressPreview('m1');
      unawaited(h.commands.pressRefresh());
      h.sync.userSyncs.single.complete(const NoSyncLine());
      await turnsUntil(
        () => h.lists.length == 2,
        reason: 'the list is read again',
      );
      await pumpEventQueue();
      expect(h.player.shown, const LibraryTrackPreview('m1'));

      final closed = h.player.closed();
      leave(h);
      await closed;
      expect(h.player.shown, isNull);
    });
  }
}
