// The files of an unpacked ZIP, with valid/failed/skipped counts. A read-only
// projection over the server's item pages (the upload manager keeps no
// intents for ZIP children); the API call waits for a server check in flight
// only within the binding gate's bound, never without a limit. Model code:
// nothing from ui/.
import 'dart:async';
import 'dart:developer' as developer;

import 'package:frontend/api/gated_send.dart';
import 'package:frontend/api/uploads_api.dart';
import 'package:frontend/models/count_text.dart' show formatCount;
import 'package:frontend/models/dto/upload_dtos.dart' show UploadItemPage;
import 'package:frontend/models/upload_item_state.dart';
import 'package:frontend/services/uploads/upload_folder_walk.dart'
    show otherFilesIgnoredText;
import 'package:frontend/services/uploads/upload_item_pages.dart'
    show uploadItemPageSize;
import 'package:frontend/services/uploads/upload_item_rules.dart'
    show isServerRefusedReview, needsUserAttention, offersReview;
import 'package:frontend/services/uploads/upload_status_text.dart';
import 'package:riverpod/riverpod.dart';

/// One file inside the archive.
class UploadChildRow {
  const UploadChildRow({
    required this.itemUuid,
    required this.displayName,
    required this.state,
    required this.statusText,
    required this.detailText,
    required this.needsAttention,
    this.offersReviewTags = false,
  });

  /// The file is ready for review.
  final bool offersReviewTags;
  final String itemUuid;
  final String displayName;
  final UploadItemState state;
  final String statusText;
  final String? detailText;
  final bool needsAttention;
}

/// The archive's files in the server's order, and their outcome counts.
class ZipChildren {
  const ZipChildren({
    required this.children,
    required this.valid,
    required this.failed,
    required this.checking,
    required this.cancelled,
    required this.skipped,
  });

  final List<UploadChildRow> children;

  /// Passed validation (ready for review, importing, imported, duplicate,
  /// or waiting for a duplicate decision).
  final int valid;
  final int failed;

  /// Not validated yet.
  final int checking;

  /// Cancelled or expired.
  final int cancelled;

  /// Non-audio entries the server ignored, from the archive item's
  /// `skipped_members`; null = unknown (not reported or the archive item
  /// wasn't listed), which shows nothing.
  final int? skipped;

  /// "3 valid · 1 failed · 2 other files ignored"; empty groups except valid
  /// and failed left out; an unknown ignored count is left out. "Skipped" is
  /// not used: on the tally line it means already in the library.
  String get countsText => [
    '${formatCount(valid)} valid',
    '${formatCount(failed)} failed',
    if (skipped != null) otherFilesIgnoredText(skipped!),
    if (checking > 0) '${formatCount(checking)} still checking',
    if (cancelled > 0) '${formatCount(cancelled)} cancelled',
  ].join(' · ');
}

/// [UploadZipChildren.open] was overtaken by a newer open, or closed, before
/// its first page answered: the reader does not hold its list.
class ListSuperseded implements Exception {
  const ListSuperseded();
}

/// One server page as it was read: the cursor it started from and its first
/// item, so it can be read again alone, and what it added to the list.
class _PageRead {
  _PageRead(this.start, {required this.inBlockAtStart});
  final String? start;
  // The archive's block had begun before this page.
  final bool inBlockAtStart;
  String? firstItemUuid;
  String? nextAfter;
  // The archive's block ended on this page.
  bool ended = false;
  bool inBlockAtEnd = false;
  final rows = <UploadChildRow>[];
  int valid = 0, failed = 0, checking = 0, cancelled = 0;
  // Files being imported: counted as valid, but this page is still read
  // again until the server says they are imported.
  int importing = 0;
  // The archive item itself was listed on this page.
  bool holdsArchive = false;
  int? skipped;
}

