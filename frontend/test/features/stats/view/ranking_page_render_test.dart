import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/stats/stats.dart';
import 'package:frontend/features/stats/stats_viewmodel.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/app/navigation.dart' show ShellTab;
import 'package:frontend/models/stats_period.dart';
import 'package:frontend/models/ui/library_row.dart';
import 'package:frontend/scenarios/fakes/sample_library.dart';

import '../../../helpers/app_fonts.dart';
import '../../../helpers/pump_app.dart';
import '../../../ui/design/print_piece.dart' show linesOf;
import '../../../ui/shell/sample_app_frame.dart';
import 'ranking_samples.dart';
import 'stats_page_stage.dart' show novemberPeriod;

void main() {
  setUpAll(loadAppFonts);

  _trackRenderTests();
  _otherRenderTests();
}

Future<void> _draw(
  WidgetTester tester,
  RankingState state, {
  required String name,
  required String shows,
}) async {
  await drawInSampleFrame(
    tester,
    RankingPage(samplePage),
    page: 'ranking',
    name: name,
    tab: .home,
    overrides: rankingFakes(state),
    covers: {for (final row in state.rows) ?row.item.coverArtId},
    expectDrawn: (_) => expect([
      for (final line in linesOf(tester, find.byType(RankingPage))) line.text,
    ], contains(shows)),
  );
  await teardownTree(tester);
}

void _trackRenderTests() {
  testWidgets('the ranking of tracks, as the approved pages have it', (
    tester,
  ) async {
    await _draw(tester, rankingState(), name: 'tracks', shows: 'Salt Line');
  });
}

RankingRow _collection(
  int rank,
  LibraryRow item, {
  required String plays,
  required double share,
}) => RankingRow(item, rank: rank, plays: plays, share: share, isGone: false);

List<RankingRow> _artists() => [
  for (final (index, artist) in sampleLibrary.artists.indexed)
    _collection(
      index + 1,
      LibraryArtistRow(
        id: artist.name,
        coverArtId: null,
        canPlay: true,
        isPlaying: false,
        download: null,
        savedCounts: null,
        name: artist.name,
        facts: null,
      ),
      plays: '${40 - index * 6} plays',
      share: 1 - index / 7,
    ),
];

List<RankingRow> _albums() => [
  for (final (index, album) in sampleLibrary.albums.take(7).indexed)
    _collection(
      index + 1,
      LibraryAlbumRow(
        id: album.name!,
        coverArtId: index,
        canPlay: true,
        isPlaying: false,
        download: null,
        savedCounts: null,
        title: album.name!,
        artist: album.artist,
        year: album.year,
      ),
      plays: '${30 - index * 3} plays',
      share: 1 - index / 8,
    ),
];

void _otherRenderTests() {
  final october = StatsPeriod(
    title: 'October 2026',
    shortTitle: 'Oct 2026',
    canGoNext: novemberPeriod.canGoNext,
    canGoToCurrent: true,
  );
  final three = sampleRanking.sublist(0, 3);

  for (final (name, shows, state) in [
    (
      'artists',
      'Mira Velde',
      rankingState(
        title: 'Top artists',
        summary: '6 artists played in November 2026',
        rows: _artists(),
      ),
    ),
    (
      'albums',
      'Salt and Signal',
      rankingState(
        title: 'Top albums',
        summary: '23 albums played in November 2026',
        rows: _albums(),
      ),
    ),
    (
      'past_period',
      '61 tracks played in October 2026',
      rankingState(
        period: october,
        summary: '61 tracks played in October 2026',
      ),
    ),
    (
      'loading_more',
      'Loading more…',
      rankingState(rows: three, moreStatus: const LoadingStatus()),
    ),
    (
      'more_failed',
      rankingRowsFailedMessage,
      rankingState(
        rows: three,
        moreStatus: const ErrorStatus(
          message: rankingRowsFailedMessage,
          canRetry: true,
        ),
      ),
    ),
    (
      'empty',
      noListensInPeriodMessage,
      rankingState(
        status: const EmptyStatus(message: noListensInPeriodMessage),
        summary: '0 tracks played in November 2026',
        canPlay: false,
      ),
    ),
    (
      'error',
      statsLoadFailedMessage,
      rankingState(
        status: const ErrorStatus(
          message: statsLoadFailedMessage,
          canRetry: true,
        ),
        summary: null,
        canPlay: false,
      ),
    ),
  ]) {
    testWidgets('the ranking page: $name', (tester) async {
      await _draw(tester, state, name: name, shows: shows);
    });
  }
}
