import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/features/manage_library/deletions_viewmodel.dart';
import 'package:frontend/features/manage_library/manage_library.dart';
import 'package:frontend/features/manage_library/manage_library_viewmodel.dart';
import 'package:frontend/models/dto/library_tools_dtos.dart';
import 'package:frontend/models/feature_blocks.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/providers/offline_mode_provider.dart';
import 'package:frontend/scenarios/fakes/deletion_fakes.dart';
import 'package:frontend/scenarios/fakes/item_menu_fakes.dart';
import 'package:frontend/scenarios/fakes/sample_library.dart';
import 'package:frontend/scenarios/push_opener.dart';
import 'package:frontend/scenarios/scenario.dart';
import 'package:frontend/services/deletion/delete_job.dart';
import 'package:frontend/services/feature_providers.dart';
import 'package:frontend/services/library_sync_status.dart';
import 'package:frontend/ui/shell/app_root.dart';
import 'package:frontend/ui/shell/destination_switch.dart';

/// The Manage library page and the Deletions page with their real view models,
/// over the sample library and deletions in memory.
///
/// - `manage_library`: a search, three picks taken back and made again, and
///   their review.
/// - `manage_library_turned_off`: a pick that cannot be deleted, and the way
///   to the history.
/// - `deletions`: a deletion that runs and the receipts, one of them opened
///   and closed again, and the older ones.
/// - `deletions_attention`: a refused and an unknown deletion, one dismissed,
///   and a receipt whose tracks could be read only the second time.
/// - `deletions_empty`: no deletion.
List<Scenario> manageLibraryScenarios() => const [
  Scenario(name: 'manage_library', open: _manage),
  Scenario(name: 'manage_library_turned_off', open: _turnedOff),
  Scenario(name: 'deletions', open: _deletions),
  Scenario(name: 'deletions_attention', open: _attention),
  Scenario(name: 'deletions_empty', open: _empty),
];

/// Holds what the steps of a run read the commands with.
class _Run {
  _Run({this.opensPages = false});

  /// Whether a page is opened on top, and no sheet.
  final bool opensPages;

  late final WidgetRef _ref;

  DestinationOpener open(BuildContext context, WidgetRef ref) {
    _ref = ref;
    return opensPages ? PushOpener(context) : SwitchOpener(context, ref);
  }

  ScenarioStep manage(
    String label,
    String action,
    void Function(ManageLibraryCommands commands) press,
  ) => ScenarioStep(
    label: label,
    action: action,
    run: () async => press(_ref.read(manageLibraryCommandsProvider)),
  );

  ScenarioStep deletions(
    String label,
    String action,
    void Function(DeletionsCommands commands) press,
  ) => ScenarioStep(
    label: label,
    action: action,
    run: () async => press(_ref.read(deletionsCommandsProvider)),
  );
}

final _picked = sampleLibrary.deleting;

/// The Manage library page, on a server that deletes tracks or does not.
ScenarioScreen _manageScreen(
  List<ScenarioStep> Function(_Run run) stepsOf, {
  bool deletes = true,
}) {
  final run = _Run(opensPages: !deletes);
  final deletions = ScenarioDeletions(history: _history);
  return ScenarioScreen(
    home: const ManageLibraryPage(),
    overrides: [
      ...deletions.jobOverrides,
      ...deletions.serverOverrides,
      ...ScenarioItems(playing: sampleLibrary.playing).overrides,
      libraryCatalogSyncedProvider.overrideWith((_) async => true),
      libraryToolsFeatureProvider.overrideWith(
        (_) async => AdvertisedFeature(
          LibraryToolsFeature(
            version: 1,
            serverDelete: deletes,
            duplicateReview: false,
          ),
          fromCache: false,
        ),
      ),
    ],
    opener: run.open,
    steps: stepsOf(run),
  );
}

ScenarioScreen _manage() => _manageScreen(
  (run) => [
    const ScenarioStep(label: 'Every track', action: 'open'),
    run.manage(
      'Found',
      'search for signal',
      (it) => it.submitSearchText('signal'),
    ),
    run.manage(
      'No match',
      'search for quasar',
      (it) => it.submitSearchText('quasar'),
    ),
    run.manage('All', 'clear the search', (it) => it.clearSearchText()),
    run.manage('Picked', 'pick three tracks', _pick),
    run.manage('Cleared', 'press Clear', (it) => it.clearSelection()),
    run.manage('Picked again', 'pick three tracks', _pick),
    run.manage(
      'Review',
      'press Review deletion',
      (it) => it.pressReviewDeletion(),
    ),
  ],
);

