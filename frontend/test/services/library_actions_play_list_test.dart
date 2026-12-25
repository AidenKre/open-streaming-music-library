// Play, Shuffle and a tap over a whole list, with the real player and its
// requests over an in-memory library. The library is described at
// `seedPlayableLibrary`; expected queues are written out by hand.
import 'dart:async';

import 'package:drift/drift.dart' show OrderingTerm, Value;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/models/app/destination_payloads.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/models/library_sort.dart';
import 'package:frontend/models/list_query.dart';
import 'package:frontend/models/media_kind.dart';
import 'package:frontend/models/playable_list.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/playback/playback_requests.dart';
import 'package:frontend/providers/offline_mode_provider.dart';
import 'package:frontend/services/download_providers.dart';
import 'package:frontend/services/library_actions.dart';

import '../helpers/query_probes.dart';
import '../helpers/running_queue.dart';
import '../helpers/test_offline.dart';
import '../repositories/playable_library.dart';

void main() {
  _orderTests();
  _shuffleTests();
  _nothingStartsTests();
  _offlineTests();
  _recordTests();
  _canPlayTests();
  _placeTests();
  _albumTapTests();
}

Future<RunningQueue> _library({
  Set<String> downloaded = const {},
  GatedSelects? gate,
}) async {
  final queue = await RunningQueue.create([], interceptor: gate);
  await seedPlayableTaps(await seedPlayableLibrary(queue.db));
  for (final uuid in downloaded) {
    await queue.download(uuid);
  }
  return queue;
}

final _byTitle = ListQuery(kind: MediaKind.tracks);

extension on RunningQueue {
  LibraryActionControls get actions => container.read(libraryActionsProvider);

  Future<PlaybackOutcome> ended(Future<PlaybackOutcome> action) async {
    final outcome = await action;
    await settled();
    return outcome;
  }

  Future<PlaybackOutcome> play(PlayableList list) =>
      ended(actions.playList(list));

  Future<PlaybackOutcome> shuffle(PlayableList list) =>
      ended(actions.shuffleList(list));

  Future<PlaybackOutcome> tap(ListQuery query, String uuid) async =>
      ended(actions.playFrom(query, await fixture.track(uuid)));

  /// Whether [list] can play, from when that is known.
  Stream<bool> watchCanPlay(PlayableList list) => Stream.multi((answers) {
    final heard = container.listen(canPlayListProvider(list), (_, canPlay) {
      if (canPlay != null) answers.add(canPlay);
    }, fireImmediately: true);
    answers.onCancel = heard.close;
  });

  Future<bool> canPlay(PlayableList list) => watchCanPlay(list).first;

  /// The queue in play order as one text, then the playing track.
  Future<(String, String?)> now() async =>
      ((await uuids()).join(), state.playback.currentTrack?.uuidId);

  /// Expects [action] to end as [outcome] and to leave the running queue, and
  /// what sounds, as they were.
  Future<void> expectUntouched(
    Future<PlaybackOutcome> Function() action,
    TypeMatcher<PlaybackOutcome> outcome,
  ) async {
    await start(['c', 'e'], at: 'e');
    final before = [...await stored(), ...sound()];
    expect(await action(), outcome);
    expect([...await stored(), ...sound()], before);
  }
}

