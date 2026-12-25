import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/scenarios/fakes/sample_library.dart';

/// The approved drawing's albums: title, artist, year and number of tracks.
const _albums = [
  ('Salt and Signal', 'Mira Velde', 2019, 11),
  ('Paper Hearts', 'Mira Velde', 2020, 9),
  ('Quiet Hours', 'Mira Velde', 2022, 10),
  ('Night Glass', 'Mira Velde', 2024, 8),
  ('Paper Orchard', 'Lantern Coast', 2021, 9),
  ('Hollow Season', 'Lantern Coast', 2023, 8),
  ('Low Tide Hymns', 'The Quiet Engines', 2016, 12),
  ('Signal Drift', 'The Quiet Engines', 2018, 7),
  ('Dial Tone', 'The Quiet Engines', 2020, 7),
  ('Cinder Road', 'Oda Brink', 2023, 9),
  ('Glass Harbour', 'Halcyon Pier', 2018, 10),
  ('Pale Light', 'Halcyon Pier', 2019, 9),
  ('Harbour Lights', 'Halcyon Pier', 2021, 9),
  ('Tidal Glass', 'Halcyon Pier', 2022, 8),
  ('Lamp Row', 'Halcyon Pier', 2024, 8),
  ('Northbound Light', 'Tessel Grey', 2024, 8),
  ('Grey Weather', 'Tessel Grey', 2025, 6),
  ('Ferry Songs', 'Oda Brink', 2022, 11),
  ('Weather Report', 'Tessel Grey', 2023, 10),
  ('Two Lamps', 'Lantern Coast', 2020, 11),
  ('Long Division', 'The Quiet Engines', 2021, 11),
  ('Signal Fires', 'Halcyon Pier', 2025, 10),
  ('White Room', 'Mira Velde', 2025, 11),
];

/// A track as a row shows it: title, length and whether it is on the device.
(String?, String, bool) _rowOf(TrackUI track) =>
    (track.title, track.formattedDuration, track.isDownloaded);

List<String> _idsOf(Iterable<TrackUI> tracks) => [
  for (final track in tracks) track.uuidId,
];

void main() {
  _collectionTests();
  _trackTests();
  _downloadTests();
  _playingTests();
}

void _collectionTests() {
  test('the 23 albums are those of the drawing, with 212 tracks', () {
    expect([
      for (final album in sampleLibrary.albums)
        (
          album.name,
          album.artist,
          album.year,
          sampleLibrary.tracksOf(album).length,
        ),
    ], _albums);
    expect(sampleLibrary.albums.expand(sampleLibrary.tracksOf), hasLength(212));
    expect(
      [for (final artist in sampleLibrary.artists) artist.name],
      [
        'Mira Velde',
        'Lantern Coast',
        'The Quiet Engines',
        'Oda Brink',
        'Halcyon Pier',
        'Tessel Grey',
      ],
    );
  });

  test('all 219 tracks are those of the albums, one after the other, and then '
      'the singles', () {
    final tracks = sampleLibrary.tracks;
    expect(_idsOf(tracks).toSet(), hasLength(219));
    expect(_idsOf(tracks), [
      for (final album in sampleLibrary.albums)
        ..._idsOf(sampleLibrary.tracksOf(album)),
      ..._idsOf(sampleLibrary.singles),
    ]);
    // Both sums are those of the lengths in the drawing.
    expect(
      tracks.fold<double>(0, (sum, track) => sum + track.duration!),
      45711 + 1504,
    );
  });

  test('every album and track names its artist and its album by their ids', () {
    final artistIds = {
      for (final artist in sampleLibrary.artists) artist.name: artist.id,
    };
    expect(artistIds.values.toSet(), hasLength(6));
    expect({for (final album in sampleLibrary.albums) album.id}, hasLength(23));
    for (final album in sampleLibrary.albums) {
      expect(album.artistId, artistIds[album.artist]);
      for (final (index, track) in sampleLibrary.tracksOf(album).indexed) {
        expect(
          (track.albumId, track.album, track.year, track.trackNumber),
          (album.id, album.name, album.year, index + 1),
        );
        expect((track.artistId, track.artist), (album.artistId, album.artist));
      }
    }
  });
}

void _trackTests() {
  test('the tracks of an album are those of the drawing, and 4 of 11 are on '
      'the device', () {
    expect(sampleLibrary.tracksOf(sampleLibrary.albums.first).map(_rowOf), [
      ('Salt Line', '3:21', false),
      ('Night Drive', '4:12', false),
      ('Velvet Notes', '2:43', false),
      ('Soft Moon', '3:36', true),
      ('Hollow Road', '4:29', false),
      ('Second Sky', '4:51', true),
      ('Amber Garden', '3:25', true),
      ('Distant Tide', '4:18', false),
      ('Iron Radio', '2:21', false),
      ('Dust Static', '3:14', true),
      ('Blue Engine', '4:07', false),
    ]);
    // Its names come last, after those of all the other albums.
    expect(sampleLibrary.tracksOf(sampleLibrary.albums.last).map(_rowOf), [
      ('Silver Road', '3:11', false),
      ('Morning Garden', '4:04', false),
      ('Clear Tide', '4:57', true),
      ('Velvet Bridge', '3:00', false),
      ('Soft Lines', '3:53', false),
      ('Hollow Field', '4:46', true),
      ('Amber Grass', '2:49', false),
      ('Distant Fade', '3:42', false),
      ('Iron Water', '4:35', true),
      ('Dust Shore', '2:38', false),
      ('Blue Signal', '3:31', false),
    ]);
  });

  test('the 7 singles are by the first artist, in no album and not on the '
      'device', () {
    final artist = sampleLibrary.artists.first;
    expect(
      [
        for (final single in sampleLibrary.singles)
          (single.title, single.year, single.formattedDuration),
      ],
      [
        ('Tin Lantern', 2019, '3:07'),
        ('North Window', 2020, '4:03'),
        ('Harbour Bells', 2021, '3:34'),
        ('Small Hours', 2022, '3:25'),
        ('Moth Waltz', 2023, '3:18'),
        ('Low Tide Radio', 2024, '3:46'),
        ('Late Ferry', 2025, '3:51'),
      ],
    );
    for (final single in sampleLibrary.singles) {
      expect((single.artistId, single.artist), (artist.id, artist.name));
      expect((single.album, single.isDownloaded), (null, false));
    }
  });

  test('every track is a FLAC file on the server, and 70 are on the device in '
      'AAC at 192 kbps', () {
    for (final track in sampleLibrary.tracks) {
      expect(
        (track.codec, track.bitDepth, track.sampleRateHz),
        ('flac', 16, 44100),
      );
      expect((
        track.downloadedCodec,
        track.downloadedBitrateKbps,
      ), track.isDownloaded ? ('aac', 192) : (null, null));
      expect((track.isDownloadDamaged, track.isStaleDownload), (false, false));
    }
    expect(
      sampleLibrary.tracks.where((track) => track.isDownloaded),
      hasLength(70),
    );
  });
}

