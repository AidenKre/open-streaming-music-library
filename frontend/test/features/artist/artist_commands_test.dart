import 'dart:async';
import 'dart:ui' show Rect;

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/artist/artist_viewmodel.dart';
import 'package:frontend/features/item_menu/item_menu_viewmodel.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/destination_payloads.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/models/library_sort.dart';
import 'package:frontend/playback/audio_state.dart';
import 'package:frontend/playback/playback_engine.dart';
import 'package:frontend/playback/playback_requests.dart';

import '../../helpers/run_async_until.dart';
import '../../helpers/short_timers.dart';
import 'artist_harness.dart';

const _nothingOffline = 'Nothing here plays offline.';

void main() {
  _playTests();
  _tapTests();
  _albumTests();
  group('an ended album', _endedAlbumTests);
  _offlineTests();
  _busyTests();
  _menuTests();
  _rowActionTests();
}

void _playTests() {
  test('on the overview Play and Shuffle take the artist, and a refusal is '
      'told', () async {
    final h = await ArtistHarness.create();
    await h.open();
    await h.run((commands) => commands.pressPlay());
    expect(h.toasts, isEmpty);
    h.actions.scopeOutcome = const RejectedEmpty();
    await h.run((commands) => commands.pressShuffle());
    expect(h.actions.calls, ['play artist(4)', 'shuffle artist(4)']);
    expect(h.toasts, ['Nothing to play here right now.']);
  });

  test('in a full list Play and Shuffle take that list in its order, and not '
      'the artist', () async {
    final h = await ArtistHarness.create();
    await h.open();
    await h.openList(ArtistSection.singles);
    await h.run((commands) => commands.pressPlay());
    expect(await h.startedTracks(), ['s5', 's4', 's3', 's2', 's1']);

    h.commands().setSort(LibrarySort.title);
    await h.showsRead();
    await h.run((commands) => commands.pressShuffle());
    expect(await h.startedTracks(), ['s2', 's4', 's3', 's5', 's1']);

    await h.openList(ArtistSection.albums);
    await h.run((commands) => commands.pressPlay());
    expect(await h.startedTracks(), ['g', 'f1', 'f2', 'e', 'd', 'c', 'b', 'a']);
    expect(h.actions.calls, ['playList', 'shuffleList', 'playList']);
  });
}

void _tapTests() {
  test(
    'a tap on the overview plays the whole section from that track, with the '
    'rows that are not shown or read',
    withoutShortWaits(() async {
      final h = await ArtistHarness.create();
      await h.seedLongAlbum();
      await h.open();
      await h.run((commands) => commands.tapTrack(ArtistSection.singles, 's4'));
      expect(await h.startedTracks(), ['s5', 's4', 's3', 's2', 's1']);

      await h.run((commands) => commands.tapTrack(ArtistSection.tracks, 'f2'));
      expect(await h.startedTracks(), [
        ...annTracks.take(8),
        for (var n = longTrackCount - 1; n >= 0; n--) 'long-$n',
        ...annTracks.skip(8),
      ]);
      expect(h.actions.calls, ['playFrom s4', 'playFrom f2']);
    }),
  );

  test('a single that stands in both sections plays that of the tap', () async {
    final h = await ArtistHarness.create();
    await h.open(cy);
    for (final (section, tracks) in [
      (ArtistSection.singles, ['z1', 'z2']),
      (ArtistSection.tracks, ['z2', 'z1']),
    ]) {
      await h.run((commands) => commands.tapTrack(section, 'z1'), artist: cy);
      expect(await h.startedTracks(), tracks);
    }
  });

  test('a tap in a full list plays it in its order, which that on the overview '
      'does not take', () async {
    final h = await ArtistHarness.create();
    await h.open();
    await h.openList(ArtistSection.singles);
    h.commands().setSort(LibrarySort.dateAdded);
    await h.showsRead();
    await h.run((commands) => commands.tapTrack(ArtistSection.singles, 's1'));
    expect(await h.startedTracks(), ['s3', 's1', 's5', 's2', 's4']);

    // The last single, also as the last track, and an album: none is where it
    // is tapped.
    h.commands()
      ..pressBack()
      ..tapTrack(ArtistSection.singles, 's1')
      ..tapTrack(ArtistSection.tracks, 's1')
      ..tapTrack(ArtistSection.albums, '21');
    await h.run((commands) => commands.tapTrack(ArtistSection.singles, 's2'));
    expect(await h.startedTracks(), ['s5', 's4', 's3', 's2', 's1']);
    expect(h.actions.calls, ['playFrom s1', 'playFrom s2']);
  });
}