/// What has been read of one list: its rows, counts and where to go on.
class _ReadSoFar {
  _ReadSoFar({this.more = true});
  String? cursor;
  bool more;
  // Pages already read, so a repeated cursor cannot loop forever.
  final seenCursors = <String>{};
  final children = <UploadChildRow>[];
  int valid = 0, failed = 0, checking = 0, cancelled = 0;
  int importing = 0;
  int? skipped;
  // The archive row or one of its files has been seen: the archive's block
  // of the server's list has begun.
  bool inBlock = false;
  // Server pages read, in order, so a refresh can read them again.
  final pageReads = <_PageRead>[];
  int get pages => pageReads.length;

  void add(_PageRead page) {
    pageReads.add(page);
    children.addAll(page.rows);
    valid += page.valid;
    failed += page.failed;
    checking += page.checking;
    importing += page.importing;
    cancelled += page.cancelled;
    if (page.holdsArchive) skipped = page.skipped;
    inBlock = page.inBlockAtEnd;
    if (page.ended) {
      cursor = null;
      more = false;
      return;
    }
    cursor = page.nextAfter;
    more = cursor != null && seenCursors.add(cursor!);
  }
}

/// Reads one archive's files a server page at a time. [open] reads the first
/// page; [loadMore] reads the next when the list nears its end, and nothing
/// reads a page nobody scrolled to. The instance holds the list opened last
/// (the page shows one archive's files at a time). While any file read so far
/// is still being checked or imported, a list opened with `onRefreshed` is
/// read again, only the pages holding such a file, at least [_refreshGap]
/// after the previous read ended, until [close]. While the list is not
/// [isShown] nothing is read again; the next [refresh] takes that up.
class UploadZipChildren {
  UploadZipChildren(
    this._api, {
    Timer Function(Duration, void Function()) timer = Timer.new,
  }) : _timer = timer;
  final UploadsApi _api;
  final Timer Function(Duration, void Function()) _timer;

  static const _refreshGap = Duration(seconds: 5);

  /// Whether the list is shown now.
  bool Function() isShown = _always;

  static bool _always() => true;

  // The list opened last.
  String? _batchUuid;
  String? _parentItemUuid;
  var _list = _ReadSoFar(more: false);
  // Bumped by [open], [refresh] and [close]: a page that answers for an older
  // list is dropped.
  var _generation = 0;
  Future<void>? _loading;
  void Function(ZipChildren snapshot)? _onRefreshed;
  Timer? _refreshTimer;

  /// Another server page of the opened list is there to read.
  bool get hasMore => _list.more;

  /// What has been read of the opened list so far. The counts cover only the
  /// files read so far while [hasMore].
  ZipChildren get snapshot => ZipChildren(
    children: _list.children,
    valid: _list.valid,
    failed: _list.failed,
    checking: _list.checking,
    cancelled: _list.cancelled,
    skipped: _list.skipped,
  );

  /// Starts the list of [parentItemUuid]'s files in [batchUuid] and reads its
  /// first server page. Errors reach the caller; the list is then not open.
  /// A [loadMore] asked meanwhile joins this read. Throws [ListSuperseded]
  /// when a newer [open] or [close] came before this one's page answered.
  /// [onRefreshed] receives the list each time it was read again.
  Future<ZipChildren> open(
    String batchUuid,
    String parentItemUuid, {
    void Function(ZipChildren snapshot)? onRefreshed,
  }) async {
    final generation = ++_generation;
    _batchUuid = batchUuid;
    _parentItemUuid = parentItemUuid;
    _list = _ReadSoFar();
    _onRefreshed = onRefreshed;
    _refreshTimer?.cancel();
    _refreshTimer = null;
    Future<void> read() async {
      try {
        await _readPage(generation);
      } catch (_) {
        if (generation == _generation) _list.more = false;
        rethrow;
      } finally {
        if (generation == _generation) _loading = null;
      }
      _scheduleRefresh(generation);
    }

    final future = read();
    _loading = future;
    await future;
    if (generation != _generation) throw const ListSuperseded();
    return snapshot;
  }

