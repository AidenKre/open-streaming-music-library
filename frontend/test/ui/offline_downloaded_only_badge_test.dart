import 'dart:io';

import 'package:drift/drift.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';

import 'package:frontend/database/database.dart';
import 'package:frontend/playback/audio_dependencies.dart';
import 'package:frontend/providers/cover_art_cache_manager.dart';
import 'package:frontend/providers/offline_mode_provider.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/services/download_providers.dart';
import 'package:frontend/ui/albums_page.dart';
import 'package:frontend/ui/artist_page.dart';
import 'package:frontend/ui/search_page.dart';
import 'package:frontend/ui/widgets/downloaded_only_badge.dart';
import '../helpers/pump_app.dart';
import '../helpers/test_database.dart';
import '../helpers/test_offline.dart';

void main() {
  // The real download manager is built behind the cards, and it needs a cover
  // art directory. These cases never write cover art, so one directory serves
  // the whole file.
  late Directory coverDir;

  setUpAll(() {
    coverDir = Directory.systemTemp.createTempSync('badge-test');
  });

  tearDownAll(() {
    if (coverDir.existsSync()) coverDir.deleteSync(recursive: true);
  });

  List<Override> overridesFor(AppDatabase db, {required bool offline}) => [
    databaseProvider.overrideWithValue(db),
    coverArtCacheProvider.overrideWithValue(CoverArtCacheManager.noop()),
    coverArtDirectoryProvider.overrideWithValue(coverDir),
    downloadStatusVersionProvider.overrideWith((_) => Stream.value(0)),
    offlineModeProvider.overrideWith(() => TestOffline(offline)),
  ];

  // The browse pages get the one-row catalog; the Search pages an empty one.
  Future<void> pumpPage(
    WidgetTester tester,
    Widget page, {
    required bool offline,
    bool seeded = false,
  }) async {
    final db = testDatabase();
    if (seeded) await _seedSearchData(db);
    await pumpApp(tester, page, overrides: overridesFor(db, offline: offline));
    await tester.pumpAndSettle();
  }

  testWidgets('ArtistsPage hides DownloadedOnlyBadge when online', (
    tester,
  ) async {
    await pumpPage(tester, const ArtistsPage(), offline: false, seeded: true);
    expect(find.byType(DownloadedOnlyBadge), findsNothing);
    await teardownTree(tester);
  });

  testWidgets('AlbumsPage shows DownloadedOnlyBadge when offline', (
    tester,
  ) async {
    await pumpPage(tester, const AlbumsPage(), offline: true, seeded: true);
    expect(find.byType(DownloadedOnlyBadge), findsOneWidget);
    await teardownTree(tester);
  });

  testWidgets('AlbumsPage hides DownloadedOnlyBadge when online', (
    tester,
  ) async {
    await pumpPage(tester, const AlbumsPage(), offline: false, seeded: true);
    expect(find.byType(DownloadedOnlyBadge), findsNothing);
    await teardownTree(tester);
  });

  testWidgets('SearchPage hides DownloadedOnlyBadge when online', (
    tester,
  ) async {
    await pumpPage(tester, const SearchPage(), offline: false);
    expect(find.byType(DownloadedOnlyBadge), findsNothing);
    await teardownTree(tester);
  });
}

/// Seed minimal data + FTS rows so the search page can resolve queries.
/// Mirrors the seeding used in search_page_test.dart.
Future<void> _seedSearchData(AppDatabase db) async {
  await db.batch((batch) {
    batch.insert(
      db.artists,
      const ArtistsCompanion(id: Value(1), name: Value('Search Artist')),
    );
    batch.insert(
      db.albums,
      const AlbumsCompanion(
        id: Value(1),
        name: Value('Search Album'),
        artistId: Value(1),
        year: Value(2024),
        isSingleGrouping: Value(false),
      ),
    );
    batch.insert(
      db.tracks,
      const TracksCompanion(
        uuidId: Value('track-search-1'),
        createdAt: Value(1),
        lastUpdated: Value(1),
        revision: Value(1),
      ),
    );
    batch.insert(
      db.trackmetadata,
      const TrackmetadataCompanion(
        uuidId: Value('track-search-1'),
        title: Value('Search Song'),
        artist: Value('Search Artist'),
        album: Value('Search Album'),
        albumArtist: Value('Search Artist'),
        artistId: Value(1),
        albumId: Value(1),
        year: Value(2024),
        date: Value('2024-01-01'),
        genre: Value('Rock'),
        trackNumber: Value(1),
        discNumber: Value(1),
        codec: Value('flac'),
        duration: Value(180.0),
        bitrateKbps: Value(320.0),
        sampleRateHz: Value(44100),
        channels: Value(2),
        hasAlbumArt: Value(false),
      ),
    );
  });

  await db.rebuildFtsIndexes();
}
