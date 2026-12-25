import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/manage_library/manage_library.dart';
import 'package:frontend/features/manage_library/manage_library_viewmodel.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/library_sort.dart';
import 'package:frontend/models/ui/library_row.dart';
import 'package:frontend/models/ui/row_download.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/scenarios/fakes/sample_library.dart';

import '../../../helpers/fake_covers.dart';
import '../../../helpers/osml_app.dart';
import '../../../helpers/pump_app.dart';
import '../../../helpers/test_offline.dart';
import '../../../ui/common/cover_stage.dart' show CoverScope;
import '../fake_manage_library_commands.dart';

export '../../../ui/design/page_stage.dart' show compactWindow, wideWindow;

const readyText = 'Select tracks to delete them from the server';
const turnedOffText = 'Server deletion is turned off on this server.';

/// A track of Mira Velde, of the album of the approved page.
ManagedTrackRow managedRow(
  String id,
  String title, {
  String? artist = 'Mira Velde',
  String? album = 'Salt and Signal',
  Duration? length = const Duration(minutes: 3, seconds: 21),
  int? bytes = 24120000,
  bool isPlaying = false,
  RowDownload download = const NotDownloaded(),
}) => ManagedTrackRow(
  LibraryTrackRow(
    id: id,
    coverArtId: 0,
    canPlay: true,
    isPlaying: isPlaying,
    title: title,
    artist: artist,
    album: album,
    year: 2019,
    length: length,
    download: download,
    offersDownload: false,
    unsupportedCodec: null,
    isConverting: false,
  ),
  serverBytes: bytes,
);

ManagedTrackRow _rowOf(TrackUI track) => managedRow(
  track.uuidId,
  track.title!,
  length: Duration(seconds: track.duration!.toInt()),
  bytes: track.masterSizeBytes,
  isPlaying: track == sampleLibrary.playing,
);

/// The rows of the approved page.
final approvedRows = [
  for (final title in const [
    'Salt Line',
    'Night Drive',
    'Velvet Notes',
    'Soft Moon',
    'Hollow Road',
    'Second Sky',
    'Amber Garden',
    'Distant Tide',
  ])
    _rowOf(sampleLibrary.tracks.firstWhere((track) => track.title == title)),
];

/// What is picked on the approved page.
final approvedPicks = {
  for (final track in sampleLibrary.deleting) track.uuidId,
};

ManageLibraryState manageState({
  LibrarySort sort = .title,
  String searchText = '',
  LoadStatus status = const ReadyStatus(),
  List<ManagedTrackRow>? rows,
  LoadStatus moreStatus = const ReadyStatus(),
  Set<String> picked = const {},
  Duration? pickedLength = const Duration(minutes: 10, seconds: 33),
  int? pickedBytes = 75960000,
  String deletionText = readyText,
  bool canCheckAgain = false,
  bool? canReview,
}) => ManageLibraryState(
  sort: sort,
  searchText: searchText,
  status: status,
  rows: rows ?? (status is ReadyStatus ? approvedRows : const []),
  moreStatus: moreStatus,
  pickedIds: picked,
  pickedLength: pickedLength,
  pickedBytes: pickedBytes,
  deletionText: deletionText,
  canCheckAgain: canCheckAgain,
  canReviewDeletion:
      canReview ?? (deletionText == readyText && picked.isNotEmpty),
);

/// The state of the approved page.
final approvedManage = manageState(sort: .album, picked: approvedPicks);

/// Gives the page [state] and has its commands recorded in [commands].
List<Override> manageFakes(
  ManageLibraryState state, {
  ManageLibraryCommands? commands,
}) => [
  manageLibraryStateProvider.overrideWithBuild((_, _) => state),
  manageLibraryCommandsProvider.overrideWithValue(
    commands ?? FakeManageLibraryCommands(),
  ),
];

/// Shows the page alone in [state] in a window [width] wide, and returns what
/// records its commands.
Future<FakeManageLibraryCommands> showManage(
  WidgetTester tester,
  ManageLibraryState state, {
  required double width,
  double height = 1000,
}) async {
  final commands = FakeManageLibraryCommands();
  await pumpApp(
    tester,
    const ManageLibraryPage(),
    surface: Size(width, height),
    overrides: manageFakes(state, commands: commands),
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
