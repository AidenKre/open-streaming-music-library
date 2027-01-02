import 'package:frontend/models/ui/album_ui.dart';
import 'package:frontend/models/ui/artist_ui.dart';
import 'package:frontend/models/ui/track_ui.dart';

/// The library that the approved drawings of the app show, so that a picture of
/// a page can be laid beside its drawing.
final sampleLibrary = SampleLibrary._();

/// Every name, year, length and number is as drawn, and the same each time. The
/// ids are made up.
///
/// The albums and the singles were added one after the other, the last of each
/// at [nowUtcMs] or a day before.
///
/// The tracks are FLAC files of 16 bit and 44.1 kHz. Some are on the device, in
/// AAC at 192 kbps, so that most albums are there in part.
final class SampleLibrary {
  SampleLibrary._();

  /// The Last.fm account of the listener.
  static const lastfmAccount = 'mira_listens';

  /// A minute after the newest album was added, in UTC milliseconds since 1970:
  /// the same day in every time zone.
  static const nowUtcMs = (_newestAddedAt + 60) * 1000;

  /// The 6 artists, in the order of the drawing.
  List<ArtistUI> get artists => _artists;

  /// The 23 albums, in the order of the drawing. The singles are in none.
  List<AlbumUI> get albums => _albums;

  /// The tracks of [album], one of [albums], in its order.
  List<TrackUI> tracksOf(AlbumUI album) => _tracksByAlbum[album.id]!;

  /// The 7 singles, all by the first artist, the oldest first. Each has a year
  /// and no [TrackUI.album]; none is on the device.
  List<TrackUI> get singles => _singles;

  /// All 219 tracks: the 212 of [albums], one album after the other, and then
  /// [singles].
  List<TrackUI> get tracks => _tracks;

  /// The track that plays: 'Night Drive', of the album 'Salt and Signal', which
  /// was started shuffled.
  TrackUI get playing => _trackCalled('Night Drive');

  /// The 7 tracks that follow [playing]: [addedByListener], then [restOfAlbum].
  List<TrackUI> get queue => _queue;

  /// The 5 tracks that the listener added to the queue.
  List<TrackUI> get addedByListener => _addedByListener;

  /// The 2 tracks of the album of [playing] that are still to come.
  List<TrackUI> get restOfAlbum => _restOfAlbum;

  /// The 3 tracks of the first album that the listener deletes.
  List<TrackUI> get deleting => _deleting;

  /// [track], one of [tracks], with a download on the device or without. One
  /// that [isDamaged] is there too, but is no usable download.
  TrackUI withDownload(
    TrackUI track, {
    required bool isDownloaded,
    bool isDamaged = false,
  }) => _track(
    (
      title: track.title!,
      seconds: track.duration!.toInt(),
      isDownloaded: isDownloaded,
    ),
    uuid: track.uuidId,
    artist: _Artist.values.firstWhere((it) => it.id == track.artistId),
    album: _albums.where((it) => it.id == track.albumId).firstOrNull,
    number: track.trackNumber,
    times: (year: track.year!, addedAt: track.createdAt),
    isDamaged: isDamaged,
  );

  final _artists = List<ArtistUI>.unmodifiable([
    for (final artist in _Artist.values)
      ArtistUI(id: artist.id, name: artist.name),
  ]);

  final _albums = List<AlbumUI>.unmodifiable([
    for (final (index, album) in _drawnAlbums.indexed)
      AlbumUI(
        id: index + 1,
        name: album.title,
        artist: album.artist.name,
        artistId: album.artist.id,
        year: album.year,
      ),
  ]);

  late final _tracksByAlbum = _tracksOfAlbums(_albums);

  late final _singles = List<TrackUI>.unmodifiable([
    for (final (index, (title, year, seconds)) in _drawnSingles.indexed)
      _track(
        (title: title, seconds: seconds, isDownloaded: false),
        uuid: 'sample-single-${index + 1}',
        artist: _Artist.miraVelde,
        times: (
          year: year,
          addedAt: _addedAt(daysAgo: _square(_drawnSingles.length - index)),
        ),
      ),
  ]);

  late final _tracks = List<TrackUI>.unmodifiable([
    for (final album in _albums) ...tracksOf(album),
    ..._singles,
  ]);

  late final _queue = List<TrackUI>.unmodifiable([
    ...addedByListener,
    ...restOfAlbum,
  ]);

  late final _addedByListener = _tracksCalled(const [
    'Glass Harbour',
    'Static Bloom',
    'Tidewater',
    'Quiet Machines',
    'Amber Lines',
  ]);

  late final _restOfAlbum = _tracksCalled(const ['Second Sky', 'Soft Moon']);

