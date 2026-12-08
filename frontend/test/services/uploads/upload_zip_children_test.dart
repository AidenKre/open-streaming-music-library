// An unpacked ZIP's files, read from every page of the batch's items, in
// the server's stable order, with valid / failed / skipped counts. The
// skipped count is the archive item's own `skipped_members`, listed in the
// same pages; null (or no archive item listed) is unknown and shows
// nothing, never 0.
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/dto/upload_dtos.dart';
import 'package:frontend/services/uploads/upload_zip_children.dart';

import '../../helpers/fake_uploads_api.dart';
import '../../helpers/upload_manager_harness.dart' show ManualTimers;
import '../../helpers/zip_children_load_all.dart';

Map<String, dynamic> _child(
  String uuid,
  String state, {
  String parent = 'zip',
  String? name,
  Map<String, dynamic>? error,
}) => {
  ...itemJson(uuid, state: state, filename: name ?? '$uuid.flac', error: error),
  'parent_item_uuid': parent,
  'member_order_key': name ?? '$uuid.flac',
};

UploadItemPage _page(List<Map<String, dynamic>> items, {String? next}) =>
    UploadItemPage.fromJson({'items': items, 'next_after': next});

void main() {
  late FakeUploadsApi api;
  setUp(() => api = FakeUploadsApi());

  test(
    'reads every page and keeps only this parent\'s children, in order',
    () async {
      final seen = <String?>[];
      api.onListItems = (batch, after) async {
        expect(batch, 'b-1');
        seen.add(after);
        return switch (after) {
          null => _page([
            // Another archive's file, listed before this archive's block.
            _child('x1', 'review_ready', parent: 'other-zip'),
            {...itemJson('zip', state: 'expanded'), 'filename': 'a.zip'},
            _child('c1', 'review_ready', name: 'Disc/01 Intro.flac'),
            _child('c2', 'failed', error: {'code': 'bad_audio'}),
          ], next: 'k1'),
          'k1' => _page([_child('c3', 'validating')], next: 'k2'),
          _ => _page([_child('c4', 'imported'), _child('c5', 'cancelled')]),
        };
      };
      final result = await UploadZipChildren(api).loadAll('b-1', 'zip');
      expect(seen, [null, 'k1', 'k2']);
      expect(
        [for (final c in result.children) c.itemUuid],
        ['c1', 'c2', 'c3', 'c4', 'c5'],
      );
      expect(result.children.first.displayName, 'Disc/01 Intro.flac');
      expect(result.valid, 2); // review_ready, imported
      expect(result.failed, 1);
      expect(result.checking, 1);
      expect(result.cancelled, 1);
      expect(result.skipped, isNull);
    },
  );

  // The visible skipped count: counts match the manifest.
  group('U31-FE-UPL-MGR-B-02 skipped count', () {
    Map<String, dynamic> archive(String uuid, Object? skipped) => {
      ...itemJson(uuid, state: 'expanded', filename: '$uuid.zip'),
      'kind': 'zip',
      'skipped_members': skipped,
    };

    test("the archive's skipped count comes from its own item, on whichever "
        'page it is listed', () async {
      api.onListItems = (batch, after) async => switch (after) {
        null => _page([
          archive('other-zip', 7),
          _child('c1', 'review_ready'),
        ], next: 'k1'),
        _ => _page([archive('zip', 2), _child('c2', 'failed')]),
      };
      final result = await UploadZipChildren(api).loadAll('b-1', 'zip');
      expect(result.skipped, 2);
      expect(result.countsText, '1 valid · 1 failed · 2 other files ignored');
      // The archive itself is not one of its files.
      expect([for (final c in result.children) c.itemUuid], ['c1', 'c2']);
    });

    test('a known zero is shown as 0 other files ignored', () async {
      api.onListItems = (batch, after) async =>
          _page([archive('zip', 0), _child('c1', 'review_ready')]);
      final result = await UploadZipChildren(api).loadAll('b-1', 'zip');
      expect(result.skipped, 0);
      expect(result.countsText, '1 valid · 0 failed · 0 other files ignored');
    });

    test('unknown stays unknown: a null count or an archive not listed is '
        'null, never 0', () async {
      api.onListItems = (batch, after) async =>
          _page([archive('zip', null), _child('c1', 'review_ready')]);
      expect(
        (await UploadZipChildren(api).loadAll('b-1', 'zip')).skipped,
        isNull,
      );

      api.onListItems = (batch, after) async =>
          _page([archive('other-zip', 3), _child('c1', 'review_ready')]);
      final result = await UploadZipChildren(api).loadAll('b-1', 'zip');
      expect(result.skipped, isNull);
      expect(result.countsText, '1 valid · 0 failed');
    });
  });

  test("an archive's list ends at the last file of its block, without "
      'reading the rest of the batch', () async {
    final seen = <String?>[];
    api.onListItems = (batch, after) async {
      seen.add(after);
      return switch (after) {
        null => _page([
          {...itemJson('zip', state: 'expanded'), 'skipped_members': 0},
          _child('a1', 'review_ready'),
          _child('a2', 'review_ready'),
          {...itemJson('zip-b', state: 'expanded'), 'kind': 'zip'},
          _child('b1', 'validating', parent: 'zip-b'),
        ], next: 'k1'),
        _ => _page([_child('b2', 'validating', parent: 'zip-b')], next: 'k2'),
      };
    };
    final reader = UploadZipChildren(api);
    final first = await reader.open('b-1', 'zip');
    expect(reader.hasMore, isFalse);
    expect(first.countsText, '2 valid · 0 failed · 0 other files ignored');
    await reader.loadMore();
    expect(seen, [null]);
    expect(reader.hasMore, isFalse);
  });

  test('children read through the one status text function', () async {
    api.onListItems = (batch, after) async => _page([
      _child('c1', 'review_ready'),
      _child(
        'c2',
        'failed',
        error: {'code': 'upload_write_failed', 'message': 'disk /srv/x full'},
      ),
    ]);
    final result = await UploadZipChildren(api).loadAll('b-1', 'zip');
    expect(result.children[0].statusText, 'Ready for review');
    expect(result.children[0].needsAttention, isFalse);
    expect(result.children[1].statusText, 'Failed');
    expect(
      result.children[1].detailText,
      'The server could not store the file.',
    );
    expect(result.children[1].needsAttention, isTrue);
  });

  test('a held file says why it is held, as the review does', () async {
    api.onListItems = (batch, after) async => _page([
      {..._child('h1', 'review_ready'), 'hold_reason': 'import_failed'},
      {..._child('h2', 'review_ready'), 'hold_reason': 'needs_tags'},
      _child('h3', 'review_ready'),
    ]);
    final result = await UploadZipChildren(api).loadAll('b-1', 'zip');
    expect(result.children[0].statusText, 'Import failed');
    expect(result.children[1].statusText, 'Missing a title or an artist');
    expect(result.children[2].statusText, 'Ready for review');
  });

  test('which states count as valid', () async {
    api.onListItems = (batch, after) async => _page([
      for (final s in [
        'review_ready',
        'committing',
        'imported',
        'duplicate',
        'duplicate_conflict',
      ])
        _child(s, s),
      _child('e', 'expired'),
      _child('r', 'receiving'),
    ]);
    final result = await UploadZipChildren(api).loadAll('b-1', 'zip');
    expect(result.valid, 5);
    expect(result.cancelled, 1);
    expect(result.checking, 1);
  });

  test(
    'no children (absent manifest) is an empty list, not an error',
    () async {
      final result = await UploadZipChildren(api).loadAll('b-1', 'zip');
      expect(result.children, isEmpty);
      expect(result.valid, 0);
      expect(result.failed, 0);
    },
  );

  test('a failed page reaches the caller', () async {
    api.onListItems = (batch, after) async => throw apiError(500, 'boom');
    await expectLater(
      UploadZipChildren(api).loadAll('b-1', 'zip'),
      throwsA(anything),
    );
  });

  test('counts text', () {
    ZipChildren z({
      int valid = 0,
      int failed = 0,
      int checking = 0,
      int cancelled = 0,
      int? skipped,
    }) => ZipChildren(
      children: const [],
      valid: valid,
      failed: failed,
      checking: checking,
      cancelled: cancelled,
      skipped: skipped,
    );
    expect(
      z(valid: 3, failed: 1, skipped: 2).countsText,
      '3 valid · 1 failed · 2 other files ignored',
    );
    // The word "skipped" belongs to duplicates on the tally line; and one
    // ignored file is singular.
    expect(
      z(valid: 3, failed: 1, skipped: 2).countsText,
      isNot(contains('skipped')),
    );
    expect(
      z(valid: 3, skipped: 1).countsText,
      '3 valid · 0 failed · 1 other file ignored',
    );
    // Unknown skipped: nothing for it; valid and failed always shown.
    expect(z(valid: 3).countsText, '3 valid · 0 failed');
    expect(
      z(valid: 1, checking: 2, cancelled: 1, skipped: 0).countsText,
      '1 valid · 0 failed · 0 other files ignored · 2 still checking · 1 cancelled',
    );
    // Large counts carry their separators, as every count on the page.
    expect(
      z(valid: 12000, failed: 1500, checking: 1000).countsText,
      '12,000 valid · 1,500 failed · 1,000 still checking',
    );
  });

  // A ready child carrying an error code the app does not know is a ready
  // child like the others, as for a top-level row: it offers Review tags,
  // needs no attention, and counts as valid.
  test('a ready child with an error code the app does not know offers '
      'review and counts as valid', () async {
    api.onListItems = (batch, after) async => _page([
      _child(
        'c1',
        'review_ready',
        error: {'code': 'upload_library_links_unsupported'},
      ),
      _child('c2', 'review_ready'),
    ]);
    final result = await UploadZipChildren(api).loadAll('b-1', 'zip');
    final [coded, ready] = result.children;

    expect(coded.offersReviewTags, isTrue);
    expect(coded.needsAttention, isFalse);
    expect(ready.offersReviewTags, isTrue);
    expect(ready.needsAttention, isFalse);
    expect(result.valid, 2);
    expect(result.failed, 0);
  });

  // A file of an archive whose received copy the server lost cannot be sent
  // again (the server refuses to retry a child without its file) and the
  // archive's file list offers neither Retry nor Cancel, so the text names
  // the one step that works: adding the archive again.
  test('a file of the archive the server lost says to add the archive again, '
      'not to try again', () async {
    api.onListItems = (batch, after) async => _page([
      _child(
        'c1',
        'failed',
        error: {'code': 'upload_source_missing', 'retryable': true},
      ),
    ]);
    final result = await UploadZipChildren(api).loadAll('b-1', 'zip');
    expect(result.children.single.statusText, 'Failed');
    expect(
      result.children.single.detailText,
      'The server no longer has this file from the archive. Add the archive '
      'again to upload it.',
    );
    expect(result.children.single.detailText, isNot(contains('Try again')));
    expect(result.children.single.needsAttention, isTrue);
  });

  group('a ZIP of 100,000 files is read a server page at a time', () {
    const pages = 4; // 3 files a page
    late List<String?> asked;
    // Files the server reports imported from now on.
    late Set<String> imported;

    setUp(() {
      asked = [];
      imported = {};
      api.onListItems = (batch, after) async {
        asked.add(after);
        final k = after == null ? 0 : int.parse(after.substring(1));
        return _page([
          if (k == 0)
            {...itemJson('zip', state: 'expanded'), 'filename': 'a.zip'},
          for (var n = 0; n < 3; n++)
            _child(
              'c${k * 3 + n}',
              imported.contains('c${k * 3 + n}') ? 'imported' : 'review_ready',
            ),
        ], next: k + 1 < pages ? 'p${k + 1}' : null);
      };
    });

    // The return from a review reads the list again: the rows a person had
    // paged to stay, each as the server now reports it.
    test('a refresh reads as many pages as were loaded and the list does not '
        'shrink', () async {
      final reader = UploadZipChildren(api);
      await reader.open('b-1', 'zip');
      await reader.loadMore();
      await reader.loadMore();
      expect(reader.snapshot.children[4].offersReviewTags, isTrue);
      imported.add('c4');
      final again = await reader.refresh('b-1', 'zip');
      expect(asked, [null, 'p1', 'p2', null, 'p1', 'p2']);
      expect(again.children, hasLength(9));
      expect(again.children[4].itemUuid, 'c4');
      expect(again.children[4].offersReviewTags, isFalse);
      expect(again.valid, 9);
      expect(reader.snapshot.children, same(again.children));
      expect(reader.hasMore, isTrue);
      await reader.loadMore();
      expect(asked.last, 'p3');
      expect(reader.snapshot.children, hasLength(12));
    });

    test('the list shown does not change until the refresh ends, and a '
        'loadMore asked meanwhile joins it', () async {
      final reader = UploadZipChildren(api);
      await reader.open('b-1', 'zip');
      await reader.loadMore();
      final shown = reader.snapshot.children;
      final held = Completer<void>();
      final reached = Completer<void>();
      final ok = api.onListItems;
      api.onListItems = (batch, after) async {
        if (after == 'p1') {
          reached.complete();
          await held.future;
        }
        return ok(batch, after);
      };
      final refreshing = reader.refresh('b-1', 'zip');
      await reached.future;
      expect(asked, [null, 'p1', null]);
      expect(reader.snapshot.children, same(shown));
      final more = reader.loadMore();
      held.complete();
      await Future.wait([refreshing, more]);
      expect(asked, [null, 'p1', null, 'p1']);
      expect(reader.snapshot.children, hasLength(6));
      expect(reader.snapshot.children, isNot(same(shown)));
    });

    test(
      'a refresh that fails reaches the caller and keeps the list read',
      () async {
        final reader = UploadZipChildren(api);
        await reader.open('b-1', 'zip');
        await reader.loadMore();
        final ok = api.onListItems;
        api.onListItems = (batch, after) async {
          if (after == 'p1') throw StateError('down');
          return ok(batch, after);
        };
        await expectLater(reader.refresh('b-1', 'zip'), throwsStateError);
        expect(reader.snapshot.children, hasLength(6));
        expect(reader.hasMore, isTrue);
        api.onListItems = ok;
        await reader.loadMore();
        expect(reader.snapshot.children, hasLength(9));
      },
    );

    test('opening it reads the first page only', () async {
      final reader = UploadZipChildren(api);
      final first = await reader.open('b-1', 'zip');
      expect(asked, [null]);
      expect(first.children, hasLength(3));
      expect(first.children.first.itemUuid, 'c0');
      expect(reader.hasMore, isTrue);
    });

    test(
      'loadMore reads the next page, and never one nobody scrolled to',
      () async {
        final reader = UploadZipChildren(api);
        await reader.open('b-1', 'zip');
        await reader.loadMore();
        await reader.loadMore();
        expect(asked, [null, 'p1', 'p2']);
        expect(reader.snapshot.children, hasLength(9));
        expect(reader.snapshot.children.last.itemUuid, 'c8');
        expect(reader.hasMore, isTrue);
      },
    );

    test('a loadMore asked while one is running joins it', () async {
      final reader = UploadZipChildren(api);
      await reader.open('b-1', 'zip');
      await Future.wait([reader.loadMore(), reader.loadMore()]);
      expect(asked, [null, 'p1']);
    });

    test(
      'loadMore asked while open runs joins the open and reads nothing more',
      () async {
        final reader = UploadZipChildren(api);
        final held = Completer<void>();
        final ok = api.onListItems;
        api.onListItems = (batch, after) async {
          await held.future;
          return ok(batch, after);
        };
        final opened = reader.open('b-1', 'zip');
        final more = reader.loadMore();
        held.complete();
        await Future.wait([opened, more]);
        expect(asked, [null]);
        expect(reader.snapshot.children, hasLength(3));
        expect(reader.snapshot.valid, 3);
      },
    );

    test(
      'an open that was superseded does not answer with the newer list',
      () async {
        final reader = UploadZipChildren(api);
        final held = Completer<void>();
        final ok = api.onListItems;
        api.onListItems = (batch, after) async {
          if (batch == 'b-a') await held.future;
          return ok(batch, after);
        };
        final older = reader.open('b-a', 'zip');
        final newer = await reader.open('b-b', 'zip');
        held.complete();
        await expectLater(older, throwsA(isA<ListSuperseded>()));
        expect(reader.snapshot.children, hasLength(3));
        expect(reader.snapshot.children, same(newer.children));
        expect(reader.hasMore, isTrue);
      },
    );

    test(
      'the last page ends the list, and loadMore then reads nothing',
      () async {
        final reader = UploadZipChildren(api);
        await reader.open('b-1', 'zip');
        for (var k = 1; k < pages; k++) {
          await reader.loadMore();
        }
        expect(reader.hasMore, isFalse);
        expect(reader.snapshot.children, hasLength(12));
        expect(asked, [null, 'p1', 'p2', 'p3']);
        expect(api.listItemsLimits, [100, 100, 100, 100]);
        await reader.loadMore();
        expect(asked, [null, 'p1', 'p2', 'p3']);
      },
    );

    test(
      'a failed page reaches the caller and the list stays as it was',
      () async {
        final reader = UploadZipChildren(api);
        await reader.open('b-1', 'zip');
        final ok = api.onListItems;
        api.onListItems = (batch, after) async => throw StateError('down');
        await expectLater(reader.loadMore(), throwsStateError);
        expect(reader.snapshot.children, hasLength(3));
        expect(reader.hasMore, isTrue);
        api.onListItems = ok;
        await reader.loadMore();
        expect(reader.snapshot.children, hasLength(6));
      },
    );

    test(
      'opening again starts over; an answer for the older list is dropped',
      () async {
        final reader = UploadZipChildren(api);
        await reader.open('b-1', 'zip');
        final late = Completer<UploadItemPage>();
        final ok = api.onListItems;
        api.onListItems = (batch, after) => late.future;
        final stale = reader.loadMore();
        api.onListItems = ok;
        await reader.open('b-1', 'zip');
        late.complete(_page([_child('stale', 'review_ready')]));
        await stale;
        expect(reader.snapshot.children, hasLength(3));
        expect([
          for (final c in reader.snapshot.children) c.itemUuid,
        ], isNot(contains('stale')));
      },
    );
  });

  // A ZIP's files are checked after the unpack: while any file shown is
  // still being checked, the open list is read again every 5 seconds.
  group('a list with files still being checked is read again', () {
    const gap = Duration(seconds: 5);
    late ManualTimers timers;
    late Map<String, String> states;

    setUp(() {
      timers = ManualTimers();
      states = {'c1': 'validating', 'c2': 'validating'};
      api.onListItems = (batch, after) async =>
          _page([for (final e in states.entries) _child(e.key, e.value)]);
    });

    int reads() => api.listItemsLimits.length;

    test(
      '5 seconds later it shows the files as the server reports them '
      'now, and with none still being checked it is not read again',
      () async {
        final reader = UploadZipChildren(api, timer: timers.call);
        var refreshed = Completer<ZipChildren>();
        final first = await reader.open(
          'b-1',
          'zip',
          onRefreshed: (z) => refreshed.complete(z),
        );
        expect(
          [for (final c in first.children) c.statusText],
          ['Checking', 'Checking'],
        );
        expect(
          [for (final c in first.children) c.offersReviewTags],
          [false, false],
        );
        expect(reads(), 1);
        expect([for (final t in timers.active) t.duration], [gap]);

        states = {'c1': 'review_ready', 'c2': 'validating'};
        timers.fire(gap);
        final second = await refreshed.future;
        expect(reads(), 2);
        expect(
          [for (final c in second.children) c.statusText],
          ['Ready for review', 'Checking'],
        );
        expect(
          [for (final c in second.children) c.offersReviewTags],
          [true, false],
        );
        expect(second.checking, 1);
        expect(reader.snapshot.children, same(second.children));

        refreshed = Completer<ZipChildren>();
        states = {'c1': 'review_ready', 'c2': 'review_ready'};
        expect([for (final t in timers.active) t.duration], [gap]);
        timers.fire(gap);
        final third = await refreshed.future;
        expect(
          [for (final c in third.children) c.offersReviewTags],
          [true, true],
        );
        expect(third.countsText, '2 valid · 0 failed');
        expect(reads(), 3);

        // Nothing is being checked: no further read.
        expect(timers.active, isEmpty);
        timers.fire();
        expect(reads(), 3);
      },
    );

    test('a list whose only unfinished file is being imported is read again '
        'until it is imported, then no more', () async {
      states = {'c1': 'committing', 'c2': 'review_ready'};
      final reader = UploadZipChildren(api, timer: timers.call);
      final refreshed = Completer<ZipChildren>();
      final first = await reader.open(
        'b-1',
        'zip',
        onRefreshed: (z) => refreshed.complete(z),
      );
      expect(
        [for (final c in first.children) c.statusText],
        ['Importing', 'Ready for review'],
      );
      expect([for (final t in timers.active) t.duration], [gap]);

      states = {'c1': 'imported', 'c2': 'review_ready'};
      timers.fire(gap);
      final second = await refreshed.future;
      expect(
        [for (final c in second.children) c.statusText],
        ['Imported', 'Ready for review'],
      );
      expect(reads(), 2);
      expect(second.countsText, '2 valid · 0 failed');
      expect(timers.active, isEmpty);
    });

    test('a list with nothing still being checked is not read again', () async {
      states = {'c1': 'review_ready', 'c2': 'failed'};
      final reader = UploadZipChildren(api, timer: timers.call);
      await reader.open('b-1', 'zip', onRefreshed: (_) => fail('read again'));
      expect(timers.all, isEmpty);
      expect(reads(), 1);
    });

    test('closing the page stops the reads', () async {
      final reader = UploadZipChildren(api, timer: timers.call);
      await reader.open('b-1', 'zip', onRefreshed: (_) => fail('read again'));
      expect(timers.active, hasLength(1));
      // Another archive's page closing changes nothing.
      reader.close('other-zip');
      expect(timers.active, hasLength(1));
      reader.close('zip');
      expect(timers.active, isEmpty);
      timers.fire();
      expect(reads(), 1);
    });

    test(
      'a page closed while it is being read again is not read after it',
      () async {
        final reader = UploadZipChildren(api, timer: timers.call);
        await reader.open('b-1', 'zip', onRefreshed: (_) {});
        final held = Completer<void>();
        final ok = api.onListItems;
        api.onListItems = (batch, after) async {
          await held.future;
          return ok(batch, after);
        };
        timers.fire(gap);
        expect(reads(), 2);
        reader.close('zip');
        held.complete();
        await reader.loadMore(); // joins the read in flight
        expect(timers.active, isEmpty);
        expect(reads(), 2);
      },
    );

    test('a read that fails leaves the list as it was and tries again at the '
        'next tick', () async {
      var scheduled = Completer<void>();
      final reader = UploadZipChildren(
        api,
        timer: (d, f) {
          final t = timers.call(d, f);
          if (!scheduled.isCompleted) scheduled.complete();
          return t;
        },
      );
      var refreshes = 0;
      var shown = Completer<void>();
      await reader.open(
        'b-1',
        'zip',
        onRefreshed: (_) {
          refreshes++;
          shown.complete();
        },
      );
      final before = reader.snapshot.children;
      expect(before, hasLength(2));

      final ok = api.onListItems;
      api.onListItems = (batch, after) async => throw StateError('offline');
      scheduled = Completer<void>();
      timers.fire(gap);
      await scheduled.future;

      expect(reads(), 2);
      expect(refreshes, 0);
      expect(reader.snapshot.children, same(before));
      expect(
        [for (final c in reader.snapshot.children) c.statusText],
        ['Checking', 'Checking'],
      );
      expect([for (final t in timers.active) t.duration], [gap]);

      // The next tick reads again and shows what the server says now.
      api.onListItems = ok;
      states = {'c1': 'review_ready', 'c2': 'review_ready'};
      timers.fire(gap);
      await shown.future;
      expect(refreshes, 1);
      expect(
        [for (final c in reader.snapshot.children) c.statusText],
        ['Ready for review', 'Ready for review'],
      );
    });

    test('a reload that fails reaches the caller, keeps the list shown and '
        'is tried again at the next tick', () async {
      final reader = UploadZipChildren(api, timer: timers.call);
      await reader.open('b-1', 'zip');
      final before = reader.snapshot.children;
      expect(timers.all, isEmpty);
      final refreshed = Completer<ZipChildren>();
      final ok = api.onListItems;
      api.onListItems = (batch, after) async => throw StateError('offline');
      await expectLater(
        reader.refresh('b-1', 'zip', onRefreshed: refreshed.complete),
        throwsStateError,
      );
      expect(reads(), 2);
      expect(reader.snapshot.children, same(before));
      expect([for (final t in timers.active) t.duration], [gap]);

      api.onListItems = ok;
      states = {'c1': 'review_ready', 'c2': 'review_ready'};
      timers.fire(gap);
      final shown = await refreshed.future;
      expect(reads(), 3);
      expect(
        [for (final c in shown.children) c.offersReviewTags],
        [true, true],
      );
    });

    test(
      'a reload that fails after another list was opened arms nothing',
      () async {
        final reader = UploadZipChildren(api, timer: timers.call);
        await reader.open('b-1', 'zip');
        final held = Completer<void>();
        final reached = Completer<void>();
        final ok = api.onListItems;
        var first = true;
        api.onListItems = (batch, after) async {
          if (!first) return ok(batch, after);
          first = false;
          reached.complete();
          await held.future;
          throw StateError('offline');
        };
        final failing = expectLater(
          reader.refresh('b-1', 'zip', onRefreshed: (_) {}),
          throwsStateError,
        );
        await reached.future;
        states = {'c1': 'review_ready', 'c2': 'review_ready'};
        await reader.open('b-1', 'other');
        held.complete();
        await failing;
        expect(timers.active, isEmpty);
      },
    );

    test('a tick that fires while another page is being read reads nothing, '
        'and the next tick is scheduled when that read ends', () async {
      api.onListItems = (batch, after) async {
        final k = after == null ? 0 : int.parse(after.substring(1));
        return _page([
          _child('c$k', 'validating'),
        ], next: k < 3 ? 'p${k + 1}' : null);
      };
      final reader = UploadZipChildren(api, timer: timers.call);
      await reader.open('b-1', 'zip', onRefreshed: (_) {});
      expect(reads(), 1);

      final held = Completer<void>();
      final ok = api.onListItems;
      api.onListItems = (batch, after) async {
        await held.future;
        return ok(batch, after);
      };
      final more = reader.loadMore();
      expect(reads(), 2);
      timers.fire(gap);
      expect(reads(), 2, reason: 'the read in flight is not doubled');
      expect(timers.active, isEmpty);

      held.complete();
      await more;
      expect(reads(), 2);
      expect(reader.snapshot.children, hasLength(2));
      expect([for (final t in timers.active) t.duration], [gap]);
    });

    test(
      'it reads as many pages as were read, and the list keeps its rows',
      () async {
        api.onListItems = (batch, after) async {
          final k = after == null ? 0 : int.parse(after.substring(1));
          return _page([
            for (var n = 0; n < 100; n++)
              _child('c${k * 100 + n}', n == 0 ? 'validating' : 'review_ready'),
          ], next: k < 4 ? 'p${k + 1}' : null);
        };
        final reader = UploadZipChildren(api, timer: timers.call);
        final refreshed = Completer<ZipChildren>();
        await reader.open('b-1', 'zip', onRefreshed: refreshed.complete);
        await reader.loadMore();
        await reader.loadMore();
        expect(reader.snapshot.children, hasLength(300));
        timers.fire(gap);
        final again = await refreshed.future;
        expect(again.children, hasLength(300));
        expect(reads(), 6);
        expect(reader.hasMore, isTrue);
      },
    );

    // A person who scrolled far must not make each tick read every page
    // again: only a page that can still change is read.
    group('only the pages with a file still being checked are read again', () {
      late List<String?> asked;
      // The first item the server lists on each page, by page.
      late Map<int, String> firstOf;

      setUp(() {
        asked = [];
        firstOf = {};
        api.onListItems = (batch, after) async {
          asked.add(after);
          final k = after == null ? 0 : int.parse(after.substring(1));
          return _page([
            for (var n = 0; n < 3; n++)
              _child(
                n == 0 && firstOf.containsKey(k)
                    ? firstOf[k]!
                    : 'c${k * 3 + n}',
                states['c${k * 3 + n}'] ?? 'review_ready',
              ),
          ], next: k < 19 ? 'p${k + 1}' : null);
        };
      });

      Future<UploadZipChildren> openTenPages(
        void Function(ZipChildren) onRefreshed,
      ) async {
        final reader = UploadZipChildren(api, timer: timers.call);
        await reader.open('b-1', 'zip', onRefreshed: onRefreshed);
        for (var k = 1; k < 10; k++) {
          await reader.loadMore();
        }
        expect(reader.snapshot.children, hasLength(30));
        return reader;
      }

      test('one page read again, the other pages kept', () async {
        states = {'c1': 'validating'};
        final refreshed = Completer<ZipChildren>();
        final reader = await openTenPages(refreshed.complete);
        final before = reader.snapshot.children;
        expect(reads(), 10);
        expect(reader.snapshot.checking, 1);

        states = {'c1': 'review_ready'};
        timers.fire(gap);
        final again = await refreshed.future;
        expect(reads(), 11);
        expect(asked.last, isNull);
        expect(again.children, hasLength(30));
        expect(
          [for (final c in again.children) c.itemUuid],
          [for (final c in before) c.itemUuid],
        );
        expect(again.children[1].statusText, 'Ready for review');
        expect(again.checking, 0);
        expect(again.valid, 30);
        expect(reader.snapshot.children, same(again.children));
        expect(before[1].statusText, 'Checking');
        expect(timers.active, isEmpty);
        expect(reader.hasMore, isTrue);
        await reader.loadMore();
        expect(asked.last, 'p10');
        expect(reader.snapshot.children, hasLength(33));
      });

      test('a page read again from its own start, and a page that starts '
          'with another file reads every page again', () async {
        states = {'c13': 'validating', 'c22': 'validating'};
        var refreshed = Completer<ZipChildren>();
        final reader = await openTenPages((z) => refreshed.complete(z));

        timers.fire(gap);
        await refreshed.future;
        expect(asked.sublist(10), ['p4', 'p7']);

        refreshed = Completer<ZipChildren>();
        firstOf = {4: 'moved'};
        timers.fire(gap);
        final again = await refreshed.future;
        expect(asked.sublist(12), [
          'p4',
          null,
          for (var k = 1; k < 10; k++) 'p$k',
        ]);
        expect(again.children, hasLength(30));
        expect(again.children[12].itemUuid, 'moved');
        expect(again.checking, 2);
        expect(reader.snapshot.children, same(again.children));
      });

      test('a page whose only unfinished file is being imported is read '
          'again until it is imported', () async {
        states = {'c1': 'committing', 'c13': 'validating'};
        var refreshed = Completer<ZipChildren>();
        await openTenPages((z) => refreshed.complete(z));

        states = {'c1': 'imported', 'c13': 'validating'};
        timers.fire(gap);
        final again = await refreshed.future;
        expect(asked.sublist(10), [null, 'p4']);
        expect(again.children[1].statusText, 'Imported');
      });
    });

    test("a page where the archive's block ended is not read again for a "
        'cursor that moved after the block', () async {
      var state = 'validating';
      var next = 'k1';
      api.onListItems = (batch, after) async => _page([
        itemJson('zip', state: 'review_ready', filename: 'zip.zip'),
        _child('a1', state),
        itemJson('zip2', state: 'review_ready', filename: 'zip2.zip'),
        _child('b1', 'validating', parent: 'zip2'),
      ], next: next);
      final refreshed = Completer<ZipChildren>();
      final reader = UploadZipChildren(api, timer: timers.call);
      await reader.open('b-1', 'zip', onRefreshed: refreshed.complete);
      expect(reads(), 1);
      expect(reader.hasMore, isFalse);

      state = 'review_ready';
      next = 'k1x';
      timers.fire(gap);
      final again = await refreshed.future;
      expect(reads(), 2);
      expect(again.children.single.statusText, 'Ready for review');
    });
  });
}