void _orderTests() {
  group('Play and a tap queue the list', () {
    for (final (kind, sort, text, filter, expected) in [
      (MediaKind.tracks, LibrarySort.title, '', _all, 'dhcaefbg'),
      (MediaKind.tracks, LibrarySort.artist, '', _all, 'hfdecabg'),
      (MediaKind.tracks, LibrarySort.year, '', _all, 'defabchg'),
      (MediaKind.tracks, LibrarySort.dateAdded, '', _all, 'ecghadfb'),
      (MediaKind.tracks, LibrarySort.recentlyPlayed, '', _all, 'fbhdcaeg'),
      (MediaKind.tracks, LibrarySort.album, '', _all, 'fhdecbag'),
      (MediaKind.tracks, LibrarySort.title, 'cleo', _all, 'cab'),
      (MediaKind.tracks, LibrarySort.bestMatch, 'cleo', _all, 'cba'),
      (MediaKind.tracks, LibrarySort.title, '', _downloaded, 'dabg'),
      (MediaKind.tracks, LibrarySort.title, 'cleo', _downloaded, 'ab'),
      (MediaKind.singles, LibrarySort.dateAdded, '', _all, 'gh'),
    ]) {
      final words = text.isEmpty ? '' : ' with the text $text';
      test('${kind.name} by ${sort.name}, ${filter.name}$words', () async {
        final queue = await _library(downloaded: {'a', 'b', 'd', 'g'});
        final query = ListQuery(
          kind: kind,
          sort: sort,
          searchText: text,
          filter: filter,
        );

        expect(await queue.play(QueryList(query)), isA<Accepted>());
        expect(await queue.now(), (expected, expected[0]));
        for (final tapped in [expected[1], expected[expected.length - 1]]) {
          expect(await queue.tap(query, tapped), isA<Accepted>());
          expect(await queue.now(), (expected, tapped));
        }
      });
    }
  });

  test('Play and a tap queue the tracks of one artist by album in the order '
      'of the artist', () async {
    final queue = await _library();
    final ofCleo = ListQuery(
      kind: MediaKind.tracks,
      artistId: 1,
      sort: LibrarySort.album,
    );
    await queue.play(QueryList(ofCleo));
    expect(await queue.now(), ('bacg', 'b'));
    await queue.tap(ofCleo, 'c');
    expect(await queue.now(), ('bacg', 'c'));
  });

  test('a track with unknown values plays at its place and keeps them '
      'unknown in the queue', () async {
    final queue = await _library();
    await queue.play(QueryList(ListQuery(kind: MediaKind.artists)));

    final tracks = await queue.repo.getSessionTracksInPlayOrder(
      queue.state.queue.sessionId!,
    );
    expect(tracks.map((entry) => entry.uuidId).join(), 'fhdebacg');
    final TrackUI(:title, :artist, :album, :year, :duration) =
        tracks.last.track;
    expect([title, artist, album, year, duration], everyElement(isNull));
  });

  test('a recently added list is played as it is when Play is '
      'pressed', () async {
    final queue = await _library();
    final list = QueryList(
      ListQuery(kind: MediaKind.albums, sort: LibrarySort.dateAdded),
    );
    await queue.play(list);
    expect(await queue.now(), ('decbaf', 'd'));

    await queue.db.customStatement(
      "UPDATE tracks SET created_at = 99 WHERE uuid_id = 'f'",
    );
    await queue.play(list);
    expect(await queue.now(), ('fdecba', 'f'));
  });
}

const _all = LibraryFilter.all;
const _downloaded = LibraryFilter.downloaded;

void _shuffleTests() {
  test('Shuffle plays each track of the list once, in the order the drawn '
      'numbers give', () async {
    final queue = await _library();
    final recents = await captureRecents(queue.container);

    // The list is f h d e b a g c. The lowest draws take its first track, then
    // the others with the first of them, h, put last.
    expect(await queue.shuffle(recents), isA<Accepted>());
    expect(await queue.now(), ('fdebagch', 'f'));
    expect(queue.state.shuffle.shuffleOn, isTrue);
  });

  test('with the shuffle of the player on, Play keeps the order of the list '
      'and a tap shuffles what follows', () async {
    final queue = await _library();
    await queue.start(['c'], at: 'c');
    await queue.player.toggleShuffle();
    expect(queue.state.shuffle.shuffleOn, isTrue);

    // The list is d h c a e f b g.
    await queue.tap(_byTitle, 'a');
    expect(await queue.now(), ('dhcafbge', 'a'));
    expect(queue.state.shuffle.shuffleOn, isTrue);

    await queue.play(QueryList(_byTitle));
    expect(await queue.now(), ('dhcaefbg', 'd'));
    expect(queue.state.shuffle.shuffleOn, isFalse);
  });
}