  late final _deleting = _tracksCalled(const [
    'Salt Line',
    'Velvet Notes',
    'Hollow Road',
  ]);

  List<TrackUI> _tracksCalled(List<String> titles) =>
      List.unmodifiable(titles.map(_trackCalled));

  TrackUI _trackCalled(String title) =>
      _tracks.firstWhere((track) => track.title == title);
}

/// The tracks of each of [albums], by its id. A track that the drawing does not
/// name gets the next free title; its length and whether it is on the device
/// follow from its place, as in the drawing.
Map<int, List<TrackUI>> _tracksOfAlbums(List<AlbumUI> albums) {
  final titles = _freeTitles().iterator;
  _DrawnTrack unnamedAt(int album, int place) {
    titles.moveNext();
    return (
      title: titles.current,
      seconds: 130 + ((21 + album) * 37 + place * 53) % 170,
      isDownloaded: (album + place) % 3 == 0,
    );
  }

  List<TrackUI> tracksOf(int index, AlbumUI album) {
    final _DrawnAlbum(:artist, :year, :trackCount, :named) =
        _drawnAlbums[index];
    return List.unmodifiable([
      for (var place = 0; place < trackCount; place++)
        _track(
          named[place] ?? unnamedAt(index, place),
          uuid: 'sample-album-${album.id}-${place + 1}',
          artist: artist,
          album: album,
          number: place + 1,
          times: (
            year: year,
            addedAt: _addedAt(
              daysAgo: _square(_drawnAlbums.length - 1 - index),
            ),
          ),
        ),
    ]);
  }

  return {
    for (final (index, album) in albums.indexed)
      album.id: tracksOf(index, album),
  };
}

TrackUI _track(
  _DrawnTrack drawn, {
  required String uuid,
  required _Artist artist,
  AlbumUI? album,
  int? number,
  required ({int year, int addedAt}) times,
  bool isDamaged = false,
}) {
  final (:title, :seconds, :isDownloaded) = drawn;
  final path = '$uuid.m4a';
  final hasFile = isDownloaded || isDamaged;
  int bytesAt(int kbps) => kbps * 1000 ~/ 8 * seconds;
  return TrackUI(
    uuidId: uuid,
    createdAt: times.addedAt,
    lastUpdated: times.addedAt,
    revision: 1,
    title: title,
    artist: artist.name,
    album: album?.name,
    albumArtist: artist.name,
    artistId: artist.id,
    albumId: album?.id,
    year: times.year,
    trackNumber: number,
    codec: 'flac',
    duration: seconds.toDouble(),
    bitrateKbps: _flacKbps.toDouble(),
    sampleRateHz: 44100,
    channels: 2,
    bitDepth: 16,
    masterSizeBytes: bytesAt(_flacKbps),
    hasAlbumArt: false,
    filePath: hasFile ? path : null,
    damagedFilePath: isDamaged ? path : null,
    downloadedCodec: hasFile ? 'aac' : null,
    downloadedBitrateKbps: hasFile ? _downloadKbps : null,
    downloadedQuality: hasFile ? '$_downloadKbps' : null,
    downloadedAtRevision: hasFile ? 1 : null,
    fileSizeBytes: hasFile ? bytesAt(_downloadKbps) : null,
  );
}

const _flacKbps = 960;
const _downloadKbps = 192;

/// In seconds since 1970.
const _newestAddedAt = 1760000000;

int _addedAt({required int daysAgo}) => _newestAddedAt - daysAgo * 24 * 3600;

/// The older an item is, the more days lie between it and the next.
int _square(int place) => place * place;

enum _Artist {
  miraVelde('Mira Velde'),
  lanternCoast('Lantern Coast'),
  theQuietEngines('The Quiet Engines'),
  odaBrink('Oda Brink'),
  halcyonPier('Halcyon Pier'),
  tesselGrey('Tessel Grey');

  const _Artist(this.name);

  final String name;

  int get id => index + 1;
}

typedef _DrawnTrack = ({String title, int seconds, bool isDownloaded});

class _DrawnAlbum {
  const _DrawnAlbum(
    this.title,
    this.artist,
    this.year,
    this.trackCount, {
    this.named = const {},
  });

  final String title;
  final _Artist artist;
  final int year;
  final int trackCount;

  /// The tracks that the drawing names, by their place from 0.
  final Map<int, _DrawnTrack> named;
}

