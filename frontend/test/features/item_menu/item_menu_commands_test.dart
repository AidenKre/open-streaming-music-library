import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/item_menu/item_menu_viewmodel.dart';
import 'package:frontend/models/app/confirm_prompt.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/destination_payloads.dart';
import 'package:frontend/models/app/effects_queue.dart';
import 'package:frontend/models/app/toast_message.dart';
import 'package:frontend/playback/playback_requests.dart' hide Failed;
import 'package:frontend/services/download/download_queue.dart';

import '../../helpers/download_job.dart';
import '../../helpers/library_harness.dart' show conversionOf;
import '../../helpers/queued_toasts.dart';
import '../../helpers/run_async_until.dart';
import '../../repositories/catalog_seed.dart';
import 'item_menu_harness.dart';

const _air = LibraryItemSubject(air);
const _ann = LibraryItemSubject(ann);

typedef _SubjectOf = FutureOr<ItemMenuSubject> Function(ItemMenuHarness h);

/// Runs [trigger] and waits until [count] toasts are queued.
Future<List<ToastMessage>> _toasts(
  ItemMenuHarness h,
  FutureOr<void> Function() trigger, {
  int count = 1,
}) async {
  await waitForEmission<List<QueuedEffect>>(
    subscribe: (onValue) => h.container
        .listen(effectsQueueProvider, (_, queued) => onValue(queued))
        .close,
    matches: (queued) => queued.length == count,
    trigger: trigger,
  );
  return queuedToasts(h.container);
}

void main() {
  _callTests();
  _downloadedOnlyTests();
  _destinationTests();
  _refusedPressTests();
  _toastTests();
  _failureTests();
  _questionTests();
  _movedTrackTests();
  _goneMenuTests();
}

void _callTests() {
  group('pressed, it makes one call:', () {
    for (final (name, subjectOf, kind, call)
        in <(String, _SubjectOf, ItemActionKind, String)>[
          for (final (kind, call) in [
            (ItemActionKind.play, 'play album(4,9)'),
            (ItemActionKind.shuffle, 'shuffle album(4,9)'),
            (ItemActionKind.playNext, 'playNext album(4,9)'),
            (ItemActionKind.addToQueue, 'addToQueue album(4,9)'),
            (ItemActionKind.download, 'download album(4,9)'),
          ])
            ('${kind.name} of an album', (_) => _air, kind, call),
          (
            'play of a track',
            (h) => h.song('a4'),
            ItemActionKind.play,
            'play track(a4)',
          ),
          (
            'play next of a queue entry',
            (h) => h.entry(72, 'a4'),
            ItemActionKind.playNext,
            'playNext track(a4)',
          ),
          (
            'cancel conversion',
            (h) {
              h.conversions.put([
                conversionOf('a5', jobId: 6),
                conversionOf('a4', jobId: 5),
              ]);
              return h.song('a4');
            },
            ItemActionKind.cancelConversion,
            'cancel job 5',
          ),
          for (final (kind, call) in [
            (ItemActionKind.downloadAgain, 'download track(a1)'),
            (ItemActionKind.deleteDamagedFile, 'deleteDownloads track(a1)'),
          ])
            (
              kind.name,
              (h) async {
                await h.damage('a1');
                return h.song('a1');
              },
              kind,
              call,
            ),
        ]) {
      test(name, () async {
        final h = await ItemMenuHarness.create();
        await h.press(await subjectOf(h), kind);
        await turnsUntil(() => h.calls.isNotEmpty, reason: call);
        expect(h.calls, [call]);
        expect(h.destinations, isEmpty);
      });
    }

    test('play and remove of the entry that was pressed, where the same track '
        'is queued twice', () async {
      final h = await ItemMenuHarness.create();
      final first = await h.entry(71, 'a4');
      final second = await h.entry(72, 'a4');
      h.container
        ..listen(itemMenuStateProvider(first), (_, _) {})
        ..listen(itemMenuStateProvider(second), (_, _) {});

      await h.press(second, ItemActionKind.play);
      await turnsUntil(() => h.calls.isNotEmpty, reason: 'the jump');
      expect(h.container.read(itemMenuStateProvider(first)).isOpen, isTrue);
      expect(h.container.read(itemMenuStateProvider(second)).isOpen, isFalse);
      await h.press(first, ItemActionKind.removeFromQueue);
      await turnsUntil(() => h.calls.length > 1, reason: 'the removal');
      expect(h.calls, ['skipTo 72', 'remove 71']);
    });
  });
}

