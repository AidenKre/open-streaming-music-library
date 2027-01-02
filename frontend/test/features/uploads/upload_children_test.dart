import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/app/navigation.dart';
import 'package:frontend/models/dto/upload_dtos.dart' show UploadItemPage;
import 'package:frontend/services/app_lifecycle_service.dart';

import '../../helpers/run_async_until.dart';
import 'upload_children_harness.dart';

void main() {
  _outOfViewTests();
  _pagingTests();
  _failureTests();
  _goneTests();
  _readAgainTests();
  _overlapTests();
  _closedPageTests();
  _reviewTests();
  _shownAgainTests();
}

const _failed = "Couldn't load the files in this archive.";
const _nextFailed = "Couldn't load more files.";
const _gone =
    'The server no longer keeps the list of files from this archive. Check '
    'your library for the files it imported.';

/// An open page whose server answers as [answer] says.
UploadChildrenHarness _open(UploadItemPage Function(String? after) answer) =>
    UploadChildrenHarness()
      ..answer = answer
      ..open();

/// The page with every file of [threePages] listed.
Future<UploadChildrenHarness> _openWhole() async {
  final h = _open(threePages);
  await h.showsFiles();
  for (final count in [2, 3]) {
    h.commands.loadMore();
    await h.shows((state) => state.files.length == count);
  }
  return h;
}

Never _refuse(String? after) => throw broken;

Never _forget(String? after) => throw forgotten;

void _pagingTests() {
  test('the files come a page at a time in the order of the archive, and are '
      'counted once all are listed', () async {
    final h = _open(threePages);
    expect(h.state.status, const LoadingStatus());
    expect(h.state.files, isEmpty);
    expect(h.state.nextPage, isNull);
    final first = await h.shows(
      (state) => state.status is ReadyStatus && state.archiveName != null,
    );
    expect(first.archiveName, 'Jazz.zip');
    expect(first.files, const [
      UploadChildEntry(
        id: 'c',
        name: 'c.flac',
        state: .reviewReady,
        statusText: 'Ready for review',
        detailText: null,
        needsAttention: false,
        offersReview: true,
      ),
    ]);
    expect((first.nextPage, first.countsText), (const LoadingStatus(), null));
    expect(h.reads, [null]);

    h.commands
      ..loadMore()
      ..loadMore();
    final second = await h.shows((state) => state.files.length == 2);
    expect(
      second.files.last,
      const UploadChildEntry(
        id: 'b',
        name: 'b.flac',
        state: .failed,
        statusText: 'Failed',
        detailText: "The server couldn't check this file in time.",
        needsAttention: true,
        offersReview: false,
      ),
    );
    expect((second.nextPage, second.countsText), (const LoadingStatus(), null));

    h.commands.loadMore();
    final last = await h.shows((state) => state.files.length == 3);
    expect(h.ids, ['c', 'b', 'a']);
    expect(last.nextPage, isNull);
    expect(last.countsText, '2 valid · 1 failed · 2 other files ignored');
    h.commands.loadMore();
    await h.container.pump();
    expect(h.reads, [null, 'k1', 'k2']);
  });

  test('the pages of two archives that are open at once each keep their own '
      'files', () async {
    final h = _open(
      (_) => page([
        archive(),
        file('mine'),
        archive(id: 'other'),
        file('theirs', parent: 'other'),
      ]),
    )..open(otherZipPage);
    final other = await h.shows(
      (state) => state.status is ReadyStatus,
      page: otherZipPage,
    );
    await h.showsFiles();
    expect([for (final file in other.files) file.id], ['theirs']);
    expect(h.ids, ['mine']);
  });
}