void _endedAlbumTests() {
  test('Play on an album that has played to its end starts it again from its '
      'first track', () async {
    final h = await ArtistHarness.create();
    await h.open();
    h.player.report(
      AudioState(
        playback: PlaybackSlice(
          currentTrack: (await h.track('f2')).track,
          processing: EngineProcessingState.completed,
        ),
      ),
    );
    await h.shows((state) => state.album('Air').isPlaying);
    await h.run((commands) => commands.pressPlayAlbum('25'));
    expect(h.actions.calls, ['play album(4,25)']);
    expect(h.player.calls, isEmpty);
  });
}

void _albumTests() {
  test('the play button of an album plays it and opens nothing, and a press on '
      'the album opens it and plays nothing', () async {
    final h = await ArtistHarness.create();
    await h.open();
    await h.run((commands) => commands.pressPlayAlbum('25'));
    expect(h.actions.calls, ['play album(4,25)']);
    expect(h.destinations, isEmpty);

    h.commands()
      ..pressAlbum('24')
      ..pressAlbum('26')
      ..pressAlbum('f1')
      ..pressPlayAlbum('26');
    await h.container.pump();
    expect(h.destinations, const [
      OpenAlbum(AlbumScope(artistId: 4, albumId: 24)),
    ]);
    expect(h.actions.calls, ['play album(4,25)']);

    await h.openList(ArtistSection.albums);
    await h.run((commands) => commands.pressPlayAlbum('26'));
    expect(h.actions.calls.last, 'play album(4,26)');
  });

  test(
    'Pause on the album that is heard pauses the player, on any other album '
    'or while it is paused it does nothing, and Play goes on after it',
    () async {
      final h = await ArtistHarness.create();
      await h.open();
      final current = (await h.track('f2')).track;
      Future<ArtistState> report({required bool isPlaybackOn}) {
        h.player.report(
          AudioState(
            playback: PlaybackSlice(
              currentTrack: current,
              playWhenReady: isPlaybackOn,
            ),
          ),
        );
        return h.shows(
          (state) =>
              state.album('Air').isPlaying &&
              state.isPlaybackOn == isPlaybackOn,
        );
      }

      final paused = await report(isPlaybackOn: false);
      expect(paused.isHeard(paused.album('Air')), isFalse);
      h.commands().pressPauseAlbum('25');
      expect(h.player.calls, isEmpty);
      h.commands().pressPlayAlbum('25');
      expect(h.player.calls, ['resume']);
      expect(h.actions.calls, isEmpty);
      h.player.calls.clear();

      final heard = await report(isPlaybackOn: true);
      expect(
        [
          for (final album in heard.content.albums)
            if (heard.isHeard(album)) album.title,
        ],
        ['Air'],
      );
      h.commands()
        ..pressPauseAlbum('21')
        ..pressPauseAlbum('25');
      expect(h.player.calls, ['pause']);
      expect(h.actions.calls, isEmpty);
    },
  );

  test('an album of which nothing can play now cannot be played, which a '
      'download changes', () async {
    final h = await ArtistHarness.create();
    await h.open();
    // The server gives nothing, and the page still shows every album.
    h.isServerBlocked = true;
    final blocked = await h.shows((state) => !state.album('Moth').canPlay);
    expect(blocked.album('Air').canPlay, isTrue);
    h.commands().pressPlayAlbum('21');
    await h.container.pump();
    expect(h.actions.calls, isEmpty);

    await h.finishDownload('g');
    await h.shows((state) => state.album('Moth').canPlay);
    await h.run((commands) => commands.pressPlayAlbum('21'));
    expect(h.actions.calls, ['play album(4,21)']);
  });
}