void _nothingStartsTests() {
  group('nothing starts and the queue stays', () {
    test('on a tap of a track that has left the list', () async {
      final queue = await _library(downloaded: {'d', 'b'});
      final downloads = ListQuery(kind: MediaKind.tracks, filter: _downloaded);
      await queue.expectUntouched(
        () => queue.tap(downloads, 'a'),
        isA<RejectedEmpty>(),
      );
    });

    test('for an empty list', () async {
      final queue = await _library();
      final none = QueryList(
        ListQuery(kind: MediaKind.albums, searchText: 'nowhere'),
      );
      await queue.expectUntouched(() => queue.play(none), isA<RejectedEmpty>());
      await queue.expectUntouched(
        () => queue.shuffle(RecentlyPlayedList(const [])),
        isA<RejectedEmpty>(),
      );
    });

    test('for a snapshot that has expired, and the outcome says so while the '
        'list still counts as playable', () async {
      final queue = await _library();
      final lists = [
        await captureRecents(queue.container),
        await captureRanking(queue.container, RankingKind.tracks),
      ];
      await expireSnapshots(queue.db);

      for (final list in lists) {
        for (final press in [queue.play, queue.shuffle]) {
          await queue.expectUntouched(
            () => press(list),
            isA<RejectedExpiredSnapshot>(),
          );
        }
        expect(await queue.canPlay(list), isTrue);
      }
      expect(
        playbackOutcomeMessage(const RejectedExpiredSnapshot()),
        'This list was out of date. Try again.',
      );
    });

    test('for a list that cannot be read', () async {
      final queue = await _library();
      final recents = await captureRecents(queue.container);
      final list = RankingList(RankingKind.tracks, recents.snapshots.first);
      await queue.expectUntouched(() => queue.play(list), isA<Failed>());
    });

    test('when the session ends while the list is read', () async {
      final queue = await _library();
      final outcome = queue.actions.playList(QueryList(_byTitle));
      queue.container.dispose();
      expect(await outcome, isA<RejectedEmpty>());
      expect(await queue.repo.getActiveSession(), isNull);
    });
  });
}

void _offlineTests() {
  group('offline', () {
    test('Play, Shuffle and a tap take what is downloaded', () async {
      final queue = await _library(downloaded: {'a', 'b', 'd', 'g'});
      final ranking = await captureRanking(
        queue.container,
        RankingKind.artists,
      );
      queue.goOffline();

      await queue.tap(_byTitle, 'b');
      expect(await queue.now(), ('dabg', 'b'));
      await queue.play(QueryList(ListQuery(kind: MediaKind.artists)));
      expect(await queue.now(), ('dbag', 'd'));
      await queue.play(
        QueryList(
          ListQuery(kind: MediaKind.tracks, sort: LibrarySort.dateAdded),
        ),
      );
      expect(await queue.now(), ('gadb', 'g'));
      await queue.shuffle(ranking);
      // The list is b a g d.
      expect(await queue.now(), ('bgda', 'b'));
    });

    test('a list keeps its own filter and takes what is downloaded of '
        'it', () async {
      final queue = await _library(downloaded: {'a', 'c', 'd', 'e'});
      await (queue.db.update(queue.db.trackmetadata)
            ..where((t) => t.uuidId.isIn(['a', 'd', 'h'])))
          .write(const TrackmetadataCompanion(codec: Value('flac')));
      queue.goOffline();
      final flac = ListQuery(
        kind: MediaKind.tracks,
        filter: LibraryFilter.flacOnly,
      );
      final elsewhere = ListQuery(
        kind: MediaKind.tracks,
        filter: LibraryFilter.notOnDevice,
      );

      await queue.play(QueryList(flac));
      expect(await queue.now(), ('da', 'd'));
      await queue.tap(flac, 'a');
      expect(await queue.now(), ('da', 'a'));
      await queue.expectUntouched(
        () => queue.play(QueryList(elsewhere)),
        isA<RejectedUnplayableOffline>(),
      );
      expect(await queue.canPlay(QueryList(elsewhere)), isFalse);
    });

    test('a list with nothing on the device is unplayable, and an empty one '
        'is empty', () async {
      final queue = await _library(downloaded: {'c', 'e'});
      queue.goOffline();
      final ofAbel = ListQuery(kind: MediaKind.albums, artistId: 3);
      final ofNobody = ListQuery(kind: MediaKind.albums, artistId: 4);

      await queue.expectUntouched(
        () => queue.play(QueryList(ofAbel)),
        isA<RejectedUnplayableOffline>(),
      );
      await queue.expectUntouched(
        () => queue.play(QueryList(ofNobody)),
        isA<RejectedEmpty>(),
      );
    });
  });
}

