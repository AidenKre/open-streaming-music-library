// The play and queue actions on an album, an artist and picked tracks take
// their place in the order of requests when they are pressed. The real player
// and its requests over the library described at `seedPlayableLibrary`.
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/models/list_query.dart';
import 'package:frontend/models/media_kind.dart';
import 'package:frontend/models/playable_list.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/playback/playback_requests.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/services/library_action_runner.dart';
import 'package:frontend/services/library_actions.dart';
import 'package:riverpod/riverpod.dart';

import '../helpers/query_probes.dart';
import '../helpers/queued_toasts.dart';
import '../helpers/running_queue.dart';
import '../repositories/playable_library.dart';

/// Cleo's album of `b a`.
const _album = AlbumScope(artistId: 1, albumId: 10);

/// Abel, whose tracks are `f h`.
const _artist = ArtistScope(artistId: 3);

typedef _Action =
    Future<PlaybackOutcome> Function(LibraryActionControls, LibraryScope);

final _actions = <String, _Action>{
  'Play': (actions, scope) => actions.play(scope),
  'Shuffle': (actions, scope) => actions.shuffle(scope as CollectionScope),
  'Play next': (actions, scope) => actions.playNext(scope),
  'Add to queue': (actions, scope) => actions.addToQueue(scope),
};

void main() {
  _newerRequestTests();
  _pickedTests();
  _orderTests();
  _offlineTests();
  _failedCheckTests();
  _logTests();
  _tapTests();
  _unwrittenTests();
}

/// The queue `c e` that plays `e`. A read of tracks can be held with [_gate].
Future<RunningQueue> _playingQueue({String held = 'trackmetadata'}) async {
  _gate = GatedSelects(where: (sql) => sql.contains(held));
  final queue = await RunningQueue.create([], interceptor: _gate);
  await seedPlayableLibrary(queue.db);
  await queue.start(['c', 'e'], at: 'e');
  return queue;
}

late GatedSelects _gate;

extension on RunningQueue {
  LibraryActionControls get actions => container.read(libraryActionsProvider);

  Future<TracksScope> pick(List<String> uuids) async =>
      TracksScope([for (final uuid in uuids) await fixture.track(uuid)]);

  /// The queue in play order as one text, then the playing track.
  Future<(String, String?)> now() async =>
      ((await uuids()).join(), state.playback.currentTrack?.uuidId);

  /// Presses [action] on [scope], holds its first read, asks for [newer]
  /// meanwhile and lets the read go on. Gives how the press ended.
  Future<PlaybackOutcome> whileRead(
    _Action action,
    LibraryScope scope,
    Future<Object?> Function() newer,
  ) async {
    _gate.armAt(_gate.selects + 1);
    final pressed = action(actions, scope);
    await _gate.reached;
    final asked = newer();
    _gate.release();
    final outcome = await pressed;
    await asked;
    await settled();
    return outcome;
  }
}

void _newerRequestTests() {
  for (final MapEntry(key: name, value: action) in _actions.entries) {
    group('while the tracks of an older $name are read,', () {
      for (final (kind, scope) in [('album', _album), ('artist', _artist)]) {
        test('another Play stands: $kind', () async {
          final queue = await _playingQueue();
          final older = await queue.whileRead(
            action,
            scope,
            () => queue.start(['d', 'c'], at: 'c'),
          );
          expect(older, isA<Superseded>());
          expect(await queue.now(), ('dc', 'c'));
        });
      }

      test('Stop stands', () async {
        final queue = await _playingQueue();
        final older = await queue.whileRead(action, _album, queue.player.stop);
        expect(older, isA<Superseded>());
        expect(await queue.now(), ('ce', 'e'));
        expect(queue.engine.wantsPlaying, isFalse);
      });

      test('another Play stands and an album that turns out empty says '
          'nothing', () async {
        final queue = await _playingQueue();
        final older = await queue.whileRead(
          action,
          const AlbumScope(artistId: 1, albumId: 99),
          () => queue.start(['d', 'c'], at: 'c'),
        );
        expect(older, isA<Superseded>());
        expect(await queue.now(), ('dc', 'c'));
      });
    });

    if (name == 'Shuffle') continue;
    test('another Play stands while an older $name of picked tracks is '
        'prepared', () async {
      final queue = await _playingQueue(held: 'server_binding');
      final older = await queue.whileRead(
        action,
        await queue.pick(['h', 'a']),
        () => queue.start(['d', 'c'], at: 'c'),
      );
      expect(older, isA<Superseded>());
      expect(await queue.now(), ('dc', 'c'));
    });
  }
}