/// What the server knows of a track.
Object _masterOf(TrackUI track) => (
  (track.uuidId, track.createdAt, track.lastUpdated, track.revision),
  (track.title, track.artist, track.album, track.albumArtist),
  (track.artistId, track.albumId, track.year, track.trackNumber),
  (track.codec, track.duration, track.bitrateKbps, track.sampleRateHz),
  (track.channels, track.bitDepth, track.masterSizeBytes),
);

Object _downloadOf(TrackUI track) => (
  (track.filePath, track.damagedFilePath, track.fileSizeBytes),
  (track.downloadedCodec, track.downloadedBitrateKbps),
  (track.downloadedQuality, track.downloadedAtRevision),
);

void _downloadTests() {
  test('a track that is given another download keeps all else, and the '
      'download is like those of the library', () {
    for (final track in sampleLibrary.tracks) {
      final same = sampleLibrary.withDownload(
        track,
        isDownloaded: track.isDownloaded,
      );
      expect(_masterOf(same), _masterOf(track));
      expect(_downloadOf(same), _downloadOf(track));

      final other = sampleLibrary.withDownload(
        track,
        isDownloaded: !track.isDownloaded,
      );
      expect(other.isDownloaded, !track.isDownloaded);
      expect(_masterOf(other), _masterOf(track));
    }

    // 'Salt Line': 201 seconds, not on the device in the library.
    final saltLine = sampleLibrary.withDownload(
      sampleLibrary.deleting.first,
      isDownloaded: true,
    );
    expect(
      (saltLine.year, saltLine.trackNumber, saltLine.revision),
      (2019, 1, 1),
    );
    expect(
      (saltLine.downloadedQuality, saltLine.fileSizeBytes),
      ('192', 201 * 24000),
    );
  });

  test('a damaged download keeps its file and what is known of it, but is not '
      'usable', () {
    final track = sampleLibrary.restOfAlbum.first;
    final damaged = sampleLibrary.withDownload(
      track,
      isDownloaded: false,
      isDamaged: true,
    );
    expect((damaged.isDownloaded, damaged.isDownloadDamaged), (false, true));
    expect(damaged.damagedFilePath, track.filePath);
    expect(
      (damaged.filePath, damaged.downloadedQuality, damaged.fileSizeBytes),
      (track.filePath, track.downloadedQuality, track.fileSizeBytes),
    );
    expect(_masterOf(damaged), _masterOf(track));
  });
}

void _playingTests() {
  test('Night Drive plays, and 7 tracks of the library follow it', () {
    final album = sampleLibrary.tracksOf(sampleLibrary.albums.first);
    expect(sampleLibrary.playing.uuidId, album[1].uuidId);

    expect(
      [
        for (final track in sampleLibrary.queue)
          (track.title, track.album, track.formattedDuration),
      ],
      [
        ('Glass Harbour', 'Glass Harbour', '3:47'),
        ('Static Bloom', 'Low Tide Hymns', '5:03'),
        ('Tidewater', 'Paper Orchard', '3:29'),
        ('Quiet Machines', 'Low Tide Hymns', '4:38'),
        ('Amber Lines', 'Cinder Road', '2:58'),
        ('Second Sky', 'Salt and Signal', '4:51'),
        ('Soft Moon', 'Salt and Signal', '3:36'),
      ],
    );
    expect(
      _idsOf(sampleLibrary.tracks),
      containsAll(_idsOf(sampleLibrary.queue)),
    );
  });

  test('the listener added the first 5 tracks of the queue, the last 2 are the '
      'rest of the album, and 3 tracks of the album are being deleted', () {
    List<String?> titlesOf(List<TrackUI> tracks) => [
      for (final track in tracks) track.title,
    ];
    expect(titlesOf(sampleLibrary.addedByListener), [
      'Glass Harbour',
      'Static Bloom',
      'Tidewater',
      'Quiet Machines',
      'Amber Lines',
    ]);
    expect(titlesOf(sampleLibrary.restOfAlbum), ['Second Sky', 'Soft Moon']);
    expect(titlesOf(sampleLibrary.deleting), [
      'Salt Line',
      'Velvet Notes',
      'Hollow Road',
    ]);

    final album = sampleLibrary.tracksOf(sampleLibrary.albums.first);
    expect(
      _idsOf(album),
      containsAll(
        _idsOf([...sampleLibrary.restOfAlbum, ...sampleLibrary.deleting]),
      ),
    );
  });
}
