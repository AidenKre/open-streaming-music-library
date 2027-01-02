// A pager of what was played whose snapshots and pages the test releases by
// hand, and a track for tests that need any one.
import 'dart:async';

import 'package:frontend/models/media_kind.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/repositories/history_snapshot.dart';
import 'package:frontend/repositories/recently_played_repository.dart';
import 'package:frontend/repositories/recents_snapshot_pager.dart';

TrackUI track(String uuid, {String? title}) => TrackUI(
  uuidId: uuid,
  createdAt: 0,
  lastUpdated: 0,
  revision: 1,
  title: title ?? 'Song $uuid',
  artist: 'A',
  duration: 1,
  bitrateKbps: null,
  sampleRateHz: 44100,
  channels: 2,
  hasAlbumArt: false,
);

typedef Page = SnapshotPageResult<ResolvedRecent, RecentRef>;

class CaptureCall {
  CaptureCall(this.filterKey);
  final RecentsFilterKey filterKey;
  final done = Completer<HistorySnapshotToken>();
}

class PageCall {
  PageCall(this.token, this.after, this.limit);
  final HistorySnapshotToken token;
  final RecentRef? after;
  final int limit;
  final done = Completer<Page>();
}

/// Its rows never change after they were read.
class FakePager implements RecentsSnapshotPager {
  final captures = <CaptureCall>[];
  final pages = <PageCall>[];
  var _boundary = 0;

  HistorySnapshotToken tokenFor(CaptureCall c) => HistorySnapshotToken(
    boundaryLocalId: ++_boundary,
    historyContentVersion: 0,
    capturedNowUtcMs: 0,
    filterKey: c.filterKey,
  );

  @override
  Future<HistorySnapshotToken> capture({
    required bool downloadedOnly,
    MediaKind? kind,
  }) {
    final c = CaptureCall((downloadedOnly: downloadedOnly, kind: kind));
    captures.add(c);
    return c.done.future;
  }

  @override
  Future<Page> page(
    HistorySnapshotToken token,
    RecentRef? after,
    int limit, {
    bool withPlays = false,
  }) {
    final p = PageCall(token, after, limit);
    pages.add(p);
    return p.done.future;
  }

  @override
  Stream<WatchedRows<ResolvedRecent>> watchLoaded(
    HistorySnapshotToken token,
    List<RecentRef> Function() refs, {
    bool withPlays = false,
  }) => const Stream.empty();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