void _destinationTests() {
  test('Go to album, Go to artist, Get info and Convert each open their page '
      'and call nothing', () async {
    final h = await ItemMenuHarness.create();
    final track = await h.track('a4');
    final song = LibraryItemSubject(track);
    final entry = QueueEntrySubject(entryId: 72, scope: track);

    for (final (subject, kind) in [
      (song, ItemActionKind.goToAlbum),
      (entry, ItemActionKind.goToArtist),
      (_air, ItemActionKind.goToArtist),
      (entry, ItemActionKind.getInfo),
      (song, ItemActionKind.convert),
    ]) {
      await h.press(subject, kind);
    }
    expect(h.destinations, [
      const OpenAlbum(air),
      const OpenArtist(ann),
      const OpenArtist(ann),
      OpenGetInfo(track),
      OpenConvert(track),
    ]);
    expect(h.calls, isEmpty);
  });

  test('Go to artist of an open album follows the artist a sync gives '
      'it', () async {
    final h = await ItemMenuHarness.create();
    h.container.listen(itemMenuStateProvider(_air), (_, _) {});
    await h.shows(_air, (state) => state.head != null);

    await h.giveAlbumTo(bo, air);
    await h.shows(
      _air,
      (state) => !state.isOpen || state.head!.subtitle!.startsWith('Bo'),
    );
    h.commands(_air).pressAction(ItemActionKind.goToArtist);
    expect(h.destinations, const [OpenArtist(bo)]);
  });
}

void _refusedPressTests() {
  test('an action that is off or not offered does nothing and leaves the menu '
      'open; one pressed twice runs once', () async {
    final h = await ItemMenuHarness.create(offline: true);
    final song = await h.song('a4');
    final menu = h.container.listen(itemMenuStateProvider(song), (_, _) {});
    final commands = h.commands(song)
      ..pressAction(ItemActionKind.play)
      ..pressAction(ItemActionKind.download)
      ..pressAction(ItemActionKind.shuffle)
      ..pressAction(ItemActionKind.removeFromQueue);
    await h.container.pump();
    expect(menu.read().isOpen, isTrue);

    commands
      ..pressAction(ItemActionKind.goToAlbum)
      ..pressAction(ItemActionKind.goToAlbum)
      ..pressAction(ItemActionKind.getInfo);
    await h.container.pump();
    expect(menu.read().isOpen, isFalse);
    expect(h.destinations, const [OpenAlbum(air)]);
    expect(h.calls, isEmpty);
  });
}

void _toastTests() {
  test('Play next says what it added, and its Undo takes that back', () async {
    final h = await ItemMenuHarness.create();
    h.actions.scopeOutcome = Accepted(
      5,
      addition: PlaysNext(PlayNextReceipt(sessionId: 5, itemIds: [81, 83])),
    );
    final toasts = await _toasts(
      h,
      () => h.press(_air, ItemActionKind.playNext),
    );
    expect(toasts.single.message, '2 tracks play next.');
    expect(toasts.single.action!.label, 'Undo');

    toasts.single.action!.onPressed();
    await turnsUntil(() => h.calls.length > 1, reason: 'the undo');
    expect(h.calls, ['playNext album(4,9)', 'undoPlayNext 5 81,83']);
  });

  test('Add to queue says what it added', () async {
    final h = await ItemMenuHarness.create();
    h.actions.scopeOutcome = const Accepted(
      5,
      addition: AddedToQueue(count: 1, title: 'Night Drive'),
    );
    expect(
      await _toasts(h, () => h.press(_ann, ItemActionKind.addToQueue)),
      const [ToastMessage('“Night Drive” added to the queue.')],
    );
  });

  test('a download is told once it is queued, also when the menu has gone by '
      'then', () async {
    final h = await ItemMenuHarness.create();
    final queued = Completer<void>();
    h.actions.downloadGate = queued.future;
    await h.press(_air, ItemActionKind.download);
    expect(h.container.exists(itemMenuStateProvider(_air)), isFalse);
    expect(queuedToasts(h.container), isEmpty);

    expect(await _toasts(h, queued.complete), const [
      ToastMessage('Downloads queued.'),
    ]);
  });
}

