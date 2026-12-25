import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/album/album.dart';
import 'package:frontend/features/album/album_viewmodel.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/app/sync_line.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/models/track_names.dart';
import 'package:frontend/models/ui/row_download.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/scenarios/fakes/sample_library.dart';
import 'package:frontend/ui/design/page_frame_scope.dart';

import '../../../helpers/fake_covers.dart';
import '../../../helpers/osml_app.dart';
import '../../../helpers/pump_app.dart';
import '../../../helpers/test_offline.dart';
import '../../../ui/common/cover_stage.dart' show CoverScope;
import '../../player/view/player_stage.dart' show longArtist, longTitle;
import '../fake_album_commands.dart';

export '../../../ui/design/page_stage.dart' show compactWindow, wideWindow;

/// The album of every page here.
const shownAlbum = AlbumScope(artistId: 4, albumId: 9);

/// As the approved pages have it. Its cover is number 0 of the approved ones.
const saltAndSignal = AlbumHeader(
  title: 'Salt and Signal',
  artist: 'Mira Velde',
  year: 2019,
  coverArtId: 0,
  trackCount: 11,
  length: Duration(minutes: 40, seconds: 37),
  codec: 'FLAC',
  sampleRateHz: 44100,
  downloadedCount: 4,
  downloadedBytes: 22000000,
  downloadedQuality: '192 kbps',
);

/// [saltAndSignal] with the first [saved] tracks on the device. What is not
/// given of those is not known.
AlbumHeader withSaved(int saved, {int? bytes, String? quality}) => AlbumHeader(
  title: saltAndSignal.title,
  artist: saltAndSignal.artist,
  year: saltAndSignal.year,
  coverArtId: saltAndSignal.coverArtId,
  trackCount: saltAndSignal.trackCount,
  length: saltAndSignal.length,
  codec: saltAndSignal.codec,
  sampleRateHz: saltAndSignal.sampleRateHz,
  downloadedCount: saved,
  downloadedBytes: bytes,
  downloadedQuality: quality,
);

/// [saltAndSignal] with nothing known of its files, its year and its artist.
const barelyKnown = AlbumHeader(
  title: 'Salt and Signal',
  artist: null,
  year: null,
  coverArtId: null,
  trackCount: 11,
  length: null,
  codec: null,
  sampleRateHz: null,
  downloadedCount: 0,
  downloadedBytes: null,
  downloadedQuality: null,
);

/// [saltAndSignal] with the long names of the approved pages.
const longNames = AlbumHeader(
  title: longTitle,
  artist: longArtist,
  year: 1977,
  coverArtId: 0,
  trackCount: 11,
  length: Duration(minutes: 40, seconds: 37),
  codec: 'FLAC',
  sampleRateHz: 44100,
  downloadedCount: 4,
  downloadedBytes: 22000000,
  downloadedQuality: '192 kbps',
);

/// The 11 tracks of [saltAndSignal]. The second one plays, and four are saved.
final approvedRows = [
  for (final track in sampleLibrary.tracksOf(sampleLibrary.albums.first))
    _approvedRow(track),
];

/// [approvedRows] with none of them on the device.
final unsavedRows = [
  for (final row in approvedRows) _copyOf(row, download: const NotDownloaded()),
];

/// [approvedRows] with those of [numbers] selected.
List<AlbumTrackRow> rowsWithSelected(Set<int> numbers) => [
  for (final row in approvedRows)
    _copyOf(row, isSelected: numbers.contains(row.number)),
];

AlbumTrackRow _copyOf(
  AlbumTrackRow row, {
  RowDownload? download,
  bool isSelected = false,
}) => albumRow(
  row.id,
  number: row.number,
  title: row.title,
  length: row.length,
  download: download ?? row.download,
  isPlaying: row.isPlaying,
  isSelected: isSelected,
);

AlbumTrackRow _approvedRow(TrackUI track) => albumRow(
  track.uuidId,
  number: track.trackNumber,
  title: track.title!,
  length: Duration(seconds: track.duration!.toInt()),
  download: track.isDownloaded
      ? const DownloadSaved(quality: '192 kbps')
      : const NotDownloaded(),
  isPlaying: track == sampleLibrary.playing,
);

/// A track that can play. Unless [offersDownload] is given, its Download is
/// offered as [download] allows.
AlbumTrackRow albumRow(
  String id, {
  int? number,
  required String title,
  Duration? length,
  String? artist,
  RowDownload download = const NotDownloaded(),
  bool? offersDownload,
  String? unsupportedCodec,
  bool canPlay = true,
  bool isPlaying = false,
  bool isConverting = false,
  bool isSelected = false,
}) => AlbumTrackRow(
  id: id,
  number: number,
  title: title,
  length: length,
  artist: artist,
  download: download,
  offersDownload: offersDownload ?? download.canBeDownloaded,
  unsupportedCodec: unsupportedCodec,
  canPlay: canPlay,
  isPlaying: isPlaying,
  isConverting: isConverting,
  isSelected: isSelected,
);

/// [count] tracks, 'Song 1' with the id 'track 1' and so on.
List<AlbumTrackRow> songs(int count) => [
  for (var number = 1; number <= count; number++)
    albumRow('track $number', number: number, title: 'Song $number'),
];

