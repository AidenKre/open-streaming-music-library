import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/library/library.dart';
import 'package:frontend/features/library/library_viewmodel.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/app/sync_line.dart';
import 'package:frontend/models/condition_texts.dart';
import 'package:frontend/models/library_shuffle.dart';
import 'package:frontend/models/ui/collection_download.dart';
import 'package:frontend/models/ui/library_row.dart';
import 'package:frontend/playback/audio_dependencies.dart';
import 'package:frontend/providers/offline_mode_provider.dart';
import 'package:frontend/services/settings_service.dart';
import 'package:frontend/ui/common/cover.dart';

import '../../../helpers/fake_covers.dart';
import '../../../helpers/page_smoke.dart';
import '../../../helpers/test_offline.dart';
import '../../player/view/player_stage.dart' show longArtist, longTitle;
import 'library_page_stage.dart';

void main() {
  _smokeTests();
}

void _smokeTests() {
  for (final (name, states) in [
    ('in each state of its list', _listStates),
    ('with every kind of row', _rowStates),
  ]) {
    testWidgets('the library page holds $name, at every width and size of '
        'text', (tester) async {
      await smokePage<LibraryState>(
        tester,
        page: const LibraryPage(),
        states: states,
        statusOf: states == _listStates ? (state) => state.status : null,
        moreWidths: const [320, 1000],
        overridesFor: (state) => [
          ...libraryFakes(state),
          coverArtCacheProvider.overrideWithValue(FakeCovers()),
          coverStyleProvider.overrideWithValue(CoverStyle.plain),
          offlineModeProvider.overrideWith(() => TestOffline(false)),
        ],
      );
    });
  }
}

const _offReason = 'Nothing here plays offline.';

final _listStates = {
  'loading': withoutRows(const LoadingStatus()),
  'empty': withoutRows(const EmptyStatus(), counts: noCounts),
  'no match': withoutRows(
    const EmptyStatus(message: 'No results for “$longTitle”.'),
    tab: .albums,
    searchText: longTitle,
    counts: noCounts,
  ),
  'failed': withoutRows(
    const ErrorStatus(message: "Couldn't load your library.", canRetry: true),
  ),
  'ready': libraryState(),
  'singles': libraryState(tab: .singles),
  'tracks': libraryState(tab: .tracks),
  'more is read': libraryState(
    tab: .albums,
    syncLine: const SyncingLine(),
    moreStatus: const LoadingStatus(),
  ),
  'more could not be read': libraryState(
    syncLine: const SyncFailedLine(),
    moreStatus: const ErrorStatus(
      message: libraryRowsFailedMessage,
      canRetry: true,
    ),
  ),
};

/// Rows of every kind there is, with long names among them.
List<LibraryRow> _everyArtist() => [
  artistRow('a', longArtist, facts: factsOf(albums: 1204, singles: 1204)),
  artistRow('b', 'Without facts', download: null),
  artistRow(
    'c',
    'Downloads',
    isPlaying: true,
    facts: factsOf(seconds: null),
    download: const CollectionDownloading(counts: (saved: 3, total: 12)),
  ),
  artistRow('d', 'Cannot play', canPlay: false, facts: factsOf(albums: 0)),
];

final _rowStates = {
  'every kind of artist, busy': libraryState(
    rows: _everyArtist(),
    isBusy: true,
  ),
  'every kind of album, offline': libraryState(
    tab: .albums,
    rows: [
      albumRow('a', longTitle, artist: longArtist, isPlaying: true),
      albumRow('b', 'Without an artist', artist: null, download: null),
      albumRow('c', 'Downloaded', download: const CollectionDownloaded()),
      albumRow('d', 'Cannot play', canPlay: false),
    ],
    isDownloadedOnly: true,
    canPlay: false,
    playOffReason: _offReason,
    canRefresh: false,
    shuffleLibrary: const LibraryShuffle(
      label: 'Shuffle downloaded',
      offReason: _offReason,
    ),
  ),
  'large numbers, and a sync that is refused': libraryState(
    counts: {
      for (final MapEntry(:key, :value) in approvedCounts.entries)
        key: value * 10000,
    },
    syncLine: const SyncRefusedLine('Ask the owner.'),
  ),
  'nothing to shuffle, and a restored server': libraryState(
    shuffleLibrary: null,
    syncLine: const ServerRestoredLine(),
  ),
};
