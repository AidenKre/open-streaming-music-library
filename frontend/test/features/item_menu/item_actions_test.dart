import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/item_menu/item_menu_viewmodel.dart';
import 'package:frontend/models/app/destination_payloads.dart';
import 'package:frontend/models/conversion_job.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/models/playback_availability.dart';
import 'package:frontend/models/ui/track_ui.dart';

TrackUI _track({int? artistId = 4, int? albumId = 9}) => TrackUI(
  uuidId: 'a',
  createdAt: 0,
  lastUpdated: 0,
  revision: 1,
  artistId: artistId,
  albumId: albumId,
  duration: 180,
  bitrateKbps: 900,
  sampleRateHz: 44100,
  channels: 2,
  hasAlbumArt: false,
);

final _song = LibraryItemSubject(TrackScope(_track()));
const _album = LibraryItemSubject(AlbumScope(artistId: 4, albumId: 9));
const _artist = LibraryItemSubject(ArtistScope(artistId: 4));
final _entry = QueueEntrySubject(entryId: 72, scope: TrackScope(_track()));

const _job = ConversionJob(
  jobId: 5,
  uuidId: 'a',
  targetCodec: 'opus',
  targetContainer: 'ogg',
  status: ConversionQueued(),
);

/// Of [total] tracks [downloaded] are on this device; null is unknown. As in
/// the app, Convert is offered online only. With [isServerSilent] the app is
/// online and the server could not be checked.
ItemMenuFacts _facts(
  int? downloaded, {
  int total = 1,
  bool offline = false,
  bool isServerSilent = false,
  bool? offersConvert,
  ConversionJob? conversion,
  bool isDamaged = false,
  bool isCurrentEntry = false,
}) => ItemMenuFacts(
  availability: downloaded == null
      ? PlaybackAvailability.unknown(offline: offline || isServerSilent)
      : PlaybackAvailability.of(
          offline: offline || isServerSilent,
          downloaded: downloaded,
          total: total,
        ),
  downloadedCount: downloaded,
  offersConvert: offersConvert ?? !offline,
  isOffline: offline,
  conversion: conversion,
  isDamaged: isDamaged,
  isCurrentEntry: isCurrentEntry,
);

bool _isHoverAction(ItemAction action) =>
    hoverActions.any((shown) => shown.kind == action.kind);

/// Everything an action says, on one line.
String _line(ItemAction action) => [
  '${action.kind.name}: ${action.label}',
  if (_isHoverAction(action)) 'hover',
  if (action.isOff) 'off (${action.offReason})',
].join(', ');

const _playNow = [
  'play: Play',
  'playNext: Play next, hover',
  'addToQueue: + Queue, hover',
];
const _playOffline = [
  'play: Play, off (Nothing here plays offline.)',
  'playNext: Play next, hover, off (Nothing here plays offline.)',
  'addToQueue: + Queue, hover, off (Nothing here plays offline.)',
];
const _playAll = [
  'play: Play',
  'shuffle: Shuffle',
  'playNext: Play next, hover',
  'addToQueue: + Queue, hover',
];
const _playAllOffline = [
  'play: Play, off (Nothing here plays offline.)',
  'shuffle: Shuffle, off (Nothing here plays offline.)',
  'playNext: Play next, hover, off (Nothing here plays offline.)',
  'addToQueue: + Queue, hover, off (Nothing here plays offline.)',
];
const _playAllUnknownOffline = [
  'play: Play, off (null)',
  'shuffle: Shuffle, off (null)',
  'playNext: Play next, hover, off (null)',
  'addToQueue: + Queue, hover, off (null)',
];
const _goToAlbum = 'goToAlbum: Go to album';
const _goToArtist = 'goToArtist: Go to artist';
const _download = 'download: Download';
const _deleteOne = 'deleteDownload: Delete download';
const _deleteMany = 'deleteDownload: Delete downloads';
const _deleteDamaged = 'deleteDamagedFile: Delete damaged file';
const _getInfo = 'getInfo: Get info';
const _convert = 'convert: Convert';
const _remove = 'removeFromQueue: Remove from queue';