void _failureTests() {
  test('files that could not be read are read again on Try again, which is off '
      'while the server cannot be used', () async {
    final h = _open(_refuse);
    final failed = await h.showsError(_failed);
    expect(failed.status, const ErrorStatus(message: _failed, canRetry: true));
    h.isPaused = true;
    await h.container.pump();
    expect(
      h.state.status,
      const ErrorStatus(
        message: _failed,
        reason: "Can't reach your server right now.",
        canRetry: false,
      ),
    );
    h.commands.pressTryAgain();
    expect(h.reads, hasLength(1));

    h
      ..isPaused = false
      ..answer = threePages;
    await h.container.pump();
    h.commands
      ..pressTryAgain()
      ..pressTryAgain();
    expect(h.state.status, const LoadingStatus());
    await h.showsFiles();
    expect(h.reads, [null, null]);
  });

  test('a next page that could not be read keeps the files, and is read again '
      'on Try again only', () async {
    final h = _open(threePages);
    await h.showsFiles();
    h
      ..answer = _refuse
      ..commands.loadMore();
    final failed = await h.shows((state) => state.nextPage is ErrorStatus);
    expect(
      failed.nextPage,
      const ErrorStatus(message: _nextFailed, canRetry: true),
    );
    expect(failed.status, const ReadyStatus());
    expect(h.ids, ['c']);
    h
      ..answer = threePages
      ..commands.loadMore();
    await h.container.pump();
    expect(h.reads, [null, 'k1']);

    h.commands.pressTryAgain();
    expect(h.state.nextPage, const LoadingStatus());
    await h.shows((state) => state.files.length == 2);
    expect(h.reads, [null, 'k1', 'k1']);
  });
}

void _goneTests() {
  test('an archive the server no longer keeps says so, without Try '
      'again', () async {
    final h = _open(_forget);
    final gone = await h.showsError(_gone);
    expect(gone.status, const ErrorStatus(message: _gone, canRetry: false));
    h.commands
      ..pressTryAgain()
      ..loadMore();
    h.review();
    await h.container.pump();
    expect(h.reads, [null]);
  });

  test('an archive that went while its files were listed shows them no '
      'longer, at its next page and after a review, and is not read '
      'again', () async {
    for (final readOn in [
      (UploadChildrenHarness h) => h.commands.loadMore(),
      (UploadChildrenHarness h) => h.review(),
    ]) {
      final h = _open(
        (_) => page([archive(), file('c', state: 'validating')], next: 'k1'),
      );
      await h.showsFiles();
      h.answer = _forget;
      readOn(h);
      final gone = await h.showsError(_gone);
      expect(gone.files, isEmpty);
      expect(gone.nextPage, isNull);
      expect(h.timers.active, isEmpty);
    }
  });
}

void _readAgainTests() {
  test('after a review the files are read again as far as they were '
      'listed', () async {
    final h = _open(threePages);
    await h.showsFiles();
    h.commands.loadMore();
    await h.shows((state) => state.files.length == 2);
    h.answer = (after) => after == null
        ? page([archive(), file('c', state: 'imported')], next: 'k1')
        : threePages(after);
    h.review();
    expect(h.ids, ['c', 'b']);
    final after = await h.shows(
      (state) => state.files.first.statusText == 'Imported',
    );
    expect(after.files, hasLength(2));
    expect(h.reads, [null, 'k1', null, 'k1']);
  });

  test('a read after a review that fails keeps the files', () async {
    final h = await _openWhole();
    final before = h.state;
    h
      ..answer = _refuse
      ..review();
    await h.wasRead(4);
    await h.container.pump();
    expect(h.state, before);
  });

  test('files the server still checks are read again until they are '
      'ready', () async {
    final h = _open((_) => page([archive(), file('c', state: 'validating')]));
    await h.showsFiles();
    h.answer = (_) => page([archive(), file('c')]);
    h.timers.fire();
    final ready = await h.shows((state) => state.files.single.offersReview);
    expect(ready.countsText, '1 valid · 0 failed');
    expect(h.timers.active, isEmpty);
  });
}

