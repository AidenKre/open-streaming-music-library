import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/library/library_viewmodel.dart';
import 'package:frontend/models/app/confirm_prompt.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/library_sort.dart';
import 'package:frontend/models/media_kind.dart';
import 'package:frontend/playback/playback_requests.dart';

import '../../helpers/download_job.dart';
import '../../helpers/queued_toasts.dart';
import '../../helpers/run_async_until.dart';
import '../../helpers/short_timers.dart';
import 'library_page_harness.dart';

const _nothingPlays = 'Nothing to play here right now.';

/// The page in select mode, on its artists.
Future<LibraryPageHarness> _selecting({
  Set<String> onDevice = const {'m2'},
}) async {
  final h = await LibraryPageHarness.create(onDevice: onDevice);
  await h.open();
  h.commands.pressSelect();
  return h;
}

extension on LibraryPageHarness {
  /// Picks the rows [names] of [tab], or takes those picks back.
  Future<void> pick(MediaKind tab, List<String> names) async {
    await show(tab);
    for (final name in names) {
      commands.tapRow(id(name));
    }
  }

  Future<LibraryState> showsPicked(int? tracks, {String? delete}) => shows(
    (state) =>
        state.picked.trackCount == tracks &&
        state.deleteDownloadsLabel == delete,
  );

  /// Turns the filter on while something is picked.
  Future<void> filter() async {
    commands.pressDownloaded();
    await shows((state) => state.isDownloadedOnly && state.isRead);
  }

  /// Presses Delete downloads and waits for its question.
  Future<ConfirmPrompt> question() async {
    commands.pressDeleteSelectedDownloads();
    final prompt = await firstState(
      activePromptProvider,
      (prompt) => prompt != null,
      describe: (_) => 'no question',
    );
    return prompt!;
  }
}

void main() {
  _pickTests();
  _orderTests();
  _acceptedTests();
  _refusedTests();
  _busyTests();
  _lateAnswerTests();
  _deleteOfferTests();
  _deleteTests();
  _deleteFailureTests();
  _lifetimeTests();
}

void _pickTests() {
  test(
    'in select mode a tap picks a row on any tab, the picks stay when the tab '
    'changes, and Cancel takes them back',
    withoutShortWaits(() async {
      final h = await _selecting();
      expect(h.state.isSelecting, isTrue);
      await h.pick(MediaKind.artists, ['Bo']);
      await h.pick(MediaKind.albums, ['Moth', 'Air', 'Air']);
      expect(h.state.selectedIds, {'23'});
      await h.pick(MediaKind.tracks, ['Dust', 'Fog']);
      final state = await h.showsPicked(5);
      expect(state.selectedIds, {'m2', 'a1'});
      expect(state.picked.counts, {
        MediaKind.artists: 1,
        MediaKind.albums: 1,
        MediaKind.tracks: 2,
      });
      expect((await h.show(MediaKind.artists)).selectedIds, {'3'});
      expect(h.destinations, isEmpty);
      expect(h.actions.calls, isEmpty);

      h.commands.pressSelect();
      expect(h.state.isSelecting, isFalse);
      expect(h.state.picked.counts, isEmpty);
      expect(h.state.selectedIds, isEmpty);
      h.commands
        ..pressPlaySelected()
        ..tapRow(h.id('Bo'));
      await h.container.pump();
      expect(h.actions.calls, isEmpty);
      expect(h.destinations, hasLength(1));
    }),
  );

  test(
    'the page shows no number of tracks until those of a picked artist are '
    'read',
    withoutShortWaits(() async {
      final h = await _selecting();
      final gate = Completer<void>();
      h.reads.pickedGate = gate.future;
      await h.pick(MediaKind.artists, ['Ann']);
      await h.container.pump();
      expect(h.state.picked.counts, {MediaKind.artists: 1});
      expect(h.state.picked.trackCount, isNull);
      gate.complete();
      await h.showsPicked(2);
      expect(
        {for (final state in h.states) state.picked.trackCount},
        {0, null, 2},
      );
    }),
  );
}

