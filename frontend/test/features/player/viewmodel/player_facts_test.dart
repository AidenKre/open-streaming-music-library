import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/player/player_viewmodel.dart';
import 'package:frontend/features/player/viewmodel/build_player_facts.dart';
import 'package:frontend/models/ui/album_summary.dart';
import 'package:frontend/models/ui/album_ui.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/playback/audio_providers.dart';
import 'package:frontend/playback/playing_sound.dart';
import 'package:frontend/playback/stream_uris.dart';
import 'package:frontend/providers/providers.dart';

import '../../../helpers/activity_fakes.dart' show testValue;
import '../player_harness.dart';

/// What the page of the player says of the track beside its names.
void main() {
  _formatTests();
  _placeTests();
  _followedTests();
}

Uri _stream([String? quality]) => buildTrackStreamUri(
  'https://music.example/api',
  'night',
  quality: quality,
  fileVersion: 3,
  mediaToken: 'secret',
);

final _file = Uri.file('/music/night.m4a');

TrackUI _flac({int? sampleRateHz = 44100, String? downloadedQuality}) =>
    playerTrack(
      'night',
      codec: 'flac',
      sampleRateHz: sampleRateHz,
      bitrateKbps: 1411,
      downloadedQuality: downloadedQuality,
    );

TrackUI _mp3(double? bitrateKbps) => playerTrack(
  'night',
  codec: 'mp3',
  sampleRateHz: 48000,
  bitrateKbps: bitrateKbps,
);

void _formatTests() {
  for (final (name, track, address, format) in [
    ('a stream of the original', _flac(), _stream(), 'FLAC · 44.1 kHz'),
    ('one of an unknown rate', _flac(sampleRateHz: null), _stream(), 'FLAC'),
    (
      'one of an unknown codec',
      playerTrack('night', sampleRateHz: 48000),
      _stream(),
      '48 kHz',
    ),
    ('a track that tells nothing', playerTrack('night'), _stream(), null),
    ('a stream that is converted', _flac(), _stream('192'), 'AAC · 192 kbps'),
    (
      'a preset for which the file is sent as it is',
      _mp3(128),
      _stream('192'),
      'MP3 · 48 kHz',
    ),
    ('a file above the preset', _mp3(320), _stream('192'), 'AAC · 192 kbps'),
    (
      'a downloaded copy',
      _flac(downloadedQuality: '192'),
      _file,
      'Downloaded copy · 192 kbps',
    ),
    (
      'a copy in the original quality',
      _flac(downloadedQuality: 'original'),
      _file,
      'Downloaded copy · Original',
    ),
    ('a copy of an unknown quality', _flac(), _file, 'Downloaded copy'),
    (
      'a downloaded track that streams',
      _flac(downloadedQuality: '192'),
      _stream('320'),
      'AAC · 320 kbps',
    ),
    ('nothing heard yet', _flac(), null, null),
  ]) {
    test('the format of $name is ${format ?? 'left out'}', () {
      expect(heardFormat(track, address), format);
    });
  }
}

/// An album with the id 7 or 4: the names sort the other way round.
AlbumSummary _album(
  int id, {
  String? name,
  String? artist,
  int? year,
  int trackCount = 11,
  double? duration = 2437,
  bool isSingles = false,
}) => AlbumSummary(
  album: AlbumUI(
    id: id,
    name: name,
    artist: artist,
    artistId: 5,
    year: year,
    isSingleGrouping: isSingles,
  ),
  trackCount: trackCount,
  duration: duration,
  codec: 'flac',
  sampleRateHz: 44100,
  downloadedCount: 0,
  downloadedBytes: null,
  downloadedQuality: null,
);

void _placeTests() {
  for (final (name, number, disc, trackCount, place) in [
    ('a track of its album', 2, 1, 11, 'Track 2 of 11'),
    ('the last track', 11, null, 11, 'Track 11 of 11'),
    ('an unknown number', null, 1, 11, null),
    ('an unknown album', 2, 1, null, null),
    ('a number past the end', 12, 1, 11, null),
    ('a number of zero', 0, 1, 11, null),
    // Its number begins again on each disc.
    ('a track of the second disc', 2, 2, 11, null),
  ]) {
    test('the place of $name is ${place ?? 'left out'}', () {
      final track = playerTrack('night', number: number, disc: disc);
      final summary = trackCount == null
          ? null
          : _album(7, trackCount: trackCount);
      expect(placeInAlbum(track, summary), place);
    });
  }

  test('of an album that is known in part only the known facts are left', () {
    expect(factsOfAlbum(_album(7, trackCount: 1, duration: null)), ['1 track']);
    expect(factsOfAlbum(null), isEmpty);
  });

  test('a single has no place among the singles of its artist, and no facts of '
      'an album', () {
    final singles = _album(7, artist: 'Mira Velde', isSingles: true);
    expect(placeInAlbum(playerTrack('night', number: 1), singles), isNull);
    expect(factsOfAlbum(singles), isEmpty);
  });
}

