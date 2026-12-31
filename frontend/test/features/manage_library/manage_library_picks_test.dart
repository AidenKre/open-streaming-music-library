// The tracks picked on the Manage library page, and their totals.
import 'dart:async';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/app/navigation.dart';
import 'package:frontend/models/dto/library_tools_dtos.dart';
import 'package:frontend/models/library_sort.dart';
import 'package:frontend/services/deletion/delete_job.dart';

import '../../helpers/run_async_until.dart';
import '../../helpers/short_timers.dart';
import 'manage_library_harness.dart';

void main() {
  _pickTests();
  _totalTests();
  _deletionTests();
  _reviewTests();
  _pageTests();
  _manyStepsTest();
}

void _pickTests() => group('a pick', () {
  test(
    'outlives paging, another order and a search, and keeps the revision it '
    'was made at after a later sync',
    withoutShortWaits(() async {
      final h = await ManageLibraryHarness.create(hasMany: true);
      await h.open();
      h.pick(['d', 'b']);
      h.commands.loadMore();
      await h.shows((state) => state.rows.length == 100);
      h.commands.chooseSort(LibrarySort.dateAdded);
      await h.shows(
        (state) => state.sort == LibrarySort.dateAdded && state.rows.isNotEmpty,
      );
      await h.search('cedar', ['Cedar']);

      await h.syncFile('b', revision: 8, size: 2500);
      final state = await h.shows(
        (state) => state.rows.singleOrNull?.serverBytes == 2500,
      );

      expect(state.pickedIds, {'d', 'b'});
      h.commands.pressReviewDeletion();
      expect(h.requested, [('d', 7), ('b', 3)]);
    }),
  );

  test(
    'is taken back by a second tap, all of them by Clear, and a track that is '
    'not in the list is not picked',
    withoutShortWaits(() async {
      final h = await ManageLibraryHarness.create();
      await h.open();
      h.pick(['d', 'c', 'nobody', 'd']);
      expect((await h.shows((state) => state.pickedCount > 0)).pickedIds, {
        'c',
      });

      h.commands.clearSelection();
      final none = await h.shows((state) => state.pickedCount == 0);
      expect(none.canReviewDeletion, isFalse);
      h.commands.pressReviewDeletion();
      expect(h.destinations, isEmpty);
    }),
  );

  test(
    'of a track that a sync removed is gone, the others stay',
    withoutShortWaits(() async {
      final h = await ManageLibraryHarness.create();
      await h.open();
      h.pick(['d', 'a']);
      await h.shows((state) => state.pickedBytes == 5000);

      await h.removeFromLibrary(['d', 'b']);

      final state = await h.shows((state) => state.pickedCount == 1);
      expect(state.pickedIds, {'a'});
      expect(state.pickedBytes, 1000);
      expect(state.pickedLength, const Duration(seconds: 200));
    }),
  );
});

void _totalTests() => group('the totals', () {
  test(
    'count a pick that is on no loaded page, as the library has it now',
    withoutShortWaits(() async {
      final h = await ManageLibraryHarness.create(hasMany: true);
      await h.open();
      await h.search('zither', ['Zither']);
      h.pick(['a']);
      h.commands.clearSearchText();
      final whole = await h.shows((state) => state.rows.length == 50);
      expect(whole.titles, isNot(contains('Zither')));

      h.pick(['d']);
      final picked = await h.shows((state) => state.pickedCount == 2);
      expect(picked.pickedBytes, 5000);
      expect(picked.pickedLength, const Duration(seconds: 261));

      await h.syncFile('a', revision: 10, size: 1500);
      await h.shows((state) => state.pickedBytes == 5500);
    }),
  );

  test(
    'are left out while a size or a length among them is not known',
    withoutShortWaits(() async {
      final h = await ManageLibraryHarness.create();
      await h.open();
      Future<(int?, Duration?)> totalsOf(List<String> uuids) async {
        h.commands.clearSelection();
        h.pick(uuids);
        final state = await h.shows(
          (state) => state.pickedIds.containsAll(uuids),
        );
        return (state.pickedBytes, state.pickedLength);
      }

      expect(await totalsOf(['d', 'c']), (
        null,
        const Duration(milliseconds: 181500),
      ));
      expect(await totalsOf(['a', 'b']), (3000, null));
      await h.syncFile('c', revision: 6, size: 700);
      await h.shows((state) => state.rows[1].serverBytes == 700);
      expect((await totalsOf(['d', 'c'])).$1, 4700);
    }),
  );
});

