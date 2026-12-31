import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:frontend/features/stats/stats_viewmodel.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/app/sync_line.dart';
import 'package:frontend/models/item_kind.dart';
import 'package:frontend/models/listening_stats.dart';
import 'package:frontend/models/stats_period.dart';
import 'package:frontend/models/ui/library_row.dart';
import 'package:frontend/models/ui/row_download.dart';
import 'package:frontend/playback/audio_dependencies.dart';
import 'package:frontend/scenarios/fakes/sample_library.dart';
import 'package:frontend/services/app_settings.dart';
import 'package:frontend/ui/common/cover.dart';

import '../../../helpers/fake_covers.dart';
import '../fake_ranking_commands.dart';
import 'stats_page_stage.dart' show novemberPeriod;

/// The ranking that the samples are of.
final samplePage = OpenRanking(ItemKind.track, LocalMonthRange(2026, 11));

LibraryTrackRow _track(
  String title, {
  required String? artist,
  required bool canPlay,
}) {
  final track = sampleLibrary.tracks.firstWhere((it) => it.title == title);
  return LibraryTrackRow(
    id: title,
    coverArtId: track.albumId! - 1,
    canPlay: canPlay,
    isPlaying: false,
    title: title,
    artist: artist ?? track.artist,
    album: track.album,
    year: track.year,
    length: null,
    download: const NotDownloaded(),
    offersDownload: false,
    unsupportedCodec: null,
    isConverting: false,
  );
}

RankingRow rankingRow(
  int rank,
  String title, {
  String? artist,
  required int plays,
  double share = 1,
  bool isGone = false,
  bool canPlay = true,
}) => RankingRow(
  _track(title, artist: artist, canPlay: canPlay),
  rank: rank,
  plays: plays == 1 ? '1 play' : '$plays plays',
  share: share,
  isGone: isGone,
);

/// The tracks of the approved picture, with its numbers.
final sampleRanking = [
  for (final (index, (title, plays)) in const [
    ('Salt Line', 18),
    ('Night Drive', 7),
    ('Velvet Notes', 5),
    ('Soft Moon', 4),
    ('Bright Lines', 4),
    ('Tall Air', 3),
    ('Velvet Bus', 3),
  ].indexed)
    rankingRow(index + 1, title, plays: plays, share: plays / 18),
];

RankingState rankingState({
  String title = 'Top tracks',
  String summary = '84 tracks played in November 2026',
  LoadStatus status = const ReadyStatus(),
  SyncLine syncLine = const NoSyncLine(),
  StatsFrame frame = StatsFrame.month,
  StatsPeriod? period,
  List<RankingRow>? rows,
  LoadStatus moreStatus = const ReadyStatus(),
  bool canPlay = true,
  String? playOffReason,
  bool isBusy = false,
  bool isOffline = false,
}) => RankingState(
  title: title,
  summary: summary,
  status: status,
  syncLine: syncLine,
  frame: frame,
  period: frame == StatsFrame.allTime ? null : period ?? novemberPeriod,
  picker: null,
  rows: rows ?? (status is ReadyStatus ? sampleRanking : const []),
  moreStatus: moreStatus,
  canPlay: canPlay,
  playOffReason: playOffReason,
  isBusy: isBusy,
  isOffline: isOffline,
);

/// Gives the page of [samplePage] [state] and has its commands recorded in
/// [commands].
List<Override> rankingFakes(RankingState state, {RankingCommands? commands}) =>
    [
      rankingStateProvider(samplePage).overrideWithBuild((_, _) => state),
      rankingCommandsProvider(
        samplePage,
      ).overrideWithValue(commands ?? FakeRankingCommands()),
    ];

/// Gives the page covers without pictures, for the tests that do not look at
/// them.
final plainCovers = [
  coverArtCacheProvider.overrideWithValue(FakeCovers()),
  coverStyleProvider.overrideWithValue(CoverStyle.plain),
];