final _nightDrive = playerTrack(
  'night',
  albumId: 7,
  artistId: 5,
  number: 2,
  codec: 'flac',
);
final _tidewater = playerTrack(
  'tide',
  albumId: 4,
  artistId: 5,
  number: 3,
  codec: 'mp3',
);

final _salt = _album(
  7,
  name: 'Salt and Signal',
  artist: 'Mira Velde',
  year: 2019,
);
final _brine = _album(
  4,
  name: 'Brine',
  artist: 'Lantern Coast',
  year: 2003,
  trackCount: 3,
);

PlayingSound _soundOf(TrackUI track) =>
    PlayingSound(id: 1, itemId: 1, trackUuid: track.uuidId, address: _stream());

/// The facts of what a player plays, with albums that are read when the test
/// says so.
class _FollowedFacts {
  _FollowedFacts() {
    _harness.container.listen(
      playerFactsProvider,
      (_, now) => told.add(now),
      fireImmediately: true,
    );
    addTearDown(() {
      for (final read in _reads.values) {
        read.close().ignore();
      }
    });
  }

  final told = <PlayerFacts>[];
  final _reads = {
    for (final album in [7, 4]) album: StreamController<AlbumSummary?>(),
  };
  final _sound = testValue<PlayingSound?>(_soundOf(_nightDrive));

  late final _harness = PlayerHarness(
    playing: playingAt(Duration.zero, track: _nightDrive, itemId: 5),
    overrides: [
      albumSummaryProvider.overrideWith(
        (_, album) => _reads[album.albumId]!.stream,
      ),
      playingSoundProvider.overrideWithBuild((ref, _) => ref.watch(_sound)),
    ],
  );

  PlayerFacts get _now => _harness.container.read(playerFactsProvider);

  Future<void> read(AlbumSummary summary) {
    _reads[summary.album.id]!.add(summary);
    return _harness.until(
      albumSummaryProvider(summary.scope).select((read) => read.value),
      summary,
    );
  }

  Future<PlayerFacts> play(TrackUI track) async {
    await _harness.report(playingAt(Duration.zero, track: track, itemId: 6));
    return _now;
  }

  Future<PlayerFacts> hear(TrackUI track) async {
    _harness.container.read(_sound.notifier).set(_soundOf(track));
    await _harness.container.pump();
    return _now;
  }
}

void _followedTests() {
  test('the facts follow a skip to another album, and have nothing of the '
      'album and the sound before while the new ones are awaited', () async {
    final facts = _FollowedFacts();
    await facts.read(_salt);
    await facts._harness.container.pump();
    const night = PlayerFacts(
      format: 'FLAC',
      // The fifth entry of the queue.
      place: 'Track 2 of 11',
      album: ['Mira Velde', '2019', '11 tracks', '41 min'],
    );
    expect(facts._now, night);

    facts.told.clear();
    const nothing = PlayerFacts(format: null, place: null, album: []);
    expect(await facts.play(_tidewater), nothing);
    expect((await facts.hear(_tidewater)).format, 'MP3');
    await facts.read(_brine);
    await facts._harness.container.pump();

    expect(facts.told.last.place, 'Track 3 of 3');
    expect(facts.told.last.album, [
      'Lantern Coast',
      '2003',
      '3 tracks',
      '41 min',
    ]);
    for (final PlayerFacts(:format, :place, :album) in facts.told) {
      expect(format, isNot('FLAC'));
      expect(place, isNot('Track 2 of 11'));
      expect(album, isNot(contains('Mira Velde')));
    }
  });

  test('a track without an album has no facts of one', () async {
    final facts = _FollowedFacts();
    await facts.read(_salt);
    final now = await facts.play(playerTrack('loose', artistId: 5, number: 2));
    expect(now.place, isNull);
    expect(now.album, isEmpty);
  });
}
