import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/player/player_viewmodel.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/effects_queue.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/models/track_names.dart';
import 'package:frontend/models/ui/queue_origin.dart';
import 'package:frontend/playback/playback_requests.dart';

import '../../../helpers/run_async_until.dart';
import '../../../helpers/running_queue.dart';
import '../player_harness.dart';

/// Where the music comes from, what plays next, and the ways to the album and
/// the artist, over the real queue.
void main() {
  // The system is asked whether it reduces motion.
  TestWidgetsFlutterBinding.ensureInitialized();

  _sourceTests();
  _addedTests();
  _nextTests();
  _goToTests();
}

Future<PlayerState> _becomes(
  RunningQueue queue,
  bool Function(PlayerState state) matches,
) => waitForEmission<PlayerState>(
  subscribe: (onValue) => queue.container
      .listen(
        playerStateProvider,
        (_, state) => onValue(state),
        fireImmediately: true,
      )
      .close,
  matches: matches,
);

void _sourceTests() {
  test('the source is not known at first, then it is the album, the artist or '
      'neither, and there is none once nothing plays', () async {
    final queue = await RunningQueue.create(['a', 'b']);
    final track = TrackScope(await queue.fixture.track('b'));
    PlayerState now() => queue.container.read(playerStateProvider);

    await queue.start(['a', 'b'], at: 'a');
    expect(now().track, isNotNull);
    expect(now().source, isNull, reason: 'it is not read yet');
    await _becomes(queue, (state) => state.source == const LibraryOrigin());

    for (final (scope, matches) in [
      (track.album!, (QueueOrigin? o) => o is AlbumOrigin && o.album.id == 2),
      (
        track.artist!,
        (QueueOrigin? o) => o is ArtistOrigin && o.name == 'Artist 2',
      ),
    ]) {
      await queue.submit(PlayList(const ['b'], 0, CollectionSource.of(scope)));
      await _becomes(queue, (state) => matches(state.source));
    }

    await queue.syncedDeletionOf(['a', 'b']);
    final ended = await _becomes(queue, (state) => state.track == null);
    expect((ended.source, ended.next), (null, null));
  });
}

void _addedTests() {
  test('a track that the user added to the queue is not said to be of its '
      'album, and the one after it is again', () async {
    final queue = await RunningQueue.create(['a', 'b', 'x']);
    final album = TrackScope(await queue.fixture.track('a')).album!;
    await queue.submit(
      PlayList(const ['a', 'b'], 0, CollectionSource.of(album)),
    );
    await _becomes(queue, (state) => state.source is AlbumOrigin);
    await queue.playNext(['x']);

    final states = <PlayerState>[];
    queue.container.listen(playerStateProvider, (_, now) => states.add(now));
    await queue.skipNext();
    final added = await _becomes(queue, (state) => state.addedByHand);
    expect((added.track!.title, added.source), ('Track x', null));

    await queue.skipNext();
    final after = await _becomes(queue, (state) => !state.addedByHand);
    expect(after.track!.title, 'Track b');
    expect(after.source, isA<AlbumOrigin>());
    expect(
      states.where((state) => !state.addedByHand && state.source == null),
      isEmpty,
      reason: 'the line does not go away for a moment at a skip',
    );
  });
}

void _nextTests() {
  test('the next track follows a skip and a change of the queue, has its '
      'names, and is null at the end', () async {
    final queue = await RunningQueue.create(['a', 'b', 'x']);
    Future<void> expectNext(NextTrack? next) =>
        _becomes(queue, (state) => state.track != null && state.next == next);

    await queue.start(['a', 'b'], at: 'a');
    await expectNext((title: 'Track b', artist: 'Artist 2'));
    await queue.playNext(['x']);
    await expectNext((title: 'Track x', artist: 'Artist 3'));
    await queue.skipNext();
    await expectNext((title: 'Track b', artist: 'Artist 2'));
    await queue.skipNext();
    await expectNext(null);
    // Nothing comes later that would take its place.
    await queue.settled();
    await queue.container.pump();
    expect(queue.container.read(playerStateProvider).next, isNull);
  });

  test('a next track without a title has the stand-in of one, and no artist '
      'where none is known', () async {
    final harness = PlayerHarness()..next = playerTrack('untitled');
    await harness.report(playingAt(Duration.zero, track: playerTrack('a')));
    expect(harness.state.next, (title: unknownTrackName, artist: null));
  });
}

void _goToTests() {
  List<Effect> opened(PlayerHarness harness) => [
    for (final queued in harness.container.read(effectsQueueProvider))
      queued.effect,
  ];

  test('Go to album and Go to artist open those of the track that plays by '
      'then, and nothing where the library has none', () async {
    final queue = await RunningQueue.create(['a', 'b']);
    final [first, second] = [
      await queue.fixture.track('a'),
      await queue.fixture.track('b'),
    ];
    final harness = PlayerHarness();
    void pressBoth() => harness.commands
      ..pressGoToAlbum()
      ..pressGoToArtist();

    pressBoth();
    expect(opened(harness), isEmpty, reason: 'nothing plays');

    await harness.report(
      playingAt(Duration.zero, track: playerTrack('x', album: 'Loose')),
    );
    final unknown = harness.state.track!;
    expect((unknown.canGoToAlbum, unknown.canGoToArtist), (false, false));
    pressBoth();
    expect(opened(harness), isEmpty, reason: 'the library knows neither');

    await harness.report(playingAt(Duration.zero, track: first));
    await harness.report(playingAt(Duration.zero, track: second, itemId: 2));
    final known = harness.state.track!;
    expect((known.canGoToAlbum, known.canGoToArtist), (true, true));
    pressBoth();
    expect(opened(harness), const [
      DestinationEffect(OpenAlbum(AlbumScope(artistId: 2, albumId: 2))),
      DestinationEffect(OpenArtist(ArtistScope(artistId: 2))),
    ]);
  });
}