  /// Reads [parentItemUuid]'s list again, as many server pages as were read
  /// of it, and shows the new list once every page answered: the rows a
  /// person paged to stay, and the list shown does not change until then. A
  /// [loadMore] asked meanwhile joins this read. Errors reach the caller and
  /// keep the list as it was. When another list is open, or none of this one
  /// was read, it opens the list as [open] does. Throws [ListSuperseded] as
  /// [open] does.
  Future<ZipChildren> refresh(
    String batchUuid,
    String parentItemUuid, {
    void Function(ZipChildren snapshot)? onRefreshed,
  }) async {
    if (batchUuid != _batchUuid ||
        parentItemUuid != _parentItemUuid ||
        _list.pages == 0) {
      return open(batchUuid, parentItemUuid, onRefreshed: onRefreshed);
    }
    final generation = ++_generation;
    _onRefreshed = onRefreshed;
    _refreshTimer?.cancel();
    _refreshTimer = null;
    final pages = _list.pages;
    Future<void> read() async {
      final fresh = _ReadSoFar();
      try {
        while (fresh.more && fresh.pages < pages) {
          if (!await _readOne(generation, fresh)) return;
        }
        _list = fresh;
      } finally {
        if (generation == _generation) _loading = null;
        // A failed reload keeps the list as it was, and the list is still
        // read again at the next tick.
        _scheduleRefresh(generation);
      }
    }

    final future = read();
    _loading = future;
    await future;
    if (generation != _generation) throw const ListSuperseded();
    return snapshot;
  }

  /// Reads the next server page of the opened list, if there is one. Errors
  /// reach the caller; the list stays as it was and [hasMore] stays true.
  Future<void> loadMore() {
    final running = _loading;
    if (running != null) return running;
    if (!_list.more) return Future.value();
    final generation = _generation;
    final future = _readPage(generation).whenComplete(() {
      if (generation == _generation) _loading = null;
      _scheduleRefresh(generation);
    });
    _loading = future;
    return future;
  }

  /// [parentItemUuid]'s list is no longer shown: no more of it is read, and
  /// what a read under way still answers is dropped.
  void close(String parentItemUuid) {
    if (parentItemUuid != _parentItemUuid) return;
    _generation++;
    _loading = null;
    _onRefreshed = null;
    _refreshTimer?.cancel();
    _refreshTimer = null;
  }

  void _scheduleRefresh(int generation) {
    if (generation != _generation ||
        _onRefreshed == null ||
        (_list.checking == 0 && _list.importing == 0) ||
        _refreshTimer != null) {
      return;
    }
    _refreshTimer = _timer(_refreshGap, () {
      _refreshTimer = null;
      // A read running now schedules the next tick when it ends.
      if (generation != _generation || _loading != null || !isShown()) return;
      final future = _refresh(generation).whenComplete(() {
        if (generation == _generation) _loading = null;
        _scheduleRefresh(generation);
      });
      _loading = future;
    });
  }

  /// Reads again only the pages that hold a file still being checked or
  /// imported, each from the cursor it started from, and shows the list with
  /// those pages' rows swapped in once all answered. A page that now starts
  /// with another item, or ends at another cursor, means the pages moved: then
  /// every page read so far is read again. A failure keeps the list as it was
  /// and the next tick tries again.
  Future<void> _refresh(int generation) async {
    final old = _list;
    final _ReadSoFar fresh;
    try {
      final swapped = <int, _PageRead>{};
      var moved = false;
      for (var i = 0; i < old.pageReads.length && !moved; i++) {
        final was = old.pageReads[i];
        if (was.checking == 0 && was.importing == 0) continue;
        final page = await _fetch(was.start);
        if (generation != _generation) return;
        final now = _parse(page, was.start, inBlock: was.inBlockAtStart);
        moved =
            now.firstItemUuid != was.firstItemUuid ||
            now.ended != was.ended ||
            (!now.ended && now.nextAfter != was.nextAfter);
        swapped[i] = now;
      }
      if (moved) {
        final all = _ReadSoFar();
        while (all.more && all.pages < old.pages) {
          if (!await _readOne(generation, all)) return;
        }
        fresh = all;
      } else {
        fresh = _ReadSoFar(more: old.more);
        for (var i = 0; i < old.pageReads.length; i++) {
          fresh.add(swapped[i] ?? old.pageReads[i]);
        }
      }
    } catch (e) {
      // The type only: never the message.
      developer.log('${e.runtimeType}', name: 'UploadZipChildren');
      return;
    }
    _list = fresh;
    _onRefreshed?.call(snapshot);
  }

