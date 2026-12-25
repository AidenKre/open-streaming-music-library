import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/artist/artist.dart';
import 'package:frontend/features/artist/artist_viewmodel.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/app/sync_line.dart';
import 'package:frontend/playback/audio_dependencies.dart';
import 'package:frontend/providers/offline_mode_provider.dart';
import 'package:frontend/services/settings_service.dart';
import 'package:frontend/ui/common/cover.dart';

import '../../../helpers/fake_covers.dart';
import '../../../helpers/page_smoke.dart';
import '../../../helpers/test_offline.dart';
import '../../player/view/player_stage.dart' show longArtist, longTitle;
import 'artist_page_stage.dart';

void main() {
  _smokeTests();
}

void _smokeTests() {
  for (final (name, states) in [
    ('on the overview', _overviewStates),
    ('in a full list', _fullListStates),
  ]) {
    testWidgets('the artist page holds each of its states $name, at every '
        'width and size of text', (tester) async {
      await smokePage<ArtistState>(
        tester,
        page: const ArtistPage(artist: shownArtist),
        states: states,
        statusOf: states == _overviewStates ? (state) => state.status : null,
        moreWidths: const [320, 600, 1000],
        overridesFor: (state) => [
          ...artistFakes(state),
          coverArtCacheProvider.overrideWithValue(FakeCovers()),
          coverStyleProvider.overrideWithValue(CoverStyle.plain),
          offlineModeProvider.overrideWith(() => TestOffline(false)),
        ],
      );
    });
  }
}

const _offReason = 'Nothing here plays offline.';

final _longHeader = ArtistHeader(
  name: longArtist,
  coverArtId: null,
  facts: artistHeader(albums: 1204, singles: 1204, tracks: 12040).facts,
);

final _albums = [
  albumRow('f', longTitle, isPlaying: true),
  albumRow('e', 'Facts unknown', year: null, tracks: null),
  albumRow('d', 'Cannot play', canPlay: false),
  for (final id in ['c', 'b', 'a']) albumRow(id, 'Album $id'),
];

final _tracks = [
  trackRow('d', longTitle, album: longTitle, isPlaying: true),
  trackRow('c', 'Facts unknown', year: null, length: null),
  trackRow('b', 'Cannot play', album: 'Air', canPlay: false),
  trackRow('a', 'To download', album: 'Air', offersDownload: true),
];

/// Without years: a wide row types its year smaller where large text leaves it
/// no room beside the title, which the harness takes for a text that did not
/// grow.
final _singles = [
  trackRow('c', longTitle, year: null, isPlaying: true),
  trackRow('b', 'Facts unknown', year: null, length: null),
  trackRow('a', 'Cannot play', year: null, canPlay: false),
];

final _overviewStates = {
  'loading': withoutArtist(const LoadingStatus()),
  'gone': withoutArtist(
    const EmptyStatus(message: 'This artist is no longer in your library.'),
  ),
  'failed': withoutArtist(
    const ErrorStatus(message: artistLoadFailedMessage, canRetry: true),
  ),
  'ready': artistState(),
  'long names, a failed sync, busy': artistState(
    header: _longHeader,
    content: overviewOf(albums: _albums, singles: _tracks, tracks: _tracks),
    syncLine: const SyncFailedLine(),
    isBusy: true,
  ),
  'offline with nothing that plays': artistState(
    content: overviewOf(albums: [], singles: []),
    isOffline: true,
    canPlay: false,
    playOffReason: _offReason,
  ),
};

final _fullListStates = {
  'loading': artistState(
    status: const LoadingStatus(),
    content: fullList(.tracks, rows: []),
  ),
  for (final section in ArtistSection.values) ...{
    'all kinds of ${section.name}': artistState(
      header: _longHeader,
      content: fullList(
        section,
        rows: switch (section) {
          .albums => _albums,
          .singles => _singles,
          .tracks => _tracks,
        },
        moreStatus: const LoadingStatus(),
      ),
      syncLine: const SyncRefusedLine('Ask the owner.'),
    ),
    'no ${section.name}, offline': artistState(
      content: fullList(section, rows: []),
      isOffline: true,
      canPlay: false,
      playOffReason: _offReason,
    ),
  },
};