const _drawnAlbums = [
  _DrawnAlbum(
    'Salt and Signal',
    .miraVelde,
    2019,
    11,
    named: {
      0: (title: 'Salt Line', seconds: 201, isDownloaded: false),
      1: (title: 'Night Drive', seconds: 252, isDownloaded: false),
      5: (title: 'Second Sky', seconds: 291, isDownloaded: true),
    },
  ),
  _DrawnAlbum('Paper Hearts', .miraVelde, 2020, 9),
  _DrawnAlbum('Quiet Hours', .miraVelde, 2022, 10),
  _DrawnAlbum('Night Glass', .miraVelde, 2024, 8),
  _DrawnAlbum(
    'Paper Orchard',
    .lanternCoast,
    2021,
    9,
    named: {
      0: (title: 'Tidewater', seconds: 209, isDownloaded: true),
      1: (title: 'Hollow Season', seconds: 235, isDownloaded: false),
      2: (title: 'Orchard Rain', seconds: 262, isDownloaded: false),
    },
  ),
  _DrawnAlbum('Hollow Season', .lanternCoast, 2023, 8),
  _DrawnAlbum(
    'Low Tide Hymns',
    .theQuietEngines,
    2016,
    12,
    named: {
      2: (title: 'Static Bloom', seconds: 303, isDownloaded: false),
      4: (title: 'Quiet Machines', seconds: 278, isDownloaded: false),
    },
  ),
  _DrawnAlbum('Signal Drift', .theQuietEngines, 2018, 7),
  _DrawnAlbum('Dial Tone', .theQuietEngines, 2020, 7),
  _DrawnAlbum(
    'Cinder Road',
    .odaBrink,
    2023,
    9,
    named: {
      0: (title: 'Amber Lines', seconds: 178, isDownloaded: false),
      1: (title: 'Cinder Road', seconds: 216, isDownloaded: false),
    },
  ),
  _DrawnAlbum(
    'Glass Harbour',
    .halcyonPier,
    2018,
    10,
    named: {
      0: (title: 'Glass Harbour', seconds: 227, isDownloaded: true),
      3: (title: 'Pale Radio', seconds: 246, isDownloaded: false),
    },
  ),
  _DrawnAlbum('Pale Light', .halcyonPier, 2019, 9),
  _DrawnAlbum('Harbour Lights', .halcyonPier, 2021, 9),
  _DrawnAlbum('Tidal Glass', .halcyonPier, 2022, 8),
  _DrawnAlbum('Lamp Row', .halcyonPier, 2024, 8),
  _DrawnAlbum(
    'Northbound Light',
    .tesselGrey,
    2024,
    8,
    named: {0: (title: 'Northbound', seconds: 194, isDownloaded: false)},
  ),
  _DrawnAlbum('Grey Weather', .tesselGrey, 2025, 6),
  _DrawnAlbum('Ferry Songs', .odaBrink, 2022, 11),
  _DrawnAlbum('Weather Report', .tesselGrey, 2023, 10),
  _DrawnAlbum('Two Lamps', .lanternCoast, 2020, 11),
  _DrawnAlbum('Long Division', .theQuietEngines, 2021, 11),
  _DrawnAlbum('Signal Fires', .halcyonPier, 2025, 10),
  _DrawnAlbum('White Room', .miraVelde, 2025, 11),
];

/// Title, year and seconds.
const _drawnSingles = [
  ('Tin Lantern', 2019, 187),
  ('North Window', 2020, 243),
  ('Harbour Bells', 2021, 214),
  ('Small Hours', 2022, 205),
  ('Moth Waltz', 2023, 198),
  ('Low Tide Radio', 2024, 226),
  ('Late Ferry', 2025, 231),
];

/// Titles of two words, no two alike and none that [_drawnAlbums] names, in the
/// order in which the drawing gives them out.
Iterable<String> _freeTitles() sync* {
  final taken = {
    for (final album in _drawnAlbums)
      for (final track in album.named.values) track.title,
  };
  for (var i = 0; ; i++) {
    final first = _firstWords[(i * 7 + 3) % _firstWords.length];
    final second = _secondWords[(i * 11 + i ~/ 24 + 5) % _secondWords.length];
    final title = '$first $second';
    if (taken.add(title)) yield title;
  }
}

const _firstWords = [
  'Amber', 'Slow', 'Copper', 'Velvet', 'Blue', 'Late', //
  'Silver', 'Distant', 'Still', 'Long', 'Soft', 'Bright',
  'Winter', 'Morning', 'Iron', 'Open', 'Paper', 'Hollow',
  'Tall', 'Low', 'Clear', 'Dust', 'Lantern', 'Pale',
];
const _secondWords = [
  'Lines', 'Tide', 'Sky', 'Road', 'Gate', 'Notes', //
  'Bus', 'Shore', 'Air', 'Fade', 'Engine', 'Field',
  'Radio', 'Bridge', 'Garden', 'Hour', 'Moon', 'Rain',
  'Signal', 'Light', 'Water', 'Home', 'Grass', 'Static',
];
