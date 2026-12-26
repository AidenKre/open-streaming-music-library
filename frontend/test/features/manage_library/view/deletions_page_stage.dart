import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/manage_library/deletions_viewmodel.dart';
import 'package:frontend/features/manage_library/manage_library.dart';
import 'package:frontend/models/app/load_status.dart';

import '../../../helpers/osml_app.dart';
import '../../../helpers/pump_app.dart';
import '../fake_manage_library_commands.dart';

export '../../../ui/design/page_stage.dart' show compactWindow, wideWindow;

DeletionRow deletionRow(
  String id, {
  String status = 'Deleted',
  String? reason,
  String? date,
  String? count,
  String? names,
  bool isUnderWay = false,
  bool needsAttention = false,
  bool offersDismiss = false,
  DeletionDetails? details,
}) => DeletionRow(
  id: id,
  statusText: status,
  reason: reason,
  dateText: date,
  countText: count,
  namesText: names,
  isUnderWay: isUnderWay,
  needsAttention: needsAttention,
  offersDismiss: offersDismiss,
  details: details,
);

DeletionsState deletionsState({
  LoadStatus status = const ReadyStatus(),
  List<DeletionRow> unfinished = const [],
  List<DeletionRow> receipts = const [],
  LoadStatus moreStatus = const ReadyStatus(),
  bool hasMore = false,
}) => DeletionsState(
  status: status,
  unfinished: unfinished,
  receipts: receipts,
  moreStatus: moreStatus,
  hasMore: hasMore,
);

/// The deletion that runs on the approved page.
final runningDeletion = deletionRow(
  'run',
  status: 'Deleting',
  count: '3 tracks',
  names: 'Salt Line, Velvet Notes, Hollow Road',
  isUnderWay: true,
);

final refusedDeletion = deletionRow(
  'refused',
  status: 'The server refused the request',
  reason:
      'A track in this request is already being deleted. Nothing was deleted.',
  date: '2 Dec 2026, 6:20 PM',
  count: '1 track',
  names: 'Salt Line',
  needsAttention: true,
  offersDismiss: true,
);

final unknownDeletion = deletionRow(
  'unknown',
  status: 'Status unknown',
  reason:
      "The server has no record of this deletion any more, so the app can't "
      'tell which tracks were deleted.',
  date: '1 Dec 2026, 8:05 AM',
  count: '2 tracks',
  names: 'Velvet Notes, Hollow Road',
  needsAttention: true,
  offersDismiss: true,
);

/// The receipts of the approved page, the newest first.
final approvedReceipts = [
  deletionRow('r5', date: '2 Dec 2026, 5:12 PM', count: '3 tracks'),
  deletionRow(
    'r4',
    status: 'Some tracks were not deleted',
    date: '1 Dec 2026, 9:40 PM',
    count: '2 tracks',
    needsAttention: true,
  ),
  deletionRow('r3', date: '30 Nov 2026, 9:15 AM', count: '1 track'),
  deletionRow('r2', date: '27 Nov 2026, 6:02 PM', count: '4 tracks'),
  deletionRow('r1', date: '22 Nov 2026, 12:48 PM', count: '2 tracks'),
];

/// The names in the receipts of the approved page, by their id.
const approvedNames = {
  'r5': 'Paper Kite, Tin Mirror, Cold Porch',
  'r4': 'Amber Moon, Distant Road are still on the server.',
  'r3': 'Marble Stairs',
  'r2': 'Wire Choir, Sleeper Train, Folded Map, Neon Cathedral',
  'r1': 'Saltwater Clock, Kettle Song',
};

/// The state of the approved page.
final approvedDeletions = deletionsState(
  unfinished: [runningDeletion],
  receipts: approvedReceipts,
  hasMore: true,
);

/// [row], opened with [details].
DeletionRow openedRow(DeletionRow row, DeletionDetails details) => deletionRow(
  row.id,
  status: row.statusText,
  reason: row.reason,
  date: row.dateText,
  count: row.countText,
  names: row.namesText,
  isUnderWay: row.isUnderWay,
  needsAttention: row.needsAttention,
  offersDismiss: row.offersDismiss,
  details: details,
);

/// The tracks of the receipt of which one was not deleted.
final mixedDetails = DeletionDetails(
  status: const ReadyStatus(),
  tracks: const [
    DeletionTrack(
      id: 't2',
      title: 'Amber Moon',
      artist: 'Mira Velde',
      outcomeText: 'Deleted',
      wasNotDeleted: false,
    ),
    DeletionTrack(
      id: 't1',
      title: 'Distant Road',
      artist: 'Oda Brink',
      outcomeText:
          "Not deleted: the server couldn't move the file, so nothing was "
          'removed',
      wasNotDeleted: true,
    ),
  ],
);

/// Gives the page [state] and the [names] of its receipts, and has its commands
/// recorded in [commands]. The id of each receipt whose names are read goes to
/// [asked].
List<Override> deletionsFakes(
  DeletionsState state, {
  DeletionsCommands? commands,
  Map<String, String> names = approvedNames,
  List<String>? asked,
}) => [
  deletionsStateProvider.overrideWithBuild((_, _) => state),
  deletionsCommandsProvider.overrideWithValue(
    commands ?? FakeDeletionsCommands(),
  ),
  receiptNamesProvider.overrideWith((ref, id) {
    asked?.add(id);
    return names[id];
  }),
];

/// Shows the page alone in [state] in a window [width] wide, and returns what
/// records its commands.
Future<FakeDeletionsCommands> showDeletions(
  WidgetTester tester,
  DeletionsState state, {
  required double width,
  double height = 1400,
  Map<String, String> names = approvedNames,
  List<String>? asked,
}) async {
  final commands = FakeDeletionsCommands();
  await pumpApp(
    tester,
    const DeletionsPage(),
    surface: Size(width, height),
    overrides: deletionsFakes(
      state,
      commands: commands,
      names: names,
      asked: asked,
    ),
    wrap: (page, overrides) => ProviderScope(
      key: UniqueKey(),
      overrides: overrides,
      child: osmlApp(.dark, page),
    ),
  );
  await tester.pump();
  return commands;
}
