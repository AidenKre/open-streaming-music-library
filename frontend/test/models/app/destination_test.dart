import 'dart:ui' show Rect;

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/destination_payloads.dart';
import 'package:frontend/models/item_kind.dart';
import 'package:frontend/models/lastfm_authorization_url.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/models/listening_stats.dart';
import 'package:frontend/models/media_kind.dart';
import 'package:frontend/models/track_selection.dart';
import 'package:frontend/models/ui/track_ui.dart';

import '../../architecture/layering_rules.dart';

// Nothing below is const: a canonical instance would equal itself by identity.

/// One destination type: [make] builds a new, equal value on every call, and
/// every entry of [others] differs from it in one field.
typedef _Case = ({Destination Function() make, List<Destination> others});

_Case _plain(Destination Function() make) => (make: make, others: []);

TrackScope _track(String uuid) => TrackScope(
  TrackUI(
    uuidId: uuid,
    createdAt: 1,
    lastUpdated: 1,
    revision: 1,
    duration: null,
    bitrateKbps: null,
    sampleRateHz: null,
    channels: null,
    hasAlbumArt: false,
  ),
);

AlbumScope _album({int artistId = 1, int albumId = 2}) =>
    AlbumScope(artistId: artistId, albumId: albumId);

DeletionRequest _deletion({
  String uuid = 'a',
  int revision = 3,
  String line = 'flac',
}) => DeletionRequest(
  [
    SelectedTrack(uuid: uuid, baseRevision: revision),
    SelectedTrack(uuid: 'z', baseRevision: 8),
  ],
  details: {
    'z': [line],
  },
);

OpenUploadReview _review({
  String batch = 'b1',
  String? runId = 'r1',
  String? startAt = 'i1',
  List<String> more = const ['b2', 'b3'],
}) => OpenUploadReview(
  batchUuid: batch,
  runId: runId,
  startAt: startAt,
  moreBatches: more,
);

OpenItemMenu _menu(ItemMenuSubject subject, [double left = 0]) =>
    OpenItemMenu(subject, Rect.fromLTWH(left, 10, 200, 48));

LastfmAuthorizationLink _authorization(String token) => LastfmAuthorizationLink(
  LastfmAuthorizationUrl.tryParse(
    'https://www.last.fm/api/auth/?api_key=k&token=$token',
  )!,
);

final List<_Case> _cases = [
  (
    make: () => OpenLibrary(
      tab: MediaKind.albums,
      downloadedOnly: true,
      pick: PickPurpose.convert,
    ),
    others: [
      OpenLibrary(
        tab: MediaKind.tracks,
        downloadedOnly: true,
        pick: PickPurpose.convert,
      ),
      OpenLibrary(tab: MediaKind.albums, pick: PickPurpose.convert),
      OpenLibrary(
        tab: MediaKind.albums,
        downloadedOnly: true,
        pick: PickPurpose.download,
      ),
      OpenLibrary(tab: MediaKind.albums, downloadedOnly: true),
    ],
  ),
  (
    make: () => OpenAlbum(_album()),
    others: [OpenAlbum(_album(albumId: 9)), OpenAlbum(_album(artistId: 9))],
  ),
  (
    make: () => OpenArtist(ArtistScope(artistId: 4)),
    others: [OpenArtist(ArtistScope(artistId: 5))],
  ),
  (
    make: OpenRecentlyPlayed.new,
    others: [OpenRecentlyPlayed(downloadedOnly: true)],
  ),
  (
    make: OpenRecentlyAdded.new,
    others: [OpenRecentlyAdded(downloadedOnly: true)],
  ),
  _plain(OpenSearch.new),
  (
    make: () => OpenSeeAll(SearchSeeAll(MediaKind.albums, query: 'q')),
    others: [
      OpenSeeAll(SearchSeeAll(MediaKind.tracks, query: 'q')),
      OpenSeeAll(SearchSeeAll(MediaKind.albums, query: 'r')),
      OpenSeeAll(RecentlyPlayedSeeAll(MediaKind.albums)),
      OpenSeeAll(RecentlyAddedSeeAll(MediaKind.albums)),
      OpenSeeAll(
        SearchSeeAll(MediaKind.albums, query: 'q'),
        downloadedOnly: true,
      ),
    ],
  ),
  (
    make: () => OpenGetInfo(_track('a')),
    others: [OpenGetInfo(_track('b')), OpenGetInfo(_album())],
  ),
  _plain(OpenEditConflict.new),
  _plain(OpenNotifications.new),
  _plain(OpenPlayer.new),
  _plain(OpenQueue.new),
  _plain(OpenSettings.new),
  _plain(OpenSyncDiagnostics.new),
  _plain(OpenIntegrations.new),
  _plain(OpenLicences.new),
  _plain(OpenUploads.new),
  (
    make: () => OpenUploadChildren(batchUuid: 'b', itemUuid: 'i'),
    others: [
      OpenUploadChildren(batchUuid: 'c', itemUuid: 'i'),
      OpenUploadChildren(batchUuid: 'b', itemUuid: 'j'),
    ],
  ),
  (
    make: _review,
    others: [
      _review(batch: 'b9'),
      _review(runId: null),
      _review(startAt: null),
      _review(more: ['b3', 'b2']),
      _review(more: ['b2']),
    ],
  ),
  _plain(OpenManageLibrary.new),
  (
    make: () => OpenDeletionReview(_deletion()),
    others: [
      OpenDeletionReview(_deletion(uuid: 'b')),
      OpenDeletionReview(_deletion(revision: 4)),
      OpenDeletionReview(_deletion(line: 'mp3')),
    ],
  ),
  _plain(OpenDeletionJobs.new),
  _plain(OpenDuplicates.new),
  _plain(OpenDownloads.new),
  _plain(OpenConversions.new),
  (
    make: () => OpenConvert(_album()),
    others: [OpenConvert(ArtistScope(artistId: 1))],
  ),
  _plain(OpenStats.new),
  (
    make: () => OpenRanking(ItemKind.artist, LocalMonthRange(2026, 11)),
    others: [
      OpenRanking(ItemKind.album, LocalMonthRange(2026, 11)),
      OpenRanking(ItemKind.artist, LocalMonthRange(2026, 10)),
    ],
  ),
  _plain(OpenChangeServer.new),
  (
    make: () => _menu(LibraryItemSubject(_track('a'))),
    others: [
      _menu(LibraryItemSubject(_track('b'))),
      _menu(LibraryItemSubject(_track('a')), 1),
      _menu(QueueEntrySubject(entryId: 1, scope: _track('a'))),
    ],
  ),
  (
    make: () => OpenExternalLink(LastfmProfileLink('ann')),
    others: [
      OpenExternalLink(LastfmProfileLink('bob')),
      OpenExternalLink(LastfmTermsLink()),
    ],
  ),
];

