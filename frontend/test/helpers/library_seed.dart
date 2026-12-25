import 'package:drift/drift.dart' show InsertMode, Value;
import 'package:frontend/database/database.dart';
import 'package:frontend/models/dto/client_track_dto.dart';
import 'package:frontend/models/ui/album_ui.dart';

import 'test_database.dart';

// Library seeders for tests against a real in-memory drift DB.

/// One track to seed. Artists/albums are derived (and de-duplicated) from it.
class SeedTrack {
  const SeedTrack({
    required this.uuid,
    required this.title,
    required this.artistId,
    required this.artist,
    this.artistTags,
    this.albumId,
    this.album,
    this.downloaded = false,
    this.trackNumber = 1,
    this.discNumber = 1,
    this.albumYear,
    this.albumIsSingles = false,
    this.revision = 1,
  });

  final String uuid;
  final String title;
  final int artistId;
  final String artist;

  /// The Artist and Album artist tags, when they are not both [artist].
  final ({String? artist, String? albumArtist})? artistTags;
  final int? albumId;
  final String? album;
  final bool downloaded;
  final int? trackNumber;
  final int? discNumber;

  /// Album-level fields (taken from the first track seeding the album).
  final int? albumYear;
  final bool albumIsSingles;

  /// The server revision the track is seeded at.
  final int revision;
}

/// A track of [artist] on [album], each an id and a name. An album without a
/// name is the artist's singles of [year].
SeedTrack placedTrack(
  String uuid,
  (int, String) artist,
  (int, String?) album, [
  int? year,
]) => SeedTrack(
  uuid: uuid,
  title: 'Title $uuid',
  artistId: artist.$1,
  artist: artist.$2,
  albumId: album.$1,
  album: album.$2,
  albumYear: year,
  albumIsSingles: album.$2 == null,
);

/// [t] as the server sends it.
Map<String, Object?> seedTrackJson(SeedTrack t) {
  final tags = t.artistTags ?? (artist: t.artist, albumArtist: t.artist);
  return {
    'uuid_id': t.uuid,
    'created_at': 1000,
    'last_updated': 1000,
    'revision': t.revision,
    'metadata': {
      'title': t.title,
      'artist': tags.artist,
      'album': t.album,
      'album_artist': tags.albumArtist,
      'artist_id': t.artistId,
      'album_id': t.albumId,
      'track_number': t.trackNumber,
      'disc_number': t.discNumber,
      'codec': 'flac',
      'duration': 60.0,
      'bitrate_kbps': 900.0,
      'sample_rate_hz': 44100,
      'channels': 2,
      'has_album_art': false,
    },
  };
}

/// The entry of the change stream that brings [t], with the year of its album,
/// at [revision] of the stream.
Map<String, Object?> seedTrackEntry(SeedTrack t, {int? revision}) {
  final track = seedTrackJson(t);
  final metadata = track['metadata']! as Map<String, Object?>;
  return {
    'type': 'upsert',
    'revision': revision ?? t.revision,
    'uuid_id': t.uuid,
    'track': {
      ...track,
      'metadata': {...metadata, 'year': t.albumYear},
    },
  };
}

/// Safe to call again on a seeded DB: existing artists/albums are kept.
Future<void> seedLibrary(AppDatabase db, List<SeedTrack> tracks) async {
  final artists = <int, String>{};
  final albums = <int, SeedTrack>{};
  for (final t in tracks) {
    artists[t.artistId] = t.artist;
    if (t.albumId != null) albums.putIfAbsent(t.albumId!, () => t);
  }
  // One batch for the parents, the tracks, their metadata and the download
  // markers, then one rebuild of the search index.
  await db.batch((batch) {
    for (final e in artists.entries) {
      batch.insert(
        db.artists,
        ArtistsCompanion(id: Value(e.key), name: Value(e.value)),
        mode: InsertMode.insertOrIgnore,
      );
    }
    for (final e in albums.entries) {
      batch.insert(
        db.albums,
        AlbumsCompanion(
          id: Value(e.key),
          name: Value(e.value.album ?? ''),
          artistId: Value(e.value.artistId),
          year: Value(e.value.albumYear),
          isSingleGrouping: Value(e.value.albumIsSingles),
        ),
        mode: InsertMode.insertOrIgnore,
      );
    }
    for (final t in tracks) {
      final dto = ClientTrackDto.fromJson(seedTrackJson(t));
      batch.insert(db.tracks, tracksCompanionFromDto(dto));
      batch.insert(db.trackmetadata, trackmetadataCompanionFromDto(dto));
    }
    for (final t in tracks) {
      if (t.downloaded) {
        batch.update(
          db.tracks,
          _downloadedCompanion(t.uuid),
          where: (row) => row.uuidId.equals(t.uuid),
        );
      }
    }
  });
  await db.rebuildFtsIndexes();
}

/// A [testDatabase] whose library is one track of [album], which has a name and
/// an artist.
Future<AppDatabase> databaseWithAlbum(
  AlbumUI album, {
  bool closeAtEnd = true,
}) async {
  final db = testDatabase(closeAtEnd: closeAtEnd);
  await seedLibrary(db, [
    SeedTrack(
      uuid: 'u1',
      title: 'First',
      artistId: album.artistId,
      artist: album.artist!,
      albumId: album.id,
      album: album.name,
    ),
  ]);
  return db;
}

/// The file path and revision a downloaded track is seeded with: the default
/// path `/downloads/<uuid>.flac` at revision 1, whatever revision the track
/// itself was seeded at.
TracksCompanion _downloadedCompanion(String uuid) => TracksCompanion(
  filePath: Value('/downloads/$uuid.flac'),
  downloadedAtRevision: const Value(1),
);

Future<void> markDownloaded(AppDatabase db, String uuid) => (db.update(
  db.tracks,
)..where((t) => t.uuidId.equals(uuid))).write(_downloadedCompanion(uuid));