typedef _Case = (String, ItemMenuSubject, ItemMenuFacts, List<String>);

final _trackCases = <_Case>[
  (
    'a track online',
    _song,
    _facts(0),
    [..._playNow, _goToAlbum, _goToArtist, _download, _getInfo, _convert],
  ),
  (
    'a track offline',
    _song,
    _facts(0, offline: true),
    [..._playOffline, _goToAlbum, _goToArtist, _getInfo],
  ),
  (
    'a downloaded track online',
    _song,
    _facts(1),
    [..._playNow, _goToAlbum, _goToArtist, _deleteOne, _getInfo, _convert],
  ),
  (
    'a downloaded track offline',
    _song,
    _facts(1, offline: true),
    [..._playNow, _goToAlbum, _goToArtist, _deleteOne, _getInfo],
  ),
  (
    'a track without an album, which no server converts',
    LibraryItemSubject(TrackScope(_track(albumId: null))),
    _facts(0, offersConvert: false),
    [..._playNow, _goToArtist, _download, _getInfo],
  ),
  (
    'a track without an artist',
    LibraryItemSubject(TrackScope(_track(artistId: null, albumId: null))),
    _facts(0),
    [..._playNow, _download, _getInfo, _convert],
  ),
];

final _queueEntryCases = <_Case>[
  (
    'a queue entry online',
    _entry,
    _facts(1),
    [
      ..._playNow,
      _goToAlbum,
      _goToArtist,
      _deleteOne,
      _getInfo,
      _convert,
      _remove,
    ],
  ),
  (
    'a queue entry offline',
    _entry,
    _facts(0, offline: true),
    [..._playOffline, _goToAlbum, _goToArtist, _getInfo, _remove],
  ),
  (
    'the current queue entry',
    _entry,
    _facts(1, isCurrentEntry: true),
    [
      ..._playNow,
      _goToAlbum,
      _goToArtist,
      _deleteOne,
      _getInfo,
      _convert,
      '$_remove, off (This is the current track.)',
    ],
  ),
];

final _damagedCases = <_Case>[
  (
    'a damaged download online',
    _song,
    _facts(0, isDamaged: true),
    [
      ..._playNow,
      _goToAlbum,
      _goToArtist,
      'downloadAgain: Download again',
      _deleteDamaged,
      _getInfo,
      _convert,
    ],
  ),
  (
    'a damaged download offline',
    _song,
    _facts(0, offline: true, isDamaged: true),
    [
      ..._playOffline,
      _goToAlbum,
      _goToArtist,
      'downloadAgain: Download again, off (Unavailable while offline)',
      _deleteDamaged,
      _getInfo,
    ],
  ),
];

final _conversionCases = <_Case>[
  (
    'a track being converted online',
    _song,
    _facts(0, conversion: _job),
    [
      ..._playNow,
      _goToAlbum,
      _goToArtist,
      _download,
      _getInfo,
      'cancelConversion: Cancel conversion',
    ],
  ),
  (
    'a track being converted that would not be offered it again',
    _song,
    _facts(1, conversion: _job, offersConvert: false),
    [
      ..._playNow,
      _goToAlbum,
      _goToArtist,
      _deleteOne,
      _getInfo,
      'cancelConversion: Cancel conversion',
    ],
  ),
  (
    'a track being converted offline',
    _song,
    _facts(1, offline: true, conversion: _job),
    [
      ..._playNow,
      _goToAlbum,
      _goToArtist,
      _deleteOne,
      _getInfo,
      'cancelConversion: Cancel conversion, off (Unavailable while offline)',
    ],
  ),
];