void _expectSameValue(Object a, Object b) {
  expect(identical(a, b), isFalse, reason: '$a');
  expect(a == b, isTrue, reason: '${a.runtimeType}');
  expect(b == a, isTrue, reason: '${a.runtimeType}');
  expect(a.hashCode, b.hashCode, reason: '${a.runtimeType}');
}

void _rankingTests() {
  test('a ranking differs by its period, and by the kind of its period', () {
    OpenRanking ranking(StatsRange range) => OpenRanking(ItemKind.track, range);

    _expectSameValue(
      ranking(LocalDayRange(DateTime.utc(2026, 6))),
      ranking(LocalDayRange(DateTime.utc(2026, 6, 1, 18))),
    );
    // The day, the week and the month all start on Monday 1 June 2026.
    final ranges = [
      LocalDayRange(DateTime.utc(2026, 6)),
      LocalWeekRange(DateTime.utc(2026, 6), firstWeekday: DateTime.monday),
      LocalMonthRange(2026, 6),
      LocalYearRange(2026),
      const LocalAllTimeRange(),
    ];
    expect(ranges.map(ranking).toSet(), hasLength(5));
  });
}

void _unnamedTabTests() {
  test('a Library without a named tab is not one on the artists', () {
    expect(OpenLibrary().tab, isNull);
    expect(OpenLibrary() == OpenLibrary(tab: MediaKind.artists), isFalse);
  });
}

void main() {
  _rankingTests();
  _unnamedTabTests();

  test('every destination type is plain value-equal data', () {
    final sampled = {for (final c in _cases) '${c.make().runtimeType}'};
    expect(sampled, appSources.subclassesOf('Destination'));

    for (final (index, c) in _cases.indexed) {
      final value = c.make();
      // A payload-free const constructor still makes a new object here.
      _expectSameValue(value, c.make());
      for (final other in c.others) {
        expect(value == other, isFalse, reason: '${value.runtimeType}');
      }
      for (final (otherIndex, different) in _cases.indexed) {
        if (otherIndex == index) continue;
        expect(value == different.make(), isFalse, reason: '$index');
      }
    }
  });

  test('a queue row menu differs by its queue entry', () {
    ItemMenuSubject entry(int id) =>
        QueueEntrySubject(entryId: id, scope: _track('a'));

    _expectSameValue(entry(7), entry(7));
    expect(entry(7) == entry(8), isFalse);
    expect(entry(7) == LibraryItemSubject(_track('a')), isFalse);
    expect(entry(7).scope, _track('a'));
  });

  test('an authorization link differs by its token', () {
    _expectSameValue(_authorization('t1'), _authorization('t1'));
    expect(_authorization('t1') == _authorization('t2'), isFalse);
  });

  test('every Last.fm link is its own value', () {
    final links = <LastfmLink>[
      LastfmCreditLink(),
      LastfmTermsLink(),
      LastfmPrivacyLink(),
      LastfmProfileLink('ann'),
      _authorization('t1'),
    ];

    expect({
      for (final link in links) '${link.runtimeType}',
    }, appSources.subclassesOf('LastfmLink'));
    expect(links.toSet(), hasLength(links.length));
  });

  test('an upload review keeps its own copy of the batches it was given', () {
    final more = ['b2', 'b3'];
    final review = _review(more: more);

    more.clear();

    expect(review, _review());
    expect(review.moreBatches.clear, throwsUnsupportedError);
  });

  test('a deletion request keeps its own copy of what it was given', () {
    final tracks = [SelectedTrack(uuid: 'a', baseRevision: 3)];
    final details = {
      'a': ['flac'],
    };
    final request = DeletionRequest(tracks, details: details);

    tracks.clear();
    details.clear();

    expect(request.tracks.single.uuid, 'a');
    expect(request.tracks.single.baseRevision, 3);
    expect(request.details['a'], ['flac']);
    expect(request.tracks.clear, throwsUnsupportedError);
  });
}