void _failureTests() {
  group('what did not go through is told:', () {
    for (final (name, subjectOf, kind, message)
        in <(String, _SubjectOf, ItemActionKind, String)>[
          (
            'a download',
            (h) => h.song('a4'),
            ItemActionKind.download,
            "Couldn't queue the download.",
          ),
          (
            'a download again',
            (h) async {
              await h.damage('a1');
              return h.song('a1');
            },
            ItemActionKind.downloadAgain,
            "Couldn't queue re-download.",
          ),
          (
            'a removal',
            (h) => h.entry(72, 'a4'),
            ItemActionKind.removeFromQueue,
            "Couldn't remove the track from the queue.",
          ),
          (
            'a cancel',
            (h) {
              h.conversions.put([conversionOf('a4', jobId: 5)]);
              return h.song('a4');
            },
            ItemActionKind.cancelConversion,
            "Couldn't cancel the conversion. Try again.",
          ),
        ]) {
      test(name, () async {
        final h = await ItemMenuHarness.create();
        h.actions.downloadError = StateError('disk');
        h.player.entryError = StateError('disk');
        h.conversions.cancelError = StateError('no answer');
        final subject = await subjectOf(h);
        expect(await _toasts(h, () => h.press(subject, kind)), [
          ToastMessage(message),
        ]);
      });
    }

    test('a refused start, without Try again', () async {
      final h = await ItemMenuHarness.create();
      h.actions.scopeOutcome = const RejectedEmpty();
      expect(
        await _toasts(h, () => h.press(_air, ItemActionKind.shuffle)),
        const [ToastMessage('Nothing to play here right now.')],
      );
    });

    test(
      'a Play of a queue entry while nothing of the queue plays offline',
      () async {
        final h = await ItemMenuHarness.create(offline: true);
        h.player.canPlayEntries = false;
        final entry = await h.entry(72, 'a1');
        expect(
          await _toasts(h, () => h.press(entry, ItemActionKind.play)),
          const [ToastMessage('Nothing here plays offline.')],
        );
      },
    );

    test('a jump to a queue entry, which Try again makes again', () async {
      final h = await ItemMenuHarness.create();
      h.player.entryError = StateError('no engine');
      final entry = await h.entry(72, 'a4');
      final toasts = await _toasts(
        h,
        () => h.press(entry, ItemActionKind.play),
      );
      expect(toasts.single.message, "Couldn't start playback.");
      expect(toasts.single.action!.label, 'Try again');

      await _toasts(h, toasts.single.action!.onPressed, count: 2);
      expect(h.calls, ['skipTo 72', 'skipTo 72']);
    });
  });
}

void _questionTests() {
  test('Delete download asks with the number on the device and deletes nothing '
      'yet', () async {
    final h = await ItemMenuHarness.create();
    for (final (subject, title) in [
      (_air, 'Delete 3 downloads?'),
      (_ann, 'Delete 4 downloads?'),
      (await h.song('a1'), 'Delete 1 download?'),
    ]) {
      expect((await h.question(subject)).title, title);
    }
    expect(h.calls, isEmpty);
  });

  test('it also says how many downloads of the album or the artist it cancels, '
      'those that wait or run', () async {
    final h = await ItemMenuHarness.create();
    await CatalogSeed(
      h.db,
    ).track('of-bo', artistId: 9, albumId: 9, downloaded: true);
    await h.removeDownload('a3');
    h.downloads.put([
      for (var n = 3; n <= 12; n++)
        trackJob(
          'a$n',
          albumId: 9,
          artistId: 4,
          status: n == 3 ? const Active(progress: 0.5) : const Queued(),
        ),
      trackJob('m1', albumId: 7, artistId: 4),
      trackJob('z1', albumId: 4, artistId: 9),
      trackJob('of-bo', albumId: 9, artistId: 9),
      trackJob(
        'a1',
        albumId: 9,
        artistId: 4,
        status: const Completed(sizeBytes: 9),
      ),
    ]);
    const kept =
        'They are removed from this device only. The tracks stay in your '
        'library.';
    for (final (subject, title, unfinished) in [
      (_air, 'Delete 2 downloads?', 10),
      (_ann, 'Delete 3 downloads?', 11),
    ]) {
      final question = await h.question(subject);
      expect(question.title, title);
      expect(
        question.body,
        '$kept $unfinished downloads that have not finished are cancelled too.',
      );
    }
  });

  test('confirmed twice in the menu it deletes once', () async {
    final h = await ItemMenuHarness.create();
    h.container.listen(itemMenuStateProvider(_air), (_, _) {});
    final question = await h.question(_air);

    h.container.read(promptCommandsProvider)
      ..confirm(question)
      ..confirm(question);
    await turnsUntil(() => h.calls.isNotEmpty, reason: 'the delete');
    expect(h.calls, ['deleteDownloads album(4,9)']);
    expect(h.container.read(activePromptProvider), isNull);
  });
}

void _movedTrackTests() {
  test('it counts a download that waits since before its track got another '
      'artist for that artist, and no longer for the first one', () async {
    final h = await ItemMenuHarness.create();
    await h.finishDownload('z1');
    h.downloads.put([
      trackJob('m1', albumId: 7, artistId: 4),
      trackJob('gone', albumId: 7, artistId: 4),
    ]);
    await h.giveAlbumTo(bo, moth);
    expect(
      (await h.question(const LibraryItemSubject(bo))).body,
      endsWith(' 1 download that has not finished is cancelled too.'),
    );
    expect(
      (await h.question(_ann)).body,
      endsWith(' The tracks stay in your library.'),
    );
  });
}

