import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/album/album_viewmodel.dart';

import '../../helpers/short_timers.dart';
import 'album_harness.dart';

/// What the page says of the selected tracks together.
void main() {
  _playableTests();
  _unreadTests();
}

const _offline = AlbumSelection(
  count: 1,
  canPlay: false,
  playOffReason: 'Nothing here plays offline.',
);

AlbumSelection _playable(int count) =>
    AlbumSelection(count: count, canPlay: true, playOffReason: null);

void _pressEach(AlbumCommands commands) => commands
  ..pressPlay()
  ..pressPlayNext()
  ..pressAddToQueue();

void _playableTests() {
  test('offline the selected tracks can only be started while one of them is '
      'on the device, whatever else of the album is', () async {
    final h = await AlbumHarness.create(offline: true);
    expect((await h.open()).canPlay, isTrue);
    h.commands().pressSelect();
    expect(
      h.state().selection,
      const AlbumSelection(count: 0, canPlay: false, playOffReason: null),
    );

    h.commands().tapRow('f');
    expect(h.state().selection, _offline);
    _pressEach(h.commands());
    await h.container.pump();
    expect(h.actions.calls, isEmpty);

    h.commands().tapRow('g');
    expect(h.state().selection, _playable(2));
    await h.run((commands) => commands.pressPlay());
    expect(h.actions.calls, ['play tracks(g,f)']);
  });

  test('a selected track can be started once it is downloaded, and any one '
      'online', () async {
    final h = await AlbumHarness.create(offline: true);
    await h.open();
    h.commands()
      ..pressSelect()
      ..tapRow('f');
    expect(h.state().selection, _offline);

    await h.finishDownload('f');
    await h.shows((state) => state.selection == _playable(1));
    await h.removeDownload('f');
    await h.shows((state) => state.selection == _offline);
    h.goOnline();
    await h.shows((state) => state.selection == _playable(1));
  });

  test('while the server could not be checked only what is on the device can '
      'be started, and the reason names the server', () async {
    final h = await AlbumHarness.create();
    await h.open();
    h.commands()
      ..pressSelect()
      ..tapRow('f');
    expect(h.state().selection, _playable(1));

    h.isServerBlocked = true;
    const unchecked = AlbumSelection(
      count: 1,
      canPlay: false,
      playOffReason: 'Unavailable until the server answers',
    );
    await h.shows((state) => state.selection == unchecked);

    h.commands().tapRow('g');
    expect(h.state().selection, _playable(2));
  });
}

void _unreadTests() {
  test(
    'a selected track counts, and can be started, while a sync has pushed its '
    'row out of what is read, until it leaves the album',
    withoutShortWaits(() async {
      final h = await openLongAlbum(ticked: ['long-50', 'long-599']);
      await syncToFront(h, 'long-7');
      expect(h.state(long).selected, ['long-599']);
      expect(h.state(long).selection, _playable(2));

      h.commands(long).tapRow('long-599');
      expect(h.state(long).selection, _playable(1));
      h.goOffline();
      await h.shows((state) => state.selection == _offline, album: long);
      await h.finishDownload('long-50');
      await h.shows((state) => state.selection == _playable(1), album: long);

      await h.moveTo(air, 'long-50');
      await h.shows((state) => state.selection?.count == 0, album: long);
    }),
  );
}
