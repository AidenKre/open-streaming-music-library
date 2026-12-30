// The collection detail controller turns Play and Shuffle into one
// LibraryActions call each, blocks duplicate submits while one is in
// flight, always clears busy, and explains an action that did not start,
// with Retry. It decides no rule: the outcome comes from the model.
import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/playback/playback_requests.dart';
import 'package:frontend/services/library_actions.dart';
import 'package:frontend/ui/collection_detail_controller.dart';

import '../helpers/fake_library_actions.dart';

/// Play and Shuffle answer [next] (or throw [error]); with [gate] set they
/// wait for it.
class _GatedActions extends FakeLibraryActions {
  PlaybackOutcome next = const Accepted(1);
  Object? error;
  Completer<void>? gate;

  Future<PlaybackOutcome> _answer(String call) async {
    calls.add(call);
    final pending = gate;
    if (pending != null) await pending.future;
    final thrown = error;
    if (thrown != null) Error.throwWithStackTrace(thrown, StackTrace.current);
    return next;
  }

  @override
  Future<PlaybackOutcome> play(
    LibraryScope collection, {
    bool downloadedOnly = false,
  }) => _answer('play ${FakeLibraryActions.describe(collection)}');

  @override
  Future<PlaybackOutcome> shuffle(
    LibraryScope collection, {
    bool downloadedOnly = false,
  }) => _answer('shuffle ${FakeLibraryActions.describe(collection)}');
}