/// The tracks that are picked are read by the action itself.
void _pickedTests() {
  for (final start in PickedStart.values) {
    test('another Play and Stop stand while the picked tracks of an older '
        '${start.name} are read', () async {
      for (final (name, stops, kept) in [
        ('Play', false, ('dc', 'c')),
        ('Stop', true, ('ce', 'e')),
      ]) {
        final queue = await _playingQueue();
        final older = await queue.whileRead(
          (actions, scope) => actions.startPicked(
            start,
            () => queue.container
                .read(browseRepositoryProvider)
                .getTracksForScope(scope, offline: false),
          ),
          _album,
          stops ? queue.player.stop : () => queue.start(['d', 'c'], at: 'c'),
        );
        expect(older, isA<Superseded>(), reason: name);
        expect(await queue.now(), kept, reason: name);
      }
    });
  }

  test('picked tracks start in the order they were read in, and a pick of '
      'nothing starts nothing', () async {
    for (final (start, queued) in [
      (PickedStart.play, ('ha', 'h')),
      (PickedStart.playNext, ('chade', 'c')),
      (PickedStart.addToQueue, ('cdhae', 'c')),
    ]) {
      final queue = await _playingQueue();
      await queue.start(['c', 'e'], at: 'c');
      expect(
        await queue.actions.startPicked(start, () async => const []),
        isA<RejectedEmpty>(),
      );
      // Behind a track queued before, 'next' and 'end' are two places.
      await queue.actions.addToQueue(await queue.pick(['d']));
      expect(await queue.now(), ('cde', 'c'));
      final outcome = await queue.actions.startPicked(
        start,
        () async => (await queue.pick(['h', 'a'])).tracks,
      );
      await queue.settled();
      expect(outcome, isA<Accepted>());
      expect(await queue.now(), queued, reason: start.name);
    }
  });
}

void _orderTests() {
  test('of two albums the one pressed last plays, though the first is read '
      'last; a Play of nothing leaves the first', () async {
    final queue = await _playingQueue();
    final older = await queue.whileRead(
      _actions['Play']!,
      _album,
      () => queue.actions.play(_artist),
    );
    expect(older, isA<Superseded>());
    expect(await queue.now(), ('fh', 'f'));

    final another = await _playingQueue();
    final only = await another.whileRead(
      _actions['Play']!,
      _album,
      () => another.actions.play(const TracksScope([])),
    );
    expect(only, isA<Accepted>());
    expect(await another.now(), ('ba', 'b'));
  });

  test('tracks are queued in the order of the presses, though the first are '
      'read last', () async {
    final queue = await _playingQueue();
    final older = await queue.whileRead(
      _actions['Add to queue']!,
      _album,
      () => queue.actions.addToQueue(_artist),
    );
    expect(older, isA<Accepted>());
    expect(await queue.now(), ('cebafh', 'e'));
  });

  test('tracks queued while an album is read go into the queue of that '
      'album', () async {
    final queue = await _playingQueue();
    final older = await queue.whileRead(
      _actions['Play']!,
      _album,
      () => queue.actions.addToQueue(_artist),
    );
    expect(older, isA<Accepted>());
    expect(await queue.now(), ('bfha', 'b'));
  });
}

/// The app is online and its check of the server fails.
Future<void> _failServerCheck(RunningQueue queue) async {
  const url = 'http://s';
  final attempt = queue.gate.gate.startConnection(url, reportOffline: false);
  final probe = await queue.gate.nextProbe(after: 0, url: url);
  probe.fail(StateError('no answer'));
  await attempt;
}

void _failedCheckTests() {
  test('while the server could not be checked, a start of what is not on the '
      'device is refused without a word of offline', () async {
    final queue = await _playingQueue();
    await _failServerCheck(queue);
    for (final (name, start) in [
      ('an album', () => queue.actions.play(_album)),
      ('a list of tracks', () => queue.request(_listOf(['b', 'a']))),
      (
        'more for the queue',
        () => queue.request(const Enqueue(['b'], EnqueuePosition.end)),
      ),
    ]) {
      expect(
        await start(),
        isA<RejectedUnplayableOffline>().having(
          (refusal) => refusal.isOffline,
          'isOffline',
          isFalse,
        ),
        reason: name,
      );
    }

    queue.goOffline();
    expect(
      await queue.actions.play(_album),
      isA<RejectedUnplayableOffline>().having(
        (refusal) => refusal.isOffline,
        'isOffline',
        isTrue,
      ),
    );
    expect(await queue.now(), ('ce', 'e'));
  });
}

PlayList _listOf(List<String> uuids) =>
    PlayList(uuids, 0, const ListSource('search'));