void _recordTests() {
  test('the queue names its list, and only a tap is a click', () async {
    final queue = await _library();
    final ofCleo = ListQuery(kind: MediaKind.albums, artistId: 1);
    final lists = {
      QueryList(_byTitle): ('library', null),
      QueryList(ofCleo): ('artist', 1),
      await captureRecents(queue.container): ('recents', null),
      await captureRanking(queue.container, RankingKind.albums): (
        'listening_stats',
        null,
      ),
    };
    final taps = queue.db.select(queue.db.historyEvents)
      ..where((e) => e.kind.equals('clicked'))
      ..orderBy([(e) => OrderingTerm(expression: e.localId)]);
    final before = (await taps.get()).length;

    for (final MapEntry(key: list, value: source) in lists.entries) {
      await queue.play(list);
      await queue.shuffle(list);
      final session = (await queue.repo.getActiveSession())!;
      expect((session.sourceType, session.sourceArtistId), source);
    }
    await queue.tap(_byTitle, 'e');
    final after = await taps.watch().firstWhere((e) => e.length > before);
    expect(after.skip(before).map((e) => '${e.entityType} ${e.entityRef}'), [
      'track e',
    ]);
  });
}

void _canPlayTests() {
  group('whether a list can play', () {
    /// Lists in which `f` is and `e` is not.
    final lists = <String, FutureOr<PlayableList> Function(RunningQueue)>{
      'tracks': (_) =>
          QueryList(ListQuery(kind: MediaKind.tracks, searchText: 'quill')),
      'artists': (_) =>
          QueryList(ListQuery(kind: MediaKind.artists, searchText: 'abel')),
      'albums': (_) =>
          QueryList(ListQuery(kind: MediaKind.albums, searchText: 'zinc')),
      'recently played': (queue) => captureRecents(
        queue.container,
        kinds: [MediaKind.albums, MediaKind.tracks],
      ),
      'a ranking': (queue) =>
          captureRanking(queue.container, RankingKind.tracks),
    };
    for (final MapEntry(key: name, value: capture) in lists.entries) {
      test('$name: follows the connection and a download in it', () async {
        final queue = await _library(downloaded: {'e'});
        final list = await capture(queue);
        final offline =
            queue.container.read(offlineModeProvider.notifier) as TestOffline;
        final answers = StreamIterator(queue.watchCanPlay(list));
        addTearDown(answers.cancel);
        Future<bool> next() async {
          expect(await answers.moveNext(), isTrue);
          return answers.current;
        }

        // Another page that shows the list closes meanwhile.
        final page = queue.container.listen(
          canPlayListProvider(list),
          (_, _) {},
        );
        expect(await next(), isTrue);
        page.close();
        offline.set(true);
        expect(await next(), isFalse);
        offline.set(false);
        expect(await next(), isTrue);
        offline.set(true);
        expect(await next(), isFalse);
        await queue.download('f');
        expect(await next(), isTrue);
      });
    }

    test('an empty list cannot, until a track comes into it', () async {
      final queue = await _library();
      final downloads = QueryList(
        ListQuery(kind: MediaKind.artists, filter: _downloaded),
      );
      final answers = StreamIterator(queue.watchCanPlay(downloads));
      addTearDown(answers.cancel);

      await answers.moveNext();
      expect(answers.current, isFalse);
      await queue.download('h');
      await answers.moveNext();
      expect(answers.current, isTrue);
      expect(await queue.canPlay(RecentlyPlayedList(const [])), isFalse);
    });

    test('is unknown until the list has been read', () async {
      final queue = await _library();
      final list = QueryList(_byTitle);
      expect(queue.container.read(canPlayListProvider(list)), isNull);
      expect(await queue.canPlay(list), isTrue);
    });
  });
}

/// Runs [press], holds its read of the list, asks for [newer] meanwhile and
/// lets the read go on. Gives how both ended.
Future<(PlaybackOutcome, T)> _whileRead<T>(
  RunningQueue queue,
  GatedSelects gate,
  Future<PlaybackOutcome> Function() press,
  Future<T> Function() newer,
) async {
  gate.armAt(gate.selects + 1);
  final pressed = press();
  await gate.reached;
  final asked = newer();
  gate.release();
  final outcomes = (await pressed, await asked);
  await queue.settled();
  return outcomes;
}