final _collectionCases = <_Case>[
  (
    'an album with 0 of 12 on the device online',
    _album,
    _facts(0, total: 12),
    [..._playAll, _download, _goToArtist],
  ),
  (
    'an album with 0 of 12 on the device offline',
    _album,
    _facts(0, total: 12, offline: true),
    [..._playAllOffline, _goToArtist],
  ),
  (
    'an album with 3 of 12 on the device online',
    _album,
    _facts(3, total: 12),
    [..._playAll, _download, _deleteMany, _goToArtist],
  ),
  (
    'an album with 3 of 12 on the device offline',
    _album,
    _facts(3, total: 12, offline: true),
    [..._playAll, _deleteMany, _goToArtist],
  ),
  (
    'an album with 12 of 12 on the device online',
    _album,
    _facts(12, total: 12),
    [..._playAll, _deleteMany, _goToArtist],
  ),
  (
    'an album with 12 of 12 on the device offline',
    _album,
    _facts(12, total: 12, offline: true),
    [..._playAll, _deleteMany, _goToArtist],
  ),
  (
    'an artist online',
    _artist,
    _facts(3, total: 12),
    [..._playAll, _download, _deleteMany],
  ),
  (
    'an artist offline',
    _artist,
    _facts(3, total: 12, offline: true),
    [..._playAll, _deleteMany],
  ),
];

const _silent = 'off (Unavailable until the server answers)';

final _silentServerCases = <_Case>[
  (
    'a damaged download while the server does not answer',
    _song,
    _facts(0, isServerSilent: true, isDamaged: true, conversion: _job),
    [
      'play: Play, $_silent',
      'playNext: Play next, hover, $_silent',
      'addToQueue: + Queue, hover, $_silent',
      _goToAlbum,
      _goToArtist,
      'downloadAgain: Download again, $_silent',
      _deleteDamaged,
      _getInfo,
      'cancelConversion: Cancel conversion, $_silent',
    ],
  ),
  (
    'an album with 0 of 12 on the device while the server does not answer',
    _album,
    _facts(0, total: 12, isServerSilent: true),
    [
      'play: Play, $_silent',
      'shuffle: Shuffle, $_silent',
      'playNext: Play next, hover, $_silent',
      'addToQueue: + Queue, hover, $_silent',
      _goToArtist,
    ],
  ),
];

final _unknownCases = <_Case>[
  (
    'an album of unknown counts online',
    _album,
    _facts(null),
    [..._playAll, _download, _goToArtist],
  ),
  (
    'an album of unknown counts offline',
    _album,
    _facts(null, offline: true),
    [..._playAllUnknownOffline, _goToArtist],
  ),
  (
    'an artist of unknown counts offline',
    _artist,
    _facts(null, offline: true),
    _playAllUnknownOffline,
  ),
];

void main() {
  _listTests();
  _subjectTests();
  _hoverTests();
}

void _listTests() {
  group('the menu of', () {
    for (final (name, subject, facts, expected) in [
      ..._trackCases,
      ..._queueEntryCases,
      ..._damagedCases,
      ..._conversionCases,
      ..._collectionCases,
      ..._silentServerCases,
      ..._unknownCases,
    ]) {
      test(name, () {
        expect(buildRowActions(subject, facts).map(_line), expected);
      });
    }
  });
}

/// Names all that can have a menu. It compiles only while a list of picks is
/// not among them.
String _nameOf(ItemScope scope) => switch (scope) {
  AlbumScope() => 'album',
  ArtistScope() => 'artist',
  TrackScope() => 'track',
};

void _subjectTests() {
  test('one album, artist or track has a menu, a track in the queue too', () {
    String lastRow(ItemMenuSubject subject) =>
        buildRowActions(subject, _facts(1, total: 12)).last.label;

    expect(
      [
        for (final subject in [_album, _artist, _song, _entry])
          (_nameOf(subject.scope), lastRow(subject)),
      ],
      [
        ('album', 'Go to artist'),
        ('artist', 'Delete downloads'),
        ('track', 'Convert'),
        ('track', 'Remove from queue'),
      ],
    );
  });
}

void _hoverTests() {
  test('the marked actions are Play next and Add to queue, also after '
      'Shuffle and while they are off', () {
    for (final subject in [_song, _album, _artist, _entry]) {
      for (final offline in [false, true]) {
        final actions = buildRowActions(subject, _facts(0, offline: offline));
        expect(
          [
            for (final action in actions)
              if (_isHoverAction(action)) (action.kind, action.isOff),
          ],
          [
            (ItemActionKind.playNext, offline),
            (ItemActionKind.addToQueue, offline),
          ],
        );
      }
    }
  });
}
