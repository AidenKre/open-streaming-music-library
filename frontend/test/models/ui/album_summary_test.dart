import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/ui/album_summary.dart';
import 'package:frontend/models/ui/album_ui.dart';

void main() {
  test('a summary that differs in one value is not equal', () {
    final base = _summary();

    for (final (name, changed) in [
      ('id', _summary(album: _album(id: 9))),
      ('name', _summary(album: _album(name: 'Water'))),
      ('artist', _summary(album: _album(artist: 'Bea'))),
      ('artistId', _summary(album: _album(artistId: 4))),
      ('year', _summary(album: _album(year: 2024))),
      ('isSingleGrouping', _summary(album: _album(isSingleGrouping: true))),
      ('coverArtId', _summary(album: _album(coverArtId: 71))),
      ('trackCount', _summary(trackCount: 11)),
      ('duration', _summary(duration: 1800.25)),
      ('codec', _summary(codec: 'mp3')),
      ('sampleRateHz', _summary(sampleRateHz: 44100)),
      ('downloadedCount', _summary(downloadedCount: 5)),
      ('downloadedBytes', _summary(downloadedBytes: 5000)),
      ('downloadedQuality', _summary(downloadedQuality: '128')),
    ]) {
      expect(changed, isNot(base), reason: name);
    }
    expect(_summary(), base);
  });
}

AlbumUI _album({
  int id = 8,
  String name = 'Air',
  String artist = 'Ann',
  int artistId = 3,
  int year = 1999,
  bool isSingleGrouping = false,
  int coverArtId = 70,
}) => AlbumUI(
  id: id,
  name: name,
  artist: artist,
  artistId: artistId,
  year: year,
  isSingleGrouping: isSingleGrouping,
  coverArtId: coverArtId,
);

AlbumSummary _summary({
  AlbumUI? album,
  int trackCount = 10,
  double duration = 1800.5,
  String codec = 'flac',
  int sampleRateHz = 48000,
  int downloadedCount = 4,
  int downloadedBytes = 4000,
  String downloadedQuality = '320',
}) => AlbumSummary(
  album: album ?? _album(),
  trackCount: trackCount,
  duration: duration,
  codec: codec,
  sampleRateHz: sampleRateHz,
  downloadedCount: downloadedCount,
  downloadedBytes: downloadedBytes,
  downloadedQuality: downloadedQuality,
);