void _placeTests() {
  group('while the list of an older press is read,', () {
    late GatedSelects gate;
    late RunningQueue queue;
    setUp(() async {
      gate = GatedSelects(
        where: (sql) => sql.startsWith('SELECT tm.uuid_id FROM trackmetadata'),
      );
      queue = await _library(gate: gate);
    });

    final list = QueryList(_byTitle);
    final presses = <String, Future<PlaybackOutcome> Function()>{
      'Play': () => queue.actions.playList(list),
      'Shuffle': () => queue.actions.shuffleList(list),
      'a tap': () async =>
          queue.actions.playFrom(_byTitle, await queue.fixture.track('a')),
    };
    for (final MapEntry(key: name, value: press) in presses.entries) {
      test('$name: another Play stands', () async {
        final (older, _) = await _whileRead(
          queue,
          gate,
          press,
          () => queue.start(['c', 'e'], at: 'e'),
        );
        expect(older, isA<Superseded>());
        expect(await queue.now(), ('ce', 'e'));
      });

      test('$name: Stop stands', () async {
        await queue.start(['c', 'e'], at: 'e');
        final (older, _) = await _whileRead(
          queue,
          gate,
          press,
          queue.player.stop,
        );
        expect(older, isA<Superseded>());
        expect(await queue.now(), ('ce', 'e'));
        expect(queue.engine.wantsPlaying, isFalse);
      });
    }

    test('an Add to queue goes into the queue of that list', () async {
      final (older, _) = await _whileRead(
        queue,
        gate,
        () => queue.actions.playList(
          QueryList(ListQuery(kind: MediaKind.tracks, artistId: 3)),
        ),
        () => queue.addToQueue(['c']),
      );
      expect(older, isA<Accepted>());
      expect(await queue.now(), ('hcf', 'h'));
    });

    test('a list that turns out empty says nothing once another Play '
        'stands', () async {
      final (older, _) = await _whileRead(
        queue,
        gate,
        () => queue.actions.playList(
          QueryList(ListQuery(kind: MediaKind.tracks, searchText: 'nowhere')),
        ),
        () => queue.start(['e'], at: 'e'),
      );
      expect(older, isA<Superseded>());
      expect(await queue.now(), ('e', 'e'));
    });
  });

  test('a list that cannot be read says nothing once another Play '
      'stands', () async {
    final gate = GatedSelects();
    final queue = await _library(gate: gate);
    final recents = await captureRecents(queue.container);
    final unreadable = RankingList(RankingKind.tracks, recents.snapshots.first);
    final (older, _) = await _whileRead(
      queue,
      gate,
      () => queue.actions.playList(unreadable),
      () => queue.start(['e'], at: 'e'),
    );
    expect(older, isA<Superseded>());
    expect(await queue.now(), ('e', 'e'));
  });
}

void _albumTapTests() {
  /// Cleo's Night Swim, in its order: b a.
  const nightSwim = AlbumScope(artistId: 1, albumId: 10);

  test('a tap in an album queues that album in its own order and names '
      'it', () async {
    final queue = await _library();
    expect(await queue.tap(ListQuery.album(nightSwim), 'a'), isA<Accepted>());

    expect(await queue.now(), ('ba', 'a'));
    final session = (await queue.repo.getActiveSession())!;
    expect(
      (session.sourceType, session.sourceArtistId, session.sourceAlbumId),
      ('album', 1, 10),
    );
  });

  test('a tap in an album keeps its filter, and a track of another album '
      'starts nothing', () async {
    final queue = await _library(downloaded: {'a', 'c'});
    final downloads = ListQuery.album(nightSwim, filter: _downloaded);
    await queue.tap(downloads, 'a');
    expect(await queue.now(), ('a', 'a'));
    await queue.expectUntouched(
      () => queue.tap(downloads, 'c'),
      isA<RejectedEmpty>(),
    );
  });

  test('two albums are two lists', () {
    final query = ListQuery.album(nightSwim);
    expect(query, ListQuery.album(nightSwim));
    expect(
      query,
      isNot(ListQuery.album(const AlbumScope(artistId: 1, albumId: 11))),
    );
  });
}