void _orderTests() {
  test(
    'two picks stay through another order and a search text that hides one, '
    'and stand as the shown rows do, the hidden one last',
    withoutShortWaits(() async {
      final h = await _selecting();
      h.actions.scopeOutcome = const RejectedEmpty();
      await h.pick(MediaKind.tracks, ['Glow', 'Dust']);
      await h.run((commands) => commands.pressPlaySelected());
      h.commands.chooseSort(LibrarySort.dateAdded);
      await h.showsRows(['Coral', 'Glow', 'Ember', 'Dust', 'Beam', 'Fog']);
      await h.run((commands) => commands.pressPlaySelected());
      h.commands.submitSearchText('dust');
      await h.showsRows(['Dust']);
      expect(h.state.selectedIds, {'z1', 'm2'});
      expect(h.state.picked.trackCount, 2);
      await h.run((commands) => commands.pressPlaySelected());
      expect(h.actions.calls, [
        'play tracks(m2,z1)',
        'play tracks(z1,m2)',
        'play tracks(m2,z1)',
      ]);
    }),
  );

  test(
    'while a newly chosen order is still read the picks stand as in the one '
    'before',
    withoutShortWaits(() async {
      final h = await _selecting();
      h.actions.scopeOutcome = const RejectedEmpty();
      await h.pick(MediaKind.tracks, ['Glow', 'Dust']);
      final gate = Completer<void>();
      h.reads.listGate = gate.future;
      h.commands.chooseSort(LibrarySort.dateAdded);
      await h.shows((state) => state.status == const LoadingStatus());
      await h.run((commands) => commands.pressPlaySelected());
      gate.complete();
      await h.showsRows(['Coral', 'Glow', 'Ember', 'Dust', 'Beam', 'Fog']);
      await h.run((commands) => commands.pressPlaySelected());
      expect(h.actions.calls, ['play tracks(m2,z1)', 'play tracks(z1,m2)']);
    }),
  );
}

void _acceptedTests() {
  for (final (name, press, call)
      in <(String, void Function(LibraryCommands), String)>[
        ('Play', (commands) => commands.pressPlaySelected(), 'play'),
        (
          'Play next',
          (commands) => commands.pressPlaySelectedNext(),
          'playNext',
        ),
        (
          'Add to queue',
          (commands) => commands.pressAddSelectedToQueue(),
          'addToQueue',
        ),
      ]) {
    test(
      '$name takes the picks of all tabs as one list, each track once, and '
      'ends select mode once it is accepted',
      withoutShortWaits(() async {
        final h = await _selecting();
        await h.pick(MediaKind.tracks, ['Ember', 'Beam']);
        await h.pick(MediaKind.albums, ['Moth', 'Zinc']);
        await h.pick(MediaKind.artists, ['Cy']);
        final gate = Completer<void>();
        h.actions.startGate = gate.future;
        press(h.commands);
        await turnsUntil(() => h.actions.calls.isNotEmpty, reason: name);
        expect(h.actions.calls, ['$call tracks(a1,z1,m2,m1,s2)']);
        expect(h.state.isSelecting, isTrue, reason: 'not accepted yet');
        gate.complete();
        final state = await h.shows((state) => !state.isSelecting);
        expect(state.picked.counts, isEmpty);
        expect(state.selectedIds, isEmpty);
      }),
    );
  }

  test(
    'with the filter on a picked album is its downloaded tracks, and Play next '
    'offers Undo',
    withoutShortWaits(() async {
      final h = await _selecting();
      h.actions.scopeOutcome = Accepted(
        7,
        addition: PlaysNext(PlayNextReceipt(sessionId: 7, itemIds: const [31])),
      );
      await h.pick(MediaKind.tracks, ['Glow']);
      await h.pick(MediaKind.albums, ['Moth']);
      await h.filter();
      await h.showsPicked(2, delete: 'Delete 1 download');
      await h.run((commands) => commands.pressPlaySelectedNext());
      expect(h.actions.calls, ['playNext tracks(m2,z1)']);
      final toast = queuedToasts(h.container).single;
      expect(toast.message, '1 track plays next.');
      toast.action!.onPressed();
      expect(h.actions.calls.last, 'undoPlayNext 7 31');
    }),
  );
}