/// The page of [saltAndSignal], as it is approved but for what is given. In
/// select mode the selected ones of [rows] can play, unless [selection] says
/// something else of them.
AlbumState albumState({
  String tabName = 'Library',
  SyncLine syncLine = const NoSyncLine(),
  AlbumHeader header = saltAndSignal,
  List<AlbumTrackRow>? rows,
  LoadStatus moreStatus = const ReadyStatus(),
  bool canPlay = true,
  String? playOffReason,
  bool offersDownload = true,
  bool canRefresh = true,
  bool isBusy = false,
  bool isSelecting = false,
  AlbumSelection? selection,
}) => AlbumState(
  status: const ReadyStatus(),
  tabName: tabName,
  syncLine: syncLine,
  header: header,
  rows: rows ?? approvedRows,
  moreStatus: moreStatus,
  canPlay: canPlay,
  playOffReason: playOffReason,
  offersDownload: offersDownload,
  offersDeleteDownloads: header.downloadedCount > 0,
  canRefresh: canRefresh,
  isBusy: isBusy,
  selection: isSelecting
      ? selection ??
            AlbumSelection(
              count: (rows ?? approvedRows)
                  .where((row) => row.isSelected)
                  .length,
              canPlay: true,
              playOffReason: null,
            )
      : null,
);

/// The page with nothing of the album on the device.
AlbumState unsavedAlbum() =>
    albumState(header: withSaved(0), rows: unsavedRows);

/// The page in select mode, with the tracks of [numbers] selected. With
/// [playOffReason] none of those can play.
AlbumState selectingAlbum(
  Set<int> numbers, {
  String? playOffReason,
  bool isBusy = false,
}) => albumState(
  rows: rowsWithSelected(numbers),
  isBusy: isBusy,
  isSelecting: true,
  selection: AlbumSelection(
    count: numbers.length,
    canPlay: playOffReason == null,
    playOffReason: playOffReason,
  ),
);

/// The page of an album of which there is nothing to show.
AlbumState withoutAlbum(LoadStatus status) => AlbumState(
  status: status,
  tabName: 'Library',
  syncLine: const NoSyncLine(),
  header: null,
  rows: const [],
  moreStatus: const ReadyStatus(),
  canPlay: false,
  playOffReason: null,
  offersDownload: false,
  offersDeleteDownloads: false,
  canRefresh: true,
  isBusy: false,
  selection: null,
);

final loadingAlbum = withoutAlbum(const LoadingStatus());
final goneAlbum = withoutAlbum(const EmptyStatus(message: albumGoneMessage));
final failedAlbum = withoutAlbum(
  const ErrorStatus(message: albumLoadFailedMessage, canRetry: true),
);

/// Gives the page [state] and has its commands recorded in [commands].
List<Override> albumFakes(AlbumState state, {AlbumCommands? commands}) => [
  albumStateProvider(shownAlbum).overrideWithBuild((_, _) => state),
  albumCommandsProvider(
    shownAlbum,
  ).overrideWithValue(commands ?? FakeAlbumCommands()),
];

/// Shows the page alone in [window], in the dark theme and with a cover that
/// never arrives, and returns what records its commands. It starts at
/// [startOffset] when the frame has kept one.
Future<FakeAlbumCommands> showAlbum(
  WidgetTester tester,
  AlbumState state, {
  required Size window,
  double? startOffset,
}) async {
  final commands = FakeAlbumCommands();
  await pumpApp(
    tester,
    PageFrameScope(
      startOffset: startOffset,
      child: const AlbumPage(album: shownAlbum),
    ),
    surface: window,
    overrides: albumFakes(state, commands: commands),
    wrap: (page, overrides) => ProviderScope(
      key: UniqueKey(),
      overrides: overrides,
      child: CoverScope(
        covers: FakeCovers(),
        offline: TestOffline(false),
        child: osmlApp(.dark, page),
      ),
    ),
  );
  await tester.pump();
  return commands;
}

/// Gives the page on the screen another [state].
Future<void> changeAlbum(WidgetTester tester, AlbumState state) async {
  ProviderScope.containerOf(
    tester.element(find.byType(AlbumPage)),
  ).read(albumStateProvider(shownAlbum).notifier).state = state;
  await tester.pump();
  await tester.pump();
}

/// The row of the approved track [number].
Finder approvedRowOf(int number) => albumRowOf(approvedRows[number - 1].id);

/// The row of the track [id].
Finder albumRowOf(String id) => find.byKey(AlbumPage.rowKey(id));

/// What a screen reader calls [label], where a press meets it.
Finder spokenPart(String label) =>
    find.bySemanticsLabel(label).hitTestable().first;

ScrollPosition albumScroll(WidgetTester tester) => tester
    .state<ScrollableState>(
      find
          .descendant(
            of: find.byType(AlbumPage),
            matching: find.byType(Scrollable),
          )
          .first,
    )
    .position;

/// The slim head comes with the frame after the one that has scrolled.
Future<void> scrollAlbumTo(WidgetTester tester, double offset) async {
  albumScroll(tester).jumpTo(offset);
  await tester.pump();
  await tester.pump();
}

/// How far the page scrolls is only known once its last row is laid out.
Future<void> scrollAlbumToEnd(WidgetTester tester) async {
  while (albumScroll(tester).extentAfter > 0.5) {
    await scrollAlbumTo(tester, albumScroll(tester).maxScrollExtent);
  }
}
