import 'package:drift/drift.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/models/app/destination_payloads.dart';
import 'package:frontend/models/listening_stats.dart';
import 'package:frontend/models/media_kind.dart';
import 'package:frontend/models/playable_list.dart';
import 'package:frontend/repositories/history_snapshot.dart';
import 'package:frontend/repositories/recents_snapshot_pager.dart';

import '../helpers/server_binding.dart';
import 'catalog_seed.dart';

/// Eight tracks, `a` to `h`, of three artists whose ids run against their
/// names. Each artist's own Play is Abel (3): f h, The Birds (2): d e,
/// Cleo (1): b a c g. `g` and `h` are singles; the title, artist, year and
/// length of `g` are unknown. The listens are of f, b, h and d, the newest
/// first.
Future<CatalogSeed> seedPlayableLibrary(
  AppDatabase db, {
  Set<String> downloaded = const {},
}) async {
  await seedTestBinding(db, reconciled: true);
  final seed = CatalogSeed(db);
  const artists = {1: 'Cleo', 2: 'The Birds', 3: 'Abel'};
  for (final MapEntry(key: id, value: name) in artists.entries) {
    await seed.artist(id, name);
  }
  const albums = {10: 'Night Swim', 11: 'Amber', 20: 'Moss', 30: 'Zinc'};
  for (final (id, artist, year) in [
    (10, 1, 2010),
    (11, 1, 2012),
    (20, 2, 1999),
    (30, 3, 2005),
    (100, 1, 2001),
    (300, 3, null),
  ]) {
    await seed.album(
      id,
      artistId: artist,
      name: albums[id],
      year: year,
      single: !albums.containsKey(id),
    );
  }
  for (final (uuid, artist, album, number, title, year, createdAt) in [
    ('b', 1, 10, 1, 'Zephyr', 2010, 10),
    ('a', 1, 10, 2, 'Kite', 2010, 50),
    ('c', 1, 11, 1, 'Dune', 2012, 70),
    ('d', 2, 20, 1, 'Arrow', 1999, 30),
    ('e', 2, 20, 2, 'mist', 1999, 90),
    ('f', 3, 30, 1, 'Quill', 2005, 20),
    ('g', 1, 100, 1, null, null, 65),
    ('h', 3, 300, 1, 'canal', null, 60),
  ]) {
    await seed.track(
      uuid,
      artistId: artist,
      albumId: album,
      trackNumber: number,
      title: title,
      artistName: artists[artist],
      albumName: albums[album],
      year: year,
      createdAt: createdAt,
      downloaded: downloaded.contains(uuid),
      unknown: {
        if (title == null) ...{'title', 'artist', 'duration'},
        if (!albums.containsKey(album)) 'album',
      },
    );
  }
  for (final (uuid, seconds, at) in [
    ('f', 100.0, 300),
    ('b', 300.0, 200),
    ('h', 250.0, 100),
    ('d', 200.0, 50),
  ]) {
    await seed.play(uuid, seconds: seconds, at: at);
  }
  await db.rebuildFtsIndexes();
  return seed;
}

/// Taps, so that the recents are, the newest first: the artists 3 and 2, the
/// albums 10 and 30, the singles g and h, and the tracks f a g d c h.
Future<void> seedPlayableTaps(CatalogSeed seed) async {
  for (final (type, ref, at) in [
    ('track', 'h', 1090),
    ('track', 'c', 1095),
    ('artist', '$testInstanceId:2', 1100),
    ('artist', '$testInstanceId:3', 1110),
    ('album', '$testInstanceId:30', 1120),
    ('album', '$testInstanceId:10', 1130),
    ('track', 'd', 1135),
    ('track', 'g', 1140),
    ('track', 'a', 1150),
    ('track', 'f', 1160),
  ]) {
    await seed.click(type, ref, at: at);
  }
}

/// The recents of [kinds], each captured now.
Future<RecentlyPlayedList> captureRecents(
  ProviderContainer container, {
  List<MediaKind> kinds = MediaKind.values,
  bool downloadedOnly = false,
}) async {
  final pager = container.read(recentsSnapshotPagerProvider);
  return RecentlyPlayedList([
    for (final kind in kinds)
      await pager.capture(downloadedOnly: downloadedOnly, kind: kind),
  ]);
}

/// The ranking of [kind] over all time, captured now.
Future<RankingList> captureRanking(
  ProviderContainer container,
  RankingKind kind,
) async => RankingList(
  kind,
  await container
      .read(historySnapshotServiceProvider)
      .capture(const LocalAllTimeRange(), attribution: true),
);

/// Changes a stored tap, by which every snapshot taken before expires.
Future<void> expireSnapshots(AppDatabase db) =>
    (db.update(db.historyEvents)..where((e) => e.occurredAt.equals(1095)))
        .write(const HistoryEventsCompanion(occurredAt: Value(1096)));
