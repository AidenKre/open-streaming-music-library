import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/recently_added/recently_added.dart';
import 'package:frontend/features/recently_added/recently_added_viewmodel.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/app/sync_line.dart';
import 'package:frontend/models/condition_texts.dart';
import 'package:frontend/playback/audio_dependencies.dart';
import 'package:frontend/providers/offline_mode_provider.dart';
import 'package:frontend/services/settings_service.dart';
import 'package:frontend/ui/common/cover.dart';

import '../../../helpers/fake_covers.dart';
import '../../../helpers/page_smoke.dart';
import '../../../helpers/test_offline.dart';
import '../../player/view/player_stage.dart' show longArtist, longTitle;
import 'recently_added_page_stage.dart';

void main() {
  _smokeTests();
}

void _smokeTests() {
  for (final (name, states) in [
    ('on All', _overviewStates),
    ('on a tab', _listStates),
  ]) {
    testWidgets('the page holds each of its states $name, at every width and '
        'size of text', (tester) async {
      await smokePage<RecentlyAddedState>(
        tester,
        page: const RecentlyAddedPage(),
        states: states,
        statusOf: states == _overviewStates ? (state) => state.status : null,
        moreWidths: const [320, 600, 1000],
        overridesFor: (state) => [
          ...addedFakes(state),
          coverArtCacheProvider.overrideWithValue(FakeCovers()),
          coverStyleProvider.overrideWithValue(CoverStyle.plain),
          offlineModeProvider.overrideWith(() => TestOffline(false)),
        ],
      );
    });
  }
}

const _moreFailed = ErrorStatus(
  message: libraryRowsFailedMessage,
  canRetry: true,
);

// In large text what a wide row says at its right goes below its title where
// the actions leave no room for it, and the letters are smaller there. So those
// with more than a short time have no actions: nothing of them can play.

final _artists = [
  artistRow('c', longArtist, isPlaying: true, when: '3 weeks ago'),
  artistRow('b', 'Cannot play', canPlay: false),
  artistRow('a', 'Ann'),
];

final _restingArtists = [
  artistRow('b', longArtist, isPlaying: true, canPlay: false, when: 'today'),
  artistRow('a', 'Ann', canPlay: false, when: 'today'),
];

final _albums = [
  albumRow('d', longTitle, isPlaying: true, artist: longArtist),
  albumRow('c', 'Facts unknown', artist: null, year: null, tracks: null),
  albumRow('b', 'Cannot play', canPlay: false),
  albumRow('a', 'Ann', when: '3 weeks ago'),
];

final _restingAlbums = [
  albumRow('d', longTitle, artist: longArtist, canPlay: false, when: 'today'),
  albumRow(
    'c',
    'Facts unknown',
    artist: null,
    year: null,
    tracks: null,
    canPlay: false,
    when: 'today',
  ),
];

final _songs = [
  trackRow('d', longTitle, artist: longArtist),
  trackRow('c', 'Facts unknown', artist: null),
  trackRow('b', 'Cannot play', album: longTitle, canPlay: false),
];

final _overviewStates = {
  'loading': withoutRows(const LoadingStatus()),
  'no music': withoutRows(const EmptyStatus()),
  'nothing downloaded': withoutRows(
    const EmptyStatus(message: 'No downloaded music'),
    isDownloadedOnly: true,
  ),
  'failed': withoutRows(
    const ErrorStatus(message: libraryLoadFailedMessage, canRetry: true),
  ),
  'ready': addedState(),
  'long names, a failed sync, busy': addedState(
    content: overviewOf(
      artists: _artists,
      albums: _albums,
      singles: _songs,
      tracks: _songs,
    ),
    syncLine: const SyncFailedLine(),
    moreStatus: _moreFailed,
    count: 12040,
    isBusy: true,
  ),
};

final _listStates = {
  'artists': addedState(
    content: listOf(.artists, rows: _restingArtists),
    moreStatus: const LoadingStatus(),
  ),
  'albums, a restored server': addedState(
    content: listOf(.albums, rows: _restingAlbums),
    syncLine: const ServerRestoredLine(),
  ),
  'singles by title': addedState(
    content: listOf(.singles, sort: .title, rows: _songs),
    moreStatus: _moreFailed,
  ),
  'tracks, none can play': addedState(
    content: listOf(.tracks, rows: _songs),
    isDownloadedOnly: true,
    canPlay: false,
    playOffReason: 'Nothing here plays offline.',
  ),
};