void _overlapTests() {
  test('a next page asked for while the files are read again comes '
      'after them', () async {
    final h = _open(threePages);
    await h.showsFiles();
    h
      ..hold()
      ..review()
      ..commands.loadMore();
    await h.wasRead(2);
    h.release();
    await h.shows((state) => state.files.length == 2);
    expect(h.ids, ['c', 'b']);
    expect(h.reads, [null, null, 'k1']);
  });

  test('a next page overtaken by a read after a review is asked for once more, '
      'and its late failure is not told', () async {
    final h = _open(threePages);
    await h.showsFiles();
    final told = <LoadStatus?>[];
    h.container.listen(
      uploadChildrenStateProvider(zipPage),
      (_, state) => told.add(state.nextPage),
    );
    h
      ..hold()
      ..answer = _refuse
      ..commands.loadMore();
    await h.wasRead(2);
    h
      ..answer = threePages
      ..review();
    await h.wasRead(3);
    h.release();
    await h.shows((state) => state.files.length == 2);
    expect(h.ids, ['c', 'b']);
    expect(told.whereType<ErrorStatus>(), isEmpty);
  });

  test('however next pages, reviews and failures follow each other, each file '
      'is listed once and in order', () async {
    UploadItemPage pageOf(String? after) {
      final n = int.parse(after ?? '0');
      return page([
        if (n == 0) archive(),
        file('f${99 - n}'),
      ], next: n == 11 ? null : '${n + 1}');
    }

    final all = [for (var n = 0; n < 12; n++) 'f${99 - n}'];
    final h = _open(pageOf);
    await h.showsFiles();
    // What is done in turn, over and over, each while the last still runs.
    const steps = 'mrmmfmrtrmfrtmt';
    for (var n = 0; n < 90; n++) {
      switch (steps[n % steps.length]) {
        case 'm':
          h.commands.loadMore();
        case 'r':
          h.review();
        case 'f':
          h.answer = _refuse;
        case 't':
          h
            ..answer = pageOf
            ..commands.pressTryAgain();
      }
      await pumpEventQueue(times: n % 3);
      expect(h.ids, all.take(h.ids.length));
    }
    h.answer = pageOf;
    while (h.ids.length < 12) {
      final count = h.ids.length;
      h.commands
        ..pressTryAgain()
        ..loadMore();
      await h.shows((state) => state.files.length > count);
    }
    expect(h.ids, all);
    expect(h.state.nextPage, isNull);
  });
}

void _closedPageTests() {
  test('closing the page ends its reads, also one that is still looking for '
      'the files of the archive', () async {
    final h = _open(
      (after) => page([
        file('x$after', parent: 'another'),
      ], next: after == null ? 'k1' : null),
    )..hold();
    await h.wasRead(1);
    await h.closePages();
    h.release();
    await pumpEventQueue();
    expect(h.reads, [null]);
  });

  test('a closed page does not look again at files that were being '
      'checked', () async {
    final h = _open((_) => page([archive(), file('c', state: 'validating')]));
    await h.showsFiles();
    expect(h.timers.active, hasLength(1));
    await h.closePages();
    expect(h.timers.active, isEmpty);
  });
}

void _reviewTests() {
  test('Review tags opens the review at the file, only for one that is ready '
      'and while the server can be used', () async {
    final h = await _openWhole();
    h.commands
      ..pressReview('b')
      ..pressReview('missing')
      ..pressReview('c');
    final opened = [OpenUploadReview(batchUuid: 'batch', startAt: 'c')];
    expect(h.destinations, opened);
    expect((h.state.canUseServer, h.state.offReason), (true, null));

    h.isPaused = true;
    await h.container.pump();
    h.commands.pressReview('c');
    expect(h.destinations, opened);
    expect(
      (h.state.canUseServer, h.state.offReason),
      (false, "Can't reach your server right now."),
    );
  });
}

void _shownAgainTests() {
  test('a page that is in view again reads its listed files once more, and a '
      'list that failed stays as it is', () async {
    final h = _open((_) => page([archive(), file('c')]));
    await h.showsFiles();
    h.answer = (_) => page([archive(), file('c', state: 'imported')]);
    h.commands.onShownAgain();
    await h.shows((state) => state.files.single.statusText == 'Imported');
    expect(h.reads, [null, null]);

    final failed = _open(_refuse);
    await failed.showsError(_failed);
    failed.commands.onShownAgain();
    await failed.container.pump();
    expect(failed.reads, [null]);
  });
}

void _outOfViewTests() {
  test('a page that is out of view asks nothing about files being checked, and '
      'reads the list again when it is back', () async {
    var checked = 'validating';
    final h = _open((_) => page([archive(), file('c', state: checked)]));
    await h.showsFiles();
    final front = h.container.read(appIsInFrontProvider.notifier);
    final hide = <void Function(), void Function()>{
      () => front.changed(false): () => front.changed(true),
      () => h.navigation.selectTab(.library): () =>
          h.navigation.selectTab(.home),
      () => h.navigation.open(const OpenSettings()): () => h.navigation.close(
        h.container.read(navigationProvider).openPagesOf(.home).last,
      ),
    };

    var reads = 1;
    for (final MapEntry(key: leave, value: comeBack) in hide.entries) {
      leave();
      h.timers.fire();
      await h.container.pump();
      expect(h.reads, hasLength(reads));

      comeBack();
      await h.wasRead(++reads);
      await turnsUntil(
        () => h.timers.active.isNotEmpty,
        reason: 'the next look at the checked file',
      );
    }
    checked = 'imported';
    h.timers.fire();
    await h.shows((state) => state.files.single.statusText == 'Imported');
  });
}