void _offlineTests() {
  test('offline with nothing on the device Play and Shuffle are off with the '
      'reason, on the overview and in a full list', () async {
    final h = await ArtistHarness.create(offline: true, onDevice: const {});
    void press() => h.commands()
      ..pressPlay()
      ..pressShuffle();
    final overview = await h.open();
    expect(
      (overview.canPlay, overview.playOffReason),
      (false, _nothingOffline),
    );
    press();
    h.commands().setSection(ArtistSection.tracks);
    final list = await h.shows(
      (state) => state.content is ArtistFullList && state.playOffReason != null,
    );
    expect((list.canPlay, list.playOffReason), (false, _nothingOffline));
    press();
    await h.container.pump();
    expect(h.actions.calls, isEmpty);
  });

  test('offline a full list with nothing on the device is off while the artist '
      'can play', () async {
    final h = await ArtistHarness.create(offline: true, onDevice: const {'c'});
    expect((await h.open()).canPlay, isTrue);
    h.commands().setSection(ArtistSection.singles);
    final singles = await h.shows((state) => state.playOffReason != null);
    expect(singles.canPlay, isFalse);
    expect((await h.openList(ArtistSection.albums)).canPlay, isTrue);
  });

  test('offline a tap plays what of the section is on the device', () async {
    final h = await ArtistHarness.create(offline: true);
    await h.open();
    await h.run((commands) => commands.tapTrack(ArtistSection.tracks, 'c'));
    expect(h.actions.calls, ['playFrom c']);
    expect(await h.startedTracks(), ['f2', 'c', 's3']);
  });
}

void _busyTests() {
  test('while a start is out the page is busy and only a tap on a track '
      'starts another, and a failed one is told', () async {
    final h = await ArtistHarness.create();
    await h.open();
    final gate = Completer<void>();
    h.actions.startGate = gate.future;
    h.commands().pressPlay();
    await h.shows((state) => state.isBusy);

    h.commands()
      ..pressPlay()
      ..pressShuffle()
      ..pressPlayAlbum('21')
      ..pressRowAction('g', ItemActionKind.playNext)
      ..pressRowDownload('g');
    h.commands().tapTrack(ArtistSection.tracks, 'g');
    expect(h.actions.calls, ['play artist(4)', 'playFrom g']);
    final list = await h.openList(ArtistSection.singles);
    expect(list.isBusy, isTrue, reason: 'the start is still out');
    h.commands().pressPlay();

    gate.completeError(StateError('no queue'));
    await h.shows((state) => !state.isBusy);
    expect(h.toasts, List.filled(2, "Couldn't start playback."));
    h.actions.startGate = null;
    await h.run((commands) => commands.pressPlay());
    expect(h.actions.calls, ['play artist(4)', 'playFrom g', 'playList']);
  });
}

void _menuTests() {
  test('a long press, a right click and More open the menu of that row or of '
      'the artist where it was pressed, and Settings its page', () async {
    final h = await ArtistHarness.create();
    await h.open();
    Rect at(double top) => Rect.fromLTWH(8, top, 300, 44);
    h.commands()
      ..longPressRow('25', at(100))
      ..rightClickRow('s4', at(200))
      ..pressRowMore('g', at(300))
      ..pressRowMore('x', at(350))
      ..pressMore(at(400))
      ..pressSettings();
    expect(h.destinations, [
      OpenItemMenu(
        const LibraryItemSubject(AlbumScope(artistId: 4, albumId: 25)),
        at(100),
      ),
      OpenItemMenu(LibraryItemSubject(await h.track('s4')), at(200)),
      OpenItemMenu(LibraryItemSubject(await h.track('g')), at(300)),
      OpenItemMenu(const LibraryItemSubject(ann), at(400)),
      const OpenSettings(),
    ]);
    expect(h.actions.calls, isEmpty);
  });
}

void _rowActionTests() {
  test('an album and a track can be played next or added to the queue; every '
      'other action does nothing', () async {
    final h = await ArtistHarness.create();
    await h.open();
    final offered = [for (final action in hoverActions) action.kind];
    for (final kind in ItemActionKind.values) {
      if (!offered.contains(kind)) h.commands().pressRowAction('g', kind);
    }
    h.commands().pressRowAction('x', ItemActionKind.playNext);
    for (final id in ['25', 'g']) {
      for (final kind in offered) {
        await h.run((commands) => commands.pressRowAction(id, kind));
      }
    }
    expect(h.actions.calls, [
      'playNext album(4,25)',
      'addToQueue album(4,25)',
      'playNext track(g)',
      'addToQueue track(g)',
    ]);
  });

  test('a track that is not on the device can be downloaded, and one that is, '
      'or an album, cannot', () async {
    final h = await ArtistHarness.create();
    await h.open();
    h.commands()
      ..pressRowDownload('f2')
      ..pressRowDownload('25');
    await h.run((commands) => commands.pressRowDownload('g'));
    expect(h.actions.calls, ['download track(g)']);
    await turnsUntil(() => h.toasts.isNotEmpty, reason: 'the toast');
    expect(h.toasts, hasLength(1));
  });
}