void _refusedTests() {
  for (final (name, outcome) in const [
    ('refused', RejectedEmpty()),
    ('failed', Failed('no sound')),
  ]) {
    test(
      'after a $name action select mode and the picks stay',
      withoutShortWaits(() async {
        final h = await _selecting();
        h.actions.scopeOutcome = outcome;
        await h.pick(MediaKind.albums, ['Moth']);
        await h.showsPicked(2);
        await h.run((commands) => commands.pressPlaySelected());
        expect(h.toasts, [
          if (outcome is Failed) "Couldn't start playback." else _nothingPlays,
        ]);
        expect(h.state.isSelecting, isTrue);
        expect(h.state.selectedIds, {'23'});
        expect(h.state.picked.trackCount, 2);
      }),
    );
  }

  test(
    'Try again starts the same tracks, and ends select mode unless something '
    'else was picked since',
    withoutShortWaits(() async {
      final h = await _selecting();
      h.actions.scopeOutcome = const Failed('no sound');
      await h.pick(MediaKind.albums, ['Moth']);
      await h.run((commands) => commands.pressPlaySelected());
      final tryAgain = queuedToasts(h.container).single.action!.onPressed;
      h.actions.scopeOutcome = const Accepted(1);
      await h.pick(MediaKind.albums, ['Air']);
      await h.run((_) => tryAgain());
      expect(h.actions.calls, ['play tracks(m2,m1)', 'play tracks(m2,m1)']);
      expect(h.state.selectedIds, {'23', '22'});

      h.actions.scopeOutcome = const Failed('no sound');
      await h.run((commands) => commands.pressPlaySelected());
      h.actions.scopeOutcome = const Accepted(1);
      await h.run((_) => queuedToasts(h.container).last.action!.onPressed());
      expect(h.state.isSelecting, isFalse);
    }),
  );

  test(
    'picks without a track, or that cannot be read, start nothing and stay',
    withoutShortWaits(() async {
      final h = await _selecting();
      await h.pick(MediaKind.albums, ['Zinc']);
      await h.filter();
      await h.showsPicked(0);
      Future<void> play(String toast) async {
        h.commands.pressPlaySelected();
        await turnsUntil(
          () => h.toasts.isNotEmpty && h.toasts.last == toast,
          reason: toast,
        );
      }

      await play(_nothingPlays);
      h.reads.areMembersFailing = true;
      await play("Couldn't start playback.");
      expect(h.actions.calls, isEmpty);
      expect(h.state.selectedIds, {'21'});
    }),
  );
}

void _busyTests() {
  test(
    'pressed twice an action runs once, and no pick changes until its answer',
    withoutShortWaits(() async {
      final h = await _selecting();
      await h.pick(MediaKind.albums, ['Moth']);
      final gate = Completer<void>();
      h.actions
        ..startGate = gate.future
        ..scopeOutcome = const RejectedEmpty();
      h.commands
        ..pressPlaySelected()
        ..pressPlaySelected()
        ..pressPlaySelectedNext()
        ..tapRow(h.id('Air'))
        ..tapRow(h.id('Moth'));
      await turnsUntil(() => h.actions.calls.isNotEmpty, reason: 'the start');
      h.commands.tapRow(h.id('Air'));
      expect(h.state.isBusy, isTrue);
      expect(h.state.selectedIds, {'23'});
      gate.complete();
      await h.shows((state) => !state.isBusy);
      expect(h.actions.calls, ['play tracks(m2,m1)']);
      h.commands.tapRow(h.id('Air'));
      expect(h.state.selectedIds, {'23', '22'});
    }),
  );
}

void _lateAnswerTests() {
  test(
    'an action accepted after Cancel does not end the select mode that was '
    'started since',
    withoutShortWaits(() async {
      final h = await _selecting();
      await h.pick(MediaKind.albums, ['Moth']);
      final gate = Completer<void>();
      h.actions.startGate = gate.future;
      h.commands
        ..pressPlaySelected()
        ..pressSelect();
      expect(h.state.isSelecting, isFalse);
      h.commands.pressSelect();
      await turnsUntil(() => h.actions.calls.isNotEmpty, reason: 'the start');
      gate.complete();
      await h.shows((state) => !state.isBusy);
      expect(h.state.isSelecting, isTrue);
    }),
  );

  test(
    'no question comes for the downloads of picks that were cancelled while '
    'they were read',
    withoutShortWaits(() async {
      final h = await _selecting();
      await h.pick(MediaKind.albums, ['Moth']);
      await h.filter();
      await h.showsPicked(1, delete: 'Delete 1 download');
      final gate = Completer<void>();
      h.reads.membersGate = gate.future;
      h.commands
        ..pressDeleteSelectedDownloads()
        ..pressSelect();
      expect(h.state.isBusy, isTrue);
      gate.complete();
      await h.shows((state) => !state.isBusy);
      await h.container.pump();
      expect(h.container.read(activePromptProvider), isNull);
    }),
  );
}

void _deleteOfferTests() {
  test(
    'Delete downloads is offered only with the filter on, with the number of '
    'finished downloads, which follows them',
    withoutShortWaits(() async {
      final h = await _selecting(onDevice: {'m2', 'z1'});
      await h.pick(MediaKind.tracks, ['Dust', 'Ember']);
      await h.pick(MediaKind.albums, ['Moth', 'Zinc']);
      await h.showsPicked(3);
      h.commands.pressDeleteSelectedDownloads();
      await h.container.pump();
      expect(h.state.isBusy, isFalse);

      await h.filter();
      await h.showsPicked(3, delete: 'Delete 2 downloads');
      h.downloads.put([trackJob('m1', albumId: 23, artistId: 4)]);
      await h.container.pump();
      expect(h.state.deleteDownloadsLabel, 'Delete 2 downloads');
      await h.finishDownload('m1');
      await h.showsPicked(3, delete: 'Delete 3 downloads');
      await h.removeDownload('z1');
      await h.removeDownload('m1');
      await h.showsPicked(2, delete: 'Delete 1 download');
      await h.removeDownload('m2');
      await h.showsPicked(2);
      h.commands.pressDownloaded();
      await h.showsPicked(3);
    }),
  );
}