void _goneMenuTests() {
  test('confirmed twice after the menu has gone it deletes once, and a failure '
      'is told', () async {
    final h = await ItemMenuHarness.create();
    h.actions.downloadError = StateError('disk');
    final question = await h.question(_air);
    expect(h.container.exists(itemMenuStateProvider(_air)), isFalse);

    final prompts = h.container.read(promptCommandsProvider);
    final toasts = await _toasts(
      h,
      () => prompts
        ..confirm(question)
        ..confirm(question),
    );
    expect(toasts, const [ToastMessage("Couldn't delete the downloads.")]);
    expect(h.calls, ['deleteDownloads album(4,9)']);
    expect(h.container.read(activePromptProvider), isNull);
  });

  test('the question comes although the menu has gone while the downloads are '
      'counted', () async {
    final h = await ItemMenuHarness.create();
    final gate = Completer<void>();
    h.reads.membersGate = gate.future;
    await h.press(_air, ItemActionKind.deleteDownload);
    expect(h.container.exists(itemMenuStateProvider(_air)), isFalse);

    gate.complete();
    await turnsUntil(
      () => h.container.read(activePromptProvider) != null,
      reason: 'the question',
    );
  });

  test('the question outlives a change of the facts and then the view of the '
      'menu', () async {
    final h = await ItemMenuHarness.create();
    final menu = h.container.listen(itemMenuStateProvider(_air), (_, _) {});
    final question = await h.question(_air);

    h.goOffline();
    await h.shows(
      _air,
      (state) => !state.actions.any((a) => a.kind == ItemActionKind.download),
    );
    menu.close();
    await h.container.pump();
    expect(h.container.exists(itemMenuStateProvider(_air)), isFalse);

    h.container.read(promptCommandsProvider).confirm(question);
    await turnsUntil(() => h.calls.isNotEmpty, reason: 'the delete');
    expect(h.calls, ['deleteDownloads album(4,9)']);
  });

  for (final (name, answer) in <(String, void Function(ItemMenuHarness))>[
    (
      'Cancel',
      (h) => h.container
          .read(promptCommandsProvider)
          .cancel(h.container.read(activePromptProvider)!),
    ),
    (
      'another question in its place',
      (h) => h.container
          .read(promptCommandsProvider)
          .publish(
            ConfirmPrompt(
              title: 'Sign out?',
              body: '',
              confirmLabel: 'Sign out',
              onConfirm: () {},
              onCancel: () {},
            ),
          ),
    ),
  ]) {
    test('$name deletes nothing and lets the menu go', () async {
      final h = await ItemMenuHarness.create();
      final question = await h.question(_air);
      expect(h.container.exists(itemMenuStateProvider(_air)), isFalse);

      answer(h);
      h.container.read(promptCommandsProvider).confirm(question);
      await h.container.pump();
      expect(h.calls, isEmpty);
      expect(h.container.read(activePromptProvider), isNot(same(question)));
      expect(h.container.exists(itemMenuStateProvider(_air)), isFalse);
    });
  }
}

void _downloadedOnlyTests() {
  test('opened in a list of downloads it plays and queues only what is on this '
      'device, and its other actions take the whole item', () async {
    final h = await ItemMenuHarness.create();
    for (final (scope, what, kinds) in [
      (
        air,
        'album(4,9)',
        {
          ItemActionKind.play: 'play',
          ItemActionKind.shuffle: 'shuffle',
          ItemActionKind.playNext: 'playNext',
          ItemActionKind.addToQueue: 'addToQueue',
        },
      ),
      (ann, 'artist(4)', {ItemActionKind.play: 'play'}),
      (await h.track('a1'), 'track(a1)', {ItemActionKind.play: 'play'}),
    ]) {
      final subject = LibraryItemSubject(scope, downloadedOnly: true);
      for (final MapEntry(key: kind, value: call) in kinds.entries) {
        h.actions.calls.clear();
        await h.press(subject, kind);
        await turnsUntil(() => h.calls.isNotEmpty, reason: call);
        expect(h.calls, ['$call $what downloaded']);
      }
    }
    h.actions.calls.clear();
    await h.press(
      const LibraryItemSubject(air, downloadedOnly: true),
      ItemActionKind.download,
    );
    await turnsUntil(() => h.calls.isNotEmpty, reason: 'the download');
    expect(h.calls, ['download album(4,9)']);
  });
}