void _deletionTests() => group('a deletion', () {
  test(
    'that was handed over takes its tracks out of the picks, once',
    withoutShortWaits(() async {
      final h = await ManageLibraryHarness.create();
      final answer = Completer<void>();
      final accept = h.deletions.api.onCreateJob;
      h.deletions.api.onCreateJob = (body) async {
        await answer.future;
        return accept(body);
      };
      await h.open();
      h.pick(['d', 'a']);
      final sheet = await h.openReview();
      h.pick(['b']);
      sheet
        ..typeNumber('2')
        ..pressDelete();
      await h.reviewEnds();
      await h.shows((state) => state.pickedIds.length == 1);
      expect(h.state.pickedIds, {'b'});

      // Another deletion begins while the server has not answered the first,
      // of which a track is picked anew.
      h.pick(['d']);
      await h.deletions.submitAll([('c', 5)]);
      expect(h.deletions.job('op-1')!.phase, DeleteJobPhase.submitting);
      await h.container.pump();
      expect(h.state.pickedIds, {'b', 'd'});

      answer.complete();
      await h.deletions.settlePass();
      expect(h.deletions.job('op-1')!.phase, DeleteJobPhase.accepted);
      await h.container.pump();
      expect(h.state.pickedIds, {'b', 'd'});
    }),
  );

  test(
    'that was cancelled in the sheet, or could not be sent, leaves them',
    withoutShortWaits(() async {
      final h = await ManageLibraryHarness.create();
      await h.open();
      h.pick(['d', 'a']);
      (await h.openReview()).pressCancel();
      expect((await h.reviewEnds()).isOpen, isFalse);
      await h.container.pump();
      expect(h.state.pickedIds, {'d', 'a'});

      h.commands.tapRow('a');
      final sheet = await h.openReview();
      h.deletions.offline = true;
      sheet.pressDelete();
      expect((await h.reviewEnds()).isOpen, isTrue);
      await h.container.pump();
      expect(h.state.pickedIds, {'d'});
    }),
  );

  test(
    'from before that is opened from the history leaves them',
    withoutShortWaits(() async {
      final h = await ManageLibraryHarness.create();
      await h.open();
      h.pick(['d']);
      h.deletions.api.serverJobs['old'] = deletionJobJson('old', [
        deletionItemJson('d', status: 'busy'),
      ], status: 'failed');

      h.deletions.manager.follow('old');
      await h.deletions.settlePass();

      expect(h.deletions.job('old'), isNotNull);
      await h.container.pump();
      expect(h.state.pickedIds, {'d'});
    }),
  );
});

void _reviewTests() => group('in the review', () {
  test(
    'a track that is taken out is no longer picked, nor in the next review',
    withoutShortWaits(() async {
      final h = await ManageLibraryHarness.create();
      await h.open();
      h.pick(['d', 'c', 'a']);
      (await h.openReview())
        ..pressRemove('c')
        ..pressCancel();

      final state = await h.shows((state) => state.pickedCount == 2);
      expect(state.pickedIds, {'d', 'a'});
      expect(state.pickedBytes, 5000);
      h.commands.pressReviewDeletion();
      expect(h.requested, [('d', 7), ('a', 9)]);

      final next = h.request;
      h.commands.pressReviewDeletion();
      expect(h.request, next, reason: 'a second press asks for the same');
    }),
  );

  test(
    'the last track that is taken out leaves nothing picked',
    withoutShortWaits(() async {
      final h = await ManageLibraryHarness.create();
      await h.open();
      h.pick(['d', 'b']);
      (await h.openReview())
        ..pressRemove('d')
        ..pressRemove('b');

      expect((await h.reviewEnds()).isOpen, isFalse);
      final state = await h.shows((state) => state.pickedCount == 0);
      expect(state.canReviewDeletion, isFalse);
    }),
  );

  test(
    'a track that is refreshed is not reported as changed in the next one',
    withoutShortWaits(() async {
      final h = await ManageLibraryHarness.create();
      h.deletions.api.onPreview = (targets) async =>
          DeletionPreviewDto.fromJson({
            'targets': [
              for (final DeletionTargetDto(:uuidId, :baseRevision) in targets)
                previewTargetJson(
                  uuidId,
                  baseRevision,
                  revision: uuidId == 'c' ? 8 : null,
                ),
            ],
          });
      await h.open();
      h.pick(['d', 'c']);
      List<bool> changed() => [
        for (final track in h.reviewState.tracks) track.offersRefresh,
      ];
      final sheet = await h.openReview();
      expect(changed(), [false, true]);
      sheet
        ..pressRefresh('c')
        ..pressCancel();

      await h.openReview();
      expect(h.requested, [('d', 7), ('c', 8)]);
      expect(changed(), [false, false]);
    }),
  );

  test(
    'a change does not pick a track again that has left the library',
    withoutShortWaits(() async {
      final h = await ManageLibraryHarness.create();
      await h.open();
      h.pick(['d', 'c', 'a']);
      final sheet = await h.openReview();
      await h.removeFromLibrary(['d']);
      await h.shows((state) => state.pickedCount == 2);

      sheet.pressRemove('c');

      final state = await h.shows((state) => state.pickedCount == 1);
      expect(state.pickedIds, {'a'});
      expect(state.pickedBytes, 1000);
    }),
  );

  test(
    'a change reaches the page while that is open, and is safe after it',
    withoutShortWaits(() async {
      final h = await ManageLibraryHarness.create();
      await h.open();
      h.pick(['d', 'c', 'a']);
      final sheet = await h.openReview();
      sheet.pressRemove('c');
      expect((await h.shows((state) => state.pickedCount == 2)).pickedIds, {
        'd',
        'a',
      });

      h.hidePage();
      h.container.read(navigationCommandsProvider).popToRoot(ShellTab.home);
      await h.container.pump();
      sheet.pressRemove('d');

      expect(h.reviewState.count, 1);
      expect((await h.open()).pickedIds, isEmpty);
    }),
  );
});