void _offlineTests() {
  for (final name in ['Play', 'Play next', 'Add to queue']) {
    test('offline $name of picked tracks without a downloaded one gives the '
        'offline reason, of none the other one', () async {
      final queue = await _playingQueue();
      await queue.download('c');
      queue.goOffline();
      Future<String?> messageOf(LibraryScope scope) async =>
          playbackOutcomeMessage(await _actions[name]!(queue.actions, scope));

      expect(
        await messageOf(await queue.pick(['a', 'b'])),
        'Nothing here plays offline.',
      );
      expect(
        await messageOf(const TracksScope([])),
        'Nothing to play here right now.',
      );
      expect(await queue.now(), ('ce', 'e'));
    });
  }

  test('offline an album without a downloaded track gives the offline reason, '
      'an unknown one the other one', () async {
    final queue = await _playingQueue();
    queue.goOffline();
    expect(await queue.actions.play(_album), isA<RejectedUnplayableOffline>());
    expect(
      await queue.actions.play(const AlbumScope(artistId: 1, albumId: 99)),
      isA<RejectedEmpty>(),
    );
    expect(await queue.now(), ('ce', 'e'));
  });
}

final _runnerProvider = Provider(
  (ref) => LibraryActionRunner(() => ref, onBusy: (_) {}),
);

void _tapTests() {
  test('of two songs tapped in a row the second plays and Shuffle stays on, '
      'which Play in the menu of one track switches off', () async {
    final queue = await _playingQueue();
    await queue.player.toggleShuffle();
    final runner = queue.container.read(_runnerProvider);
    final first = await queue.fixture.track('h');
    final second = await queue.fixture.track('a');
    Future<PlaybackOutcome> tap(TrackUI track) => runner.tap(
      (actions) => actions.playFromList([track], 0, source: 'search'),
    );

    final (older, newer) = await (tap(first), tap(second)).wait;
    await queue.settled();
    expect(older, isA<Superseded>());
    expect(newer, isA<Accepted>());
    expect(await queue.now(), ('a', 'a'));
    expect(queue.state.shuffle.shuffleOn, isTrue);

    await queue.actions.play(TrackScope(second));
    await queue.settled();
    expect(queue.state.shuffle.shuffleOn, isFalse);
  });
}

void _logTests() {
  test('an action that fails leaves its cause in the log once, whether it '
      'returns the failure or throws it', () async {
    final queue = await _playingQueue();
    final runner = queue.container.read(_runnerProvider);

    queue.failNextTitleRead();
    final pick = await queue.pick(['h']);
    final failed = await runner.run((actions) => actions.playNext(pick));
    expect(queue.failures.errors, [(failed! as Failed).error]);
    expect('${queue.failures.errors.single}', contains('track read refused'));

    final thrown = StateError('no queue');
    await runner.run((_) async => throw thrown);
    expect(queue.failures.errors, [anything, same(thrown)]);
    await runner.runOrTell((_) async => throw thrown, failure: 'Not removed.');
    expect(queue.failures.errors, [anything, same(thrown), same(thrown)]);
    expect(queuedToasts(queue.container).last.message, 'Not removed.');
  });

  test('a refusal and a press that a newer one has overtaken leave nothing in '
      'the log', () async {
    final queue = await _playingQueue();
    queue.failNextTitleRead();
    final failed = await queue.actions.playNext(await queue.pick(['h']));
    expect(queue.failures.errors, [(failed as Failed).error]);

    await queue.actions.play(const TracksScope([]));
    await queue.actions.play(const AlbumScope(artistId: 1, albumId: 99));
    await queue.whileRead(
      _actions['Play']!,
      _album,
      () => queue.start(['d'], at: 'd'),
    );
    expect(queue.failures.errors, hasLength(1));
  });
}

void _unwrittenTests() {
  final byTitle = ListQuery(kind: MediaKind.tracks);
  for (final (name, press)
      in <(String, Future<PlaybackOutcome> Function(RunningQueue))>[
        ('Play of an album', (queue) => queue.actions.play(_album)),
        ('Shuffle of an artist', (queue) => queue.actions.shuffle(_artist)),
        (
          'Play of a list',
          (queue) => queue.actions.playList(QueryList(byTitle)),
        ),
        (
          'Shuffle of a list',
          (queue) => queue.actions.shuffleList(QueryList(byTitle)),
        ),
      ]) {
    test('a $name that another Play has overtaken while its tracks were read '
        'writes no queue', () async {
      final queue = await _playingQueue();
      await queue.whileRead(
        (_, _) => press(queue),
        _album,
        () => queue.actions.play(const AlbumScope(artistId: 2, albumId: 20)),
      );
      expect(await queue.now(), ('de', 'd'));
      expect(queue.createdQueues, ['ce', 'de']);
    });
  }

  test('a tap on a row that Stop has overtaken while the list was read writes '
      'no queue', () async {
    final queue = await _playingQueue();
    final tapped = await queue.fixture.track('a');
    final older = await queue.whileRead(
      (actions, _) => actions.playFrom(ListQuery.album(_album), tapped),
      _album,
      queue.player.stop,
    );
    expect(older, isA<Superseded>());
    expect(queue.createdQueues, ['ce']);
  });
}