void _pick(ManageLibraryCommands commands) {
  for (final track in _picked) {
    commands.tapRow(track.uuidId);
  }
}

ScenarioScreen _turnedOff() => _manageScreen(
  (run) => [
    run.manage('Picked', 'pick three tracks', _pick),
    run.manage(
      'History',
      'press Deletion history',
      (it) => it.pressDeletions(),
    ),
  ],
  deletes: false,
);

ScenarioScreen _deletionsScreen(
  ScenarioDeletions deletions,
  List<ScenarioStep> Function(_Run run) stepsOf,
) {
  final run = _Run();
  return ScenarioScreen(
    home: const DeletionsPage(),
    overrides: [
      ...deletions.overrides,
      ...deletions.serverOverrides,
      offlineModeProvider.overrideWithBuild((_, _) => false),
    ],
    opener: run.open,
    steps: stepsOf(run),
  );
}

ScenarioScreen _deletions() => _deletionsScreen(
  ScenarioDeletions(underWay: [_running], history: _history),
  (run) => [
    const ScenarioStep(label: 'History', action: 'open'),
    run.deletions(
      'Receipt opened',
      'press Details of a receipt',
      (it) => it.openReceipt('receipt 5'),
    ),
    run.deletions(
      'Receipt closed',
      'press Hide',
      (it) => it.closeDetails('receipt 5'),
    ),
    run.deletions('Older ones', 'press Load more', (it) => it.loadMore()),
  ],
);

ScenarioScreen _attention() => _deletionsScreen(
  ScenarioDeletions(
    underWay: [_refused, _unknown],
    history: _history,
    unreadableId: 'receipt 5',
  ),
  (run) => [
    const ScenarioStep(label: 'Went wrong', action: 'open'),
    run.deletions(
      'Dismissed',
      'dismiss the refused one',
      (it) => it.pressDismiss(_refused.operationUuid),
    ),
    run.deletions(
      'Unread',
      'press Details of a receipt',
      (it) => it.openReceipt('receipt 5'),
    ),
    run.deletions(
      'Read',
      'press Try again',
      (it) => it.pressDetailsTryAgain('receipt 5'),
    ),
  ],
);

ScenarioScreen _empty() => _deletionsScreen(
  ScenarioDeletions(),
  (_) => [const ScenarioStep(label: 'Empty', action: 'open')],
);

List<DeletionTargetDto> _targetsOf(List<TrackUI> tracks) => [
  for (final track in tracks)
    DeletionTargetDto(uuidId: track.uuidId, baseRevision: track.revision!),
];

final _running = DeleteJob(
  operationUuid: 'running',
  phase: .running,
  targets: _targetsOf(_picked),
);

final _refused = DeleteJob(
  operationUuid: 'refused',
  phase: .rejected,
  targets: _targetsOf(_picked.take(1).toList()),
  rejectionCode: 'track_pending_deletion',
  createdAt: 1796235600,
);

final _unknown = DeleteJob(
  operationUuid: 'unknown',
  phase: .unknown,
  targets: _targetsOf(_picked.skip(1).toList()),
  createdAt: 1796112300,
);

/// A receipt of [titles], of which those in [kept] were not deleted.
DeletionJobDto _receipt(
  String id,
  int createdAt,
  List<String> titles, {
  Set<String> kept = const {},
}) => DeletionJobDto(
  operationUuid: id,
  createdAt: createdAt,
  status: kept.isEmpty ? 'succeeded' : 'partial',
  itemCount: titles.length,
  items: [
    for (final title in titles)
      DeletionJobItemDto(
        uuidId: '$id, $title',
        baseRevision: 1,
        status: kept.contains(title) ? 'failed' : 'deleted',
        error: kept.contains(title) ? 'rename' : null,
        tombstoneRevision: null,
        details: const [],
        title: title,
      ),
  ],
);

/// The receipts of the approved page and one older one, the newest first.
final _history = [
  _receipt('receipt 6', 1796231520, ['Paper Kite', 'Tin Mirror', 'Cold Porch']),
  _receipt(
    'receipt 5',
    1796161200,
    ['Amber Moon', 'Distant Road'],
    kept: {'Distant Road'},
  ),
  _receipt('receipt 4', 1796030100, ['Marble Stairs']),
  _receipt('receipt 3', 1795802520, [
    'Wire Choir',
    'Sleeper Train',
    'Folded Map',
    'Neon Cathedral',
  ]),
  _receipt('receipt 2', 1795351680, ['Saltwater Clock', 'Kettle Song']),
  _receipt('receipt 1', 1795159800, ['Quiet Harbour']),
];