  /// One server page of the opened list, at least until it adds a child or
  /// the pages end (a page of other items must not stall the list).
  Future<void> _readPage(int generation) async {
    final list = _list;
    final before = list.children.length;
    while (list.children.length == before && list.more) {
      if (!await _readOne(generation, list)) return;
    }
  }

  /// Reads the server page after [into]'s cursor into [into]; false when it
  /// answered for an older list (and was dropped).
  Future<bool> _readOne(int generation, _ReadSoFar into) async {
    final start = into.cursor;
    final page = await _fetch(start);
    if (generation != _generation) return false;
    into.add(_parse(page, start, inBlock: into.inBlock));
    return true;
  }

  /// The server page after [after] of the opened list's batch.
  Future<UploadItemPage> _fetch(String? after) {
    // A page a person is looking at: like the person's own action, it waits
    // for a server check only within the gate's bound, and fails at once on
    // a different server, signed out, or offline with the server still
    // verified.
    return _api.listItems(
      _batchUuid!,
      after: after,
      limit: uploadItemPageSize,
      wait: BindingWait.forPendingVerdict,
    );
  }

  /// What [page], read from [start], adds to the opened list; [inBlock]: the
  /// archive's block had begun before it.
  _PageRead _parse(
    UploadItemPage page,
    String? start, {
    required bool inBlock,
  }) {
    final parentItemUuid = _parentItemUuid!;
    final into = _PageRead(start, inBlockAtStart: inBlock)
      ..firstItemUuid = page.items.isEmpty ? null : page.items.first.itemUuid
      ..nextAfter = page.nextAfter
      ..inBlockAtEnd = inBlock;
    // The server lists a batch's items ordered by (selection_index,
    // member_order_key, item_uuid) (database/uploads.py, the upload items
    // list), and an archive's files carry their archive's selection_index, so
    // the archive and its files are one contiguous run. The first item after
    // that run ends the list: later pages hold nothing of this archive.
    for (final item in page.items) {
      if (item.itemUuid == parentItemUuid ||
          item.parentItemUuid == parentItemUuid) {
        into.inBlockAtEnd = true;
      } else if (into.inBlockAtEnd) {
        into.ended = true;
        return into;
      }
      if (item.itemUuid == parentItemUuid) {
        into.holdsArchive = true;
        into.skipped = item.skippedMembers;
      }
      if (item.parentItemUuid != parentItemUuid) continue;
      final state = item.state;
      final code = item.error?.code;
      into.rows.add(
        UploadChildRow(
          itemUuid: item.itemUuid,
          displayName: item.filename,
          state: state,
          statusText: uploadStatusText(
            state,
            errorCode: code,
            holdReason: item.holdReason,
          ),
          detailText: uploadDetailText(
            state,
            errorCode: code,
            fromArchive: true,
          ),
          needsAttention: needsUserAttention(state, code),
          offersReviewTags: offersReview(state, code),
        ),
      );
      if (isServerRefusedReview(state, code)) {
        into.failed++;
      } else if (UploadStateGroup.archiveChildValid.contains(state)) {
        into.valid++;
        if (state == UploadItemState.committing) into.importing++;
      } else if (state == UploadItemState.failed) {
        into.failed++;
      } else if (state == UploadItemState.cancelled ||
          state == UploadItemState.expired) {
        into.cancelled++;
      } else {
        into.checking++;
      }
    }
    return into;
  }
}

final uploadZipChildrenProvider = Provider<UploadZipChildren>(
  (ref) => ref.read(newUploadZipChildrenProvider)(),
);

/// Makes a reader of its own for each page of an archive's files, as the pages
/// of several archives can be open at once.
final newUploadZipChildrenProvider = Provider<UploadZipChildren Function()>(
  (ref) =>
      () => UploadZipChildren(ref.read(uploadsApiProvider)),
);