void _pageTests() => group('while the page', () {
  test(
    'is covered, its picks are kept and follow a deletion; closing it drops '
    'them',
    withoutShortWaits(() async {
      final h = await ManageLibraryHarness.create();
      await h.open();
      h.pick(['d', 'a']);
      h.hidePage();
      await h.container.pump();
      await h.deletions.submitAll([('d', 7)]);
      await h.removeFromLibrary(['c']);

      h.showPage();
      final back = await h.shows((state) => state.rows.length == 3);
      expect(back.pickedIds, {'a'});

      h.hidePage();
      h.container.read(navigationCommandsProvider).popToRoot(ShellTab.home);
      await h.container.pump();
      await turnsUntil(
        () => h.reads.openUuidWatches == 0,
        reason: 'the end of the watch',
      );
      expect((await h.open()).pickedIds, isEmpty);
    }),
  );
});

void _manyStepsTest() => test(
  'after any run of taps, clears, syncs, reviews and deletions the picks are '
  'the tracks tapped since, in their order, at the revisions they had then',
  withoutShortWaits(() async {
    final h = await ManageLibraryHarness.create(hasMany: true);
    await h.open();
    final random = Random(4);
    final library = {
      'd': 7,
      'c': 5,
      'b': 3,
      for (var n = 1; n < 48; n++) 'many-$n': 1,
    };
    final picks = <String, int>{};

    for (var step = 0; step < 60; step++) {
      final uuid = library.keys.elementAt(random.nextInt(library.length));
      switch (random.nextInt(12)) {
        case 0:
          h.commands.clearSelection();
          picks.clear();
        case 1:
          await h.removeFromLibrary([uuid]);
          library.remove(uuid);
          picks.remove(uuid);
          await h.shows((state) => state.rows.every((row) => row.id != uuid));
        case 2:
          await h.syncFile(uuid, revision: library[uuid]! + 1, size: 10 + step);
          library[uuid] = library[uuid]! + 1;
          await h.shows(
            (state) => state.rows.any((row) => row.serverBytes == 10 + step),
          );
        case 3:
          await h.deletions.submitAll([(uuid, library[uuid]!)]);
          await h.deletions.settlePass();
          picks.remove(uuid);
        case 4 when picks.isNotEmpty:
          final out = picks.keys.elementAt(random.nextInt(picks.length));
          h.commands.pressReviewDeletion();
          h.review.pressRemove(out);
          picks.remove(out);
        default:
          h.commands.tapRow(uuid);
          if (picks.remove(uuid) == null) picks[uuid] = library[uuid]!;
      }
      await h.shows(
        (state) =>
            state.pickedIds.length == picks.length &&
            state.pickedIds.containsAll(picks.keys),
      );
    }

    expect(picks, isNotEmpty);
    h.commands.pressReviewDeletion();
    expect(h.requested, [
      for (final MapEntry(:key, :value) in picks.entries) (key, value),
    ]);
  }),
);
