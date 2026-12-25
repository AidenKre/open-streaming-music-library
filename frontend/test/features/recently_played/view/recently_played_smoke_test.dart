import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/recently_played/recently_played.dart';
import 'package:frontend/features/recently_played/recently_played_viewmodel.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/app/sync_line.dart';
import 'package:frontend/models/media_kind.dart';
import 'package:frontend/models/ui/collection_download.dart';
import 'package:frontend/playback/audio_dependencies.dart';
import 'package:frontend/providers/offline_mode_provider.dart';
import 'package:frontend/services/settings_service.dart';
import 'package:frontend/ui/common/cover.dart';

import '../../../helpers/fake_covers.dart';
import '../../../helpers/page_smoke.dart';
import '../../../helpers/test_offline.dart';
import '../../player/view/player_stage.dart' show longArtist, longTitle;
import 'recently_played_stage.dart';

void main() {
  _smokeTests();
}

const _loading = LoadingStatus();
const _empty = EmptyStatus(message: noDownloadedRecentsMessage);
const _failed = ErrorStatus(
  message: recentlyPlayedLoadFailedMessage,
  canRetry: true,
);
const _updateFailed = ErrorStatus(
  message: recentlyPlayedUpdateFailedMessage,
  canRetry: true,
);

/// Five rows of [kind] and eight tracks, with long names, among them one that
/// plays and one that cannot.
PlayedList _longList(MediaKind kind) => playedList(
  kind,
  rows: [
    for (
      var number = 1;
      number <= RecentlyPlayedOverview.sectionLength(kind);
      number++
    )
      switch (kind) {
        .artists => PlayedRow(
          artistRow('$number', longArtist, isPlaying: number == 1),
          detail: '1,204 plays',
        ),
        .albums => PlayedRow(
          albumRow(
            '$number',
            longTitle,
            artist: number == 2 ? null : longArtist,
            canPlay: number != 3,
            isPlaying: number == 1,
            download: const CollectionDownloading(
              counts: (saved: 3, total: 12),
            ),
          ),
          detail: null,
        ),
        .singles || .tracks => PlayedRow(
          trackRow(
            '$number',
            longTitle,
            artist: longArtist,
            album: kind == .tracks ? longTitle : null,
            canPlay: number != 3,
            isPlaying: number == 1,
          ),
          detail: number == 1 ? 'Playing' : 'September 2025',
        ),
      },
  ],
);

Map<String, RecentlyPlayedState> _overviewStates() => {
  'loading': withoutRows(overview, _loading),
  'empty': withoutRows(overview, _empty, isDownloadedOnly: true),
  'failed': withoutRows(overview, _failed),
  'ready': playedState(fourLists()),
  'long names': playedState([
    for (final kind in MediaKind.values) _longList(kind),
  ], alwaysShowsRowMenu: true),
  'one of each status, and a failed sync': playedState([
    playedList(.artists, status: _loading),
    playedList(.albums, status: _empty),
    playedList(.singles, status: _failed),
    playedList(.tracks, failedUpdate: _updateFailed),
  ], syncLine: const SyncFailedLine()),
  'nothing can play, offline': playedState(
    fourLists(),
    canPlay: false,
    playOffReason: 'Nothing here plays offline.',
    canRefresh: false,
  ),
};

Map<String, RecentlyPlayedState> _listStates(MediaKind kind) {
  final place = fullListOf(kind);
  return {
    'loading': withoutRows(place, _loading),
    'empty': withoutRows(place, _empty, isDownloadedOnly: true),
    'failed': withoutRows(place, _failed),
    'long names, and more are read': playedState([
      PlayedList(
        kind: kind,
        status: const ReadyStatus(),
        rows: _longList(kind).rows,
        failedUpdate: null,
        moreStatus: _loading,
      ),
    ], alwaysShowsRowMenu: true),
    'the rows could not be renewed': playedState([
      playedList(kind, failedUpdate: _updateFailed, moreStatus: _updateFailed),
    ]),
    'more could not be read': playedState([
      playedList(
        kind,
        moreStatus: const ErrorStatus(
          message: recentlyPlayedRowsFailedMessage,
          canRetry: true,
        ),
      ),
    ], syncLine: const SyncingLine()),
  };
}

Future<void> _smoke(
  WidgetTester tester,
  RecentlyPlayedPlace place,
  Widget page,
  Map<String, RecentlyPlayedState> states,
) => smokePage<RecentlyPlayedState>(
  tester,
  page: page,
  states: states,
  statusOf: (state) => state.status,
  moreWidths: const [320, 1000],
  overridesFor: (state) => [
    ...playedFakes(place, state),
    coverArtCacheProvider.overrideWithValue(FakeCovers()),
    coverStyleProvider.overrideWithValue(CoverStyle.plain),
    offlineModeProvider.overrideWith(() => TestOffline(false)),
  ],
);

void _smokeTests() {
  testWidgets('the page of the short sections holds in every state, at every '
      'width and size of text', (tester) async {
    await _smoke(
      tester,
      overview,
      const RecentlyPlayedPage(place: overview),
      _overviewStates(),
    );
  });

  for (final kind in MediaKind.values) {
    testWidgets('the page of all ${kind.name} holds in every state, at every '
        'width and size of text', (tester) async {
      final place = fullListOf(kind);
      await _smoke(
        tester,
        place,
        RecentlyPlayedPage(place: place),
        _listStates(kind),
      );
    });
  }

  for (final (place, name) in const <(RecentlyPlayedSectionPlace, String)>[
    (RecentlyPlayedOnHome(), 'on Home'),
    (RecentlyPlayedUnderSearch(), 'under a search'),
  ]) {
    testWidgets('the section $name holds in every state, at every width and '
        'size of text', (tester) async {
      await _smoke(
        tester,
        place,
        SingleChildScrollView(child: RecentlyPlayedSection(place: place)),
        _listStates(.albums),
      );
    });
  }
}