void _deleteTests() {
  test(
    'Delete downloads asks with the exact number; Cancel deletes nothing, and '
    'Delete deletes those and ends select mode',
    withoutShortWaits(() async {
      final h = await _selecting(onDevice: {'m2', 'z1'});
      await h.pick(MediaKind.tracks, ['Fog', 'Dust']);
      await h.pick(MediaKind.artists, ['Bo', 'Ann']);
      await h.filter();
      await h.showsPicked(3, delete: 'Delete 2 downloads');
      final prompts = h.container.read(promptCommandsProvider);

      final cancelled = await h.question();
      expect(cancelled.title, 'Delete 2 downloads?');
      prompts.cancel(cancelled);
      await h.container.pump();
      expect(h.actions.calls, isEmpty);
      expect(h.state.isSelecting, isTrue);
      expect(h.state.selectedIds, {'3', '4'});

      // What waits for a track that is on the device goes with it.
      h.downloads.put([
        trackJob('m2', albumId: 23, artistId: 4),
        trackJob('m1', albumId: 23, artistId: 4),
      ]);
      final confirmed = await h.question();
      expect(
        confirmed.body,
        endsWith(' 1 download that has not finished is cancelled too.'),
      );
      prompts.confirm(confirmed);
      await h.shows((state) => !state.isSelecting);
      expect(h.actions.calls, ['deleteDownloads tracks(m2,z1)']);
      expect(h.state.picked.counts, isEmpty);
      expect(h.toasts, isEmpty);
    }),
  );
}

void _deleteFailureTests() {
  test(
    'when the downloads cannot be read or deleted that is told and the picks '
    'stay',
    withoutShortWaits(() async {
      final h = await _selecting();
      await h.pick(MediaKind.artists, ['Ann']);
      await h.filter();
      await h.showsPicked(1, delete: 'Delete 1 download');
      const failed = "Couldn't delete the downloads.";

      h.reads.areMembersFailing = true;
      h.commands.pressDeleteSelectedDownloads();
      await turnsUntil(() => h.toasts.isNotEmpty, reason: 'the first failure');
      expect(h.toasts, [failed]);
      expect(h.container.read(activePromptProvider), isNull);

      h.reads.areMembersFailing = false;
      h.actions.downloadError = StateError('disk');
      h.container.read(promptCommandsProvider).confirm(await h.question());
      await turnsUntil(() => h.toasts.length == 2, reason: 'the second one');
      expect(h.toasts, [failed, failed]);
      expect(h.state.selectedIds, {'4'});
      expect(h.state.isSelecting, isTrue);
    }),
  );
}

void _lifetimeTests() {
  test(
    'while another page is shown the picks stay but are not read again, until '
    'the page is back',
    withoutShortWaits(() async {
      final h = await _selecting();
      await h.pick(MediaKind.artists, ['Ann']);
      await h.filter();
      await h.showsPicked(1, delete: 'Delete 1 download');
      h.leave();
      await h.container.pump();
      final answers = h.reads.pickAnswers;
      await h.finishDownload('m1');
      expect(await h.track('m1'), isNotNull);
      await pumpEventQueue();
      expect(h.reads.pickAnswers, answers);

      h.listen();
      await h.showsPicked(2, delete: 'Delete 2 downloads');
      expect(h.state.selectedIds, {'4'});
    }),
  );

  test(
    'the end of the session ends the reading of the picks, and an answer after '
    'it changes nothing',
    withoutShortWaits(() async {
      final h = await _selecting();
      await h.pick(MediaKind.albums, ['Moth']);
      await h.showsPicked(2);
      expect(h.reads.openPicks, 1);
      final gate = Completer<void>();
      h.actions.startGate = gate.future;
      h.commands.pressPlaySelected();
      await turnsUntil(() => h.actions.calls.isNotEmpty, reason: 'the start');
      final last = h.states.length;
      h.container.dispose();
      gate.complete();
      await turnsUntil(() => h.reads.openPicks == 0, reason: 'the end');
      expect(h.states, hasLength(last));
    }),
  );
}
