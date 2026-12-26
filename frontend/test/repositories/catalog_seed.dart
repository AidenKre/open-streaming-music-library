// Explicit-ID catalog, click and listen seeding for the recents and resolver
// tests. Every ID, name and timestamp is chosen by the test, so expected
// results come from the test's own manifest, never from production SQL.
import 'package:drift/drift.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/models/dto/client_track_dto.dart';

class CatalogSeed {
  CatalogSeed(this.db);

  final AppDatabase db;

  Future<void> artist(int id, String name) => db
      .into(db.artists)
      .insert(ArtistsCompanion(id: Value(id), name: Value(name)));

  Future<void> album(
    int id, {
    required int artistId,
    String? name,
    int? year,
    bool single = false,
  }) => db
      .into(db.albums)
      .insert(
        AlbumsCompanion(
          id: Value(id),
          name: Value(name),
          artistId: Value(artistId),
          year: Value(year),
          isSingleGrouping: Value(single),
        ),
      );

  /// A synced track. [masterSize] is the size of its file on the server;
  /// [art] sets `has_album_art` + `cover_art_id`; [downloaded] records a local
  /// file of [fileSize] bytes in [quality], [damaged] marks it damaged too.
  /// [unknown] names the metadata keys left without a value.
  Future<void> track(
    String uuid, {
    int? artistId,
    int? albumId,
    int trackNumber = 1,
    int discNumber = 1,
    String? title,
    String? artistName,
    String? albumName,
    int? year,
    int createdAt = 1700000000,
    int? art,
    double? duration = 180.0,
    String? codec,
    int? sampleRate = 44100,
    int? bitDepth,
    bool downloaded = false,
    bool damaged = false,
    int? fileSize,
    int? masterSize,
    String? quality,
    Set<String> unknown = const {},
  }) async {
    final dto = ClientTrackDto.fromJson({
      'uuid_id': uuid,
      'created_at': createdAt,
      'last_updated': 1700000100,
      'revision': 1,
      'master_size': masterSize,
      'bits_per_sample': bitDepth,
      'metadata': {
        'title': title ?? 'Track $uuid',
        'artist': artistName ?? 'artist-$artistId',
        'album': albumName ?? 'album-$albumId',
        'year': year,
        'artist_id': artistId,
        'album_id': albumId,
        'track_number': trackNumber,
        'disc_number': discNumber,
        'codec': codec,
        'duration': duration,
        'bitrate_kbps': 320.0,
        'sample_rate_hz': sampleRate,
        'channels': 2,
        'has_album_art': art != null,
        'cover_art_id': art,
        for (final key in unknown) key: null,
      },
    });
    await db.into(db.tracks).insert(tracksCompanionFromDto(dto));
    await db.into(db.trackmetadata).insert(trackmetadataCompanionFromDto(dto));
    if (downloaded || damaged) {
      await (db.update(db.tracks)..where((t) => t.uuidId.equals(uuid))).write(
        TracksCompanion(
          filePath: Value('/local/$uuid.flac'),
          damagedFilePath: Value(damaged ? '/local/$uuid.flac' : null),
          fileSizeBytes: Value(fileSize),
          downloadedQuality: Value(quality),
        ),
      );
    }
  }

  var _seq = 0;

  /// One finished listen of track [uuid].
  Future<void> play(
    String uuid, {
    required double seconds,
    double length = 180,
    int at = 1,
  }) => db
      .into(db.historyEvents)
      .insert(
        HistoryEventsCompanion.insert(
          eventUuid: 'ev-${(_seq++).toString().padLeft(6, '0')}',
          kind: 'play',
          entityType: 'track',
          entityRef: uuid,
          occurredAt: at,
          secondsPlayed: Value(seconds),
          trackLength: Value(length),
          pendingUpload: false,
        ),
      );

  /// One `clicked` history row. [eventUuid] defaults to a fresh unique
  /// value; pass it to pin tie order.
  Future<void> click(
    String type,
    String ref, {
    required int at,
    String? eventUuid,
    String kind = 'clicked',
  }) => db
      .into(db.historyEvents)
      .insert(
        HistoryEventsCompanion.insert(
          eventUuid: eventUuid ?? 'ev-${(_seq++).toString().padLeft(6, '0')}',
          kind: kind,
          entityType: type,
          entityRef: ref,
          occurredAt: at,
          pendingUpload: false,
        ),
      );

  /// One listen of [seconds] that started at [at], to a [track] of [length]
  /// seconds.
  Future<void> listen(
    int at,
    double seconds, {
    String track = 't-1',
    double length = 200,
    bool pending = false,
  }) => db
      .into(db.historyEvents)
      .insert(
        HistoryEventsCompanion.insert(
          eventUuid: 'listen-${_seq++}',
          kind: 'play',
          entityType: 'track',
          entityRef: track,
          occurredAt: at,
          secondsPlayed: Value(seconds),
          trackLength: Value(length),
          pendingUpload: pending,
        ),
      );
}