void main() {
  const album = AlbumScope(artistId: 1, albumId: 2);
  late _GatedActions actions;
  late ProviderContainer container;

  setUp(() {
    actions = _GatedActions();
    container = ProviderContainer(
      overrides: [libraryActionsProvider.overrideWithValue(actions)],
    );
  });

  tearDown(() => container.dispose());

  /// The controller for [scope], kept alive as a mounted page keeps it.
  CollectionDetailControls controls([CollectionScope scope = album]) {
    container.listen(collectionDetailControllerProvider(scope), (_, _) {});
    return container.read(collectionDetailControllerProvider(scope));
  }

  group('busy', () {
    test(
      'Play calls LibraryActions.play once and is busy until it answers',
      () async {
        final c = controls();
        actions.gate = Completer<void>();
        final pending = c.play();
        expect(c.busy, isTrue);
        expect(actions.calls, ['play album(1,2)']);
        actions.gate!.complete();
        await pending;
        expect(c.busy, isFalse);
      },
    );

    test('Shuffle calls LibraryActions.shuffle', () async {
      final c = controls(const ArtistScope(artistId: 4));
      await c.shuffle();
      expect(actions.calls, ['shuffle artist(4)']);
      expect(c.busy, isFalse);
    });

    test('a second Play or Shuffle while busy submits nothing', () async {
      final c = controls();
      actions.gate = Completer<void>();
      final first = c.play();
      await c.play();
      await c.shuffle();
      await c.retry();
      expect(actions.calls, ['play album(1,2)']);
      actions.gate!.complete();
      await first;
      await c.shuffle();
      expect(actions.calls, [
        'play album(1,2)',
        'shuffle album(1,2)',
      ], reason: 'a submit after the first settles is accepted');
    });

    test('busy clears after a Failed outcome', () async {
      final c = controls();
      actions.next = Failed(StateError('boom'));
      await c.play();
      expect(c.busy, isFalse);
    });

    test('busy clears when the action throws', () async {
      final c = controls();
      actions.error = StateError('membership read failed');
      await c.play();
      expect(c.busy, isFalse);
    });

    test('listeners hear busy start and end', () async {
      final c = controls();
      final seen = <bool>[];
      c.addListener(() => seen.add(c.busy));
      await c.play();
      expect(seen, [true, false]);
    });

    test('two surfaces on the same collection share one controller', () {
      final a = controls(const AlbumScope(artistId: 1, albumId: 2));
      final b = controls(const AlbumScope(artistId: 1, albumId: 2));
      final other = controls(const AlbumScope(artistId: 1, albumId: 3));
      expect(identical(a, b), isTrue);
      expect(identical(a, other), isFalse);
    });

    test('two surfaces on the same collection can not submit twice', () async {
      final a = controls(const AlbumScope(artistId: 1, albumId: 2));
      final b = controls(const AlbumScope(artistId: 1, albumId: 2));
      actions.gate = Completer<void>();
      final first = a.play();
      await b.shuffle();
      expect(actions.calls, ['play album(1,2)']);
      actions.gate!.complete();
      await first;
    });

    test('disposing the page mid-request is safe', () async {
      final c = controls();
      var notified = 0;
      c.addListener(() => notified++);
      actions.gate = Completer<void>();
      final pending = c.play();
      expect(notified, 1);
      container.dispose();
      container = ProviderContainer();
      actions.next = const RejectedEmpty();
      actions.gate!.complete();
      await expectLater(pending, completes);
      expect(notified, 1, reason: 'no notification after dispose');
    });
  });

  group('outcome to message', () {
    const failedCopy = "Couldn't start playback.";
    // Retry is offered only where trying again can help,
    // which is a real failure; the two rejections give the same answer again.
    final cases = <(String, PlaybackOutcome, String?, bool)>[
      ('Accepted', const Accepted(3), null, false),
      ('Superseded', const Superseded(), null, false),
      (
        'RejectedEmpty',
        const RejectedEmpty(),
        'Nothing to play here right now.',
        false,
      ),
      (
        'RejectedUnplayableOffline',
        const RejectedUnplayableOffline(isOffline: true),
        'Nothing here plays offline.',
        false,
      ),
      ('Failed', Failed(StateError('x')), failedCopy, true),
    ];
    for (final (label, outcome, copy, retry) in cases) {
      test('$label → ${copy ?? 'no message'}, '
          '${retry ? 'with' : 'without'} Retry', () async {
        final c = controls();
        actions.next = outcome;
        await c.play();
        expect(c.message, copy);
        expect(c.canRetry, retry);
      });
    }

    test('a thrown error reads as a failure', () async {
      final c = controls();
      actions.error = StateError('membership read failed');
      await c.shuffle();
      expect(c.message, failedCopy);
      expect(c.canRetry, isTrue);
    });

    test('a new action clears the old message when it starts', () async {
      final c = controls();
      actions.next = const RejectedEmpty();
      await c.play();
      expect(c.message, isNotNull);
      actions.next = const Accepted(4);
      actions.gate = Completer<void>();
      final pending = c.play();
      expect(c.message, isNull);
      actions.gate!.complete();
      await pending;
      expect(c.message, isNull);
      expect(c.canRetry, isFalse);
    });
  });

  group('retry', () {
    test(
      'Retry re-runs the action that failed (Shuffle stays Shuffle)',
      () async {
        final c = controls();
        actions.next = Failed(StateError('x'));
        await c.shuffle();
        actions.next = const Accepted(5);
        await c.retry();
        expect(actions.calls, ['shuffle album(1,2)', 'shuffle album(1,2)']);
        expect(c.message, isNull);
        expect(c.canRetry, isFalse);
      },
    );

    // A retry cannot change these two answers.
    for (final outcome in const <PlaybackOutcome>[
      RejectedUnplayableOffline(isOffline: true),
      RejectedEmpty(),
    ]) {
      test(
        'after $outcome there is nothing to retry: retry submits nothing',
        () async {
          final c = controls();
          actions.next = outcome;
          await c.play();
          expect(c.message, isNotNull, reason: 'the explanation stays');
          expect(c.canRetry, isFalse);
          await c.retry();
          expect(actions.calls, ['play album(1,2)']);
        },
      );
    }

    test('a rejection after a failure leaves nothing to retry', () async {
      final c = controls();
      actions.next = Failed(StateError('x'));
      await c.shuffle();
      expect(c.canRetry, isTrue);
      actions.next = const RejectedEmpty();
      await c.play();
      expect(c.canRetry, isFalse);
      await c.retry();
      expect(actions.calls, ['shuffle album(1,2)', 'play album(1,2)']);
    });

    test('Retry with nothing to retry submits nothing', () async {
      final c = controls();
      await c.retry();
      await c.play(); // accepted: nothing to retry afterwards either
      await c.retry();
      expect(actions.calls, ['play album(1,2)']);
    });
  });
}
